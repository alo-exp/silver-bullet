#!/usr/bin/env bash
# Workflow concurrency groups: main/release/tag pushes are SHA-specific (a rapid
# follow-up push never cancels an earlier run), pull-request groups key on the
# base repo + PR number (two PRs from forks with the same branch name never
# share a group), and other branch pushes keep the previous cancel-superseded
# behaviour. The group and cancel expressions are evaluated for representative
# events rather than merely grepped, so a group that no longer distinguishes
# the cases fails here.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

WF_DIR="$TL_REPO_ROOT/.github/workflows"
set +e
PY_OUT="$(python3 - "$WF_DIR" 2>&1 <<'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
try:
    import yaml
except ImportError:
    yaml = None

passes = []
failures = []


def check(label, ok, detail=""):
    if ok:
        passes.append(label)
        print(f"PASS: {label}")
    else:
        failures.append(label)
        print(f"FAIL: {label}" + (f" -- {detail}" if detail else ""))


def load_block(path):
    text = path.read_text(encoding="utf-8")
    if yaml is not None:
        data = yaml.safe_load(text)
        conc = (data or {}).get("concurrency") or {}
        group = conc.get("group", "")
        cancel = conc.get("cancel-in-progress", "")
        return ("" if group is None else str(group),
                "" if cancel is None else str(cancel))
    group = ""
    cancel = ""
    in_conc = False
    for line in text.splitlines():
        if re.match(r"^concurrency:\s*$", line):
            in_conc = True
            continue
        if not in_conc:
            continue
        if line and not line[0].isspace():
            break
        m = re.match(r"^\s+group:\s*(.*)$", line)
        if m and not group:
            group = m.group(1).strip()
        m = re.match(r"^\s+cancel-in-progress:\s*(.*)$", line)
        if m and not cancel:
            cancel = m.group(1).strip()
    return group, cancel


def gh_format(fmt, *args):
    def repl(m):
        idx = int(m.group(1))
        value = args[idx] if idx < len(args) else ""
        return "" if value is None else str(value)
    return re.sub(r"\{(\d+)\}", repl, fmt)


def lookup(ctx, dotted):
    cur = ctx
    for part in dotted.split("."):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            return ""
    return cur


def translate(expr, ctx):
    out = []
    i = 0
    n = len(expr)
    while i < n:
        ch = expr[i]
        if ch == "'":
            j = expr.find("'", i + 1)
            if j < 0:
                raise ValueError(f"unterminated string in expression: {expr!r}")
            literal = expr[i:j + 1]
            # GitHub escapes a quote by doubling it; our expressions need none,
            # but translate '' inside a literal to a Python escape for safety.
            inner = literal[1:-1].replace("''", "'").replace("\\", "\\\\").replace('"', '\\"')
            out.append(f'"{inner}"')
            i = j + 1
        elif expr.startswith("&&", i):
            out.append(" and ")
            i += 2
        elif expr.startswith("||", i):
            out.append(" or ")
            i += 2
        elif ch == "!" and not expr.startswith("!=", i):
            out.append(" not ")
            i += 1
        elif ch.isalpha() or ch == "_":
            m = re.match(r"[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)*", expr[i:])
            name = m.group(0)
            if name == "startsWith":
                out.append("startsWith")
            elif name == "format":
                out.append("gh_format")
            elif name == "true":
                out.append("True")
            elif name == "false":
                out.append("False")
            elif name == "null":
                out.append("None")
            else:
                out.append(f"lookup({name!r})")
            i += len(name)
        else:
            out.append(ch)
            i += 1
    env = {
        "lookup": lambda dotted: lookup(ctx, dotted),
        "startsWith": lambda a, b: str(a).startswith(str(b)),
        "gh_format": gh_format,
    }
    return eval("".join(out), {"__builtins__": {}}, env)  # noqa: S307 - test-local evaluator over repo YAML


def eval_template(raw, ctx):
    def repl(m):
        value = translate(m.group(1), ctx)
        return "" if value is None else str(value)
    return re.sub(r"\$\{\{(.*?)\}\}", repl, raw, flags=re.S)


def eval_cancel(raw, ctx):
    m = re.match(r"\$\{\{(.*)\}\}\s*$", raw.strip(), flags=re.S)
    expr = m.group(1) if m else raw
    return bool(translate(expr, ctx))


def ctx_for(workflow, event_name, ref, head_ref, sha, pr_number=None):
    event = {}
    if pr_number is not None:
        event = {
            "number": pr_number,
            "pull_request": {
                "number": pr_number,
                "base": {"repo": {"full_name": "alo-exp/silver-bullet"}},
                "head": {"ref": head_ref, "sha": sha},
            },
        }
    return {"github": {
        "workflow": workflow,
        "event_name": event_name,
        "ref": ref,
        "head_ref": head_ref,
        "ref_name": ref.rsplit("/", 1)[-1],
        "sha": sha,
        "repository": "alo-exp/silver-bullet",
        "event": event,
    }}


SHA_A = "a" * 40
SHA_B = "b" * 40
SHA_C = "c" * 40

for fname, workflow in (("ci.yml", "CI"), ("secret-scan.yml", "Secret Scan")):
    group_raw, cancel_raw = load_block(root / fname)
    check(f"{fname}: declares a concurrency group", bool(group_raw))
    check(f"{fname}: declares cancel-in-progress", bool(cancel_raw))
    check(f"{fname}: group expression uses github.sha", "github.sha" in group_raw)
    check(f"{fname}: group expression uses the PR number",
          "github.event.pull_request.number" in group_raw)
    check(f"{fname}: group expression uses the base repo",
          "github.event.pull_request.base.repo.full_name" in group_raw
          or "github.repository" in group_raw)
    if not group_raw or not cancel_raw:
        continue

    def group_for(**kw):
        return eval_template(group_raw, ctx_for(workflow, **kw))

    def cancel_for(**kw):
        return eval_cancel(cancel_raw, ctx_for(workflow, **kw))

    mains = [group_for(event_name="push", ref="refs/heads/main", head_ref="", sha=s)
             for s in (SHA_A, SHA_B, SHA_C)]
    check(f"{fname}: three main pushes keep three distinct groups",
          len(set(mains)) == 3, f"groups={mains}")
    check(f"{fname}: main pushes are never cancelled",
          not any(cancel_for(event_name="push", ref="refs/heads/main", head_ref="", sha=s)
                  for s in (SHA_A, SHA_B, SHA_C)))

    releases = [group_for(event_name="push", ref="refs/heads/release-1.2", head_ref="", sha=s)
                for s in (SHA_A, SHA_B)]
    check(f"{fname}: release-branch pushes are SHA-specific and not cancelled",
          len(set(releases)) == 2
          and not cancel_for(event_name="push", ref="refs/heads/release-1.2",
                             head_ref="", sha=SHA_A),
          f"groups={releases}")

    tags = [group_for(event_name="push", ref="refs/tags/v1.2.3", head_ref="", sha=s)
            for s in (SHA_A, SHA_B)]
    check(f"{fname}: tag pushes are SHA-specific and not cancelled",
          len(set(tags)) == 2
          and not cancel_for(event_name="push", ref="refs/tags/v1.2.3",
                             head_ref="", sha=SHA_A),
          f"groups={tags}")

    pr1 = group_for(event_name="pull_request", ref="refs/pull/1/merge",
                    head_ref="feature-same-name", sha=SHA_A, pr_number=1)
    pr2 = group_for(event_name="pull_request", ref="refs/pull/2/merge",
                    head_ref="feature-same-name", sha=SHA_B, pr_number=2)
    check(f"{fname}: two PRs sharing a branch name do not share a group",
          pr1 != pr2, f"pr1={pr1} pr2={pr2}")
    check(f"{fname}: PR group names the base repo and PR number",
          "alo-exp/silver-bullet" in pr1 and pr1.rstrip().endswith("-1"),
          f"pr1={pr1}")

    pr1_again = group_for(event_name="pull_request", ref="refs/pull/1/merge",
                          head_ref="feature-same-name", sha=SHA_C, pr_number=1)
    check(f"{fname}: a second push of the same PR reuses its group",
          pr1_again == pr1, f"pr1={pr1} again={pr1_again}")
    check(f"{fname}: a superseded push of the same PR is cancelled",
          cancel_for(event_name="pull_request", ref="refs/pull/1/merge",
                     head_ref="feature-same-name", sha=SHA_C, pr_number=1))

    branch_a = group_for(event_name="push", ref="refs/heads/feature-same-name",
                         head_ref="", sha=SHA_A)
    branch_b = group_for(event_name="push", ref="refs/heads/feature-same-name",
                         head_ref="", sha=SHA_B)
    check(f"{fname}: other branch pushes keep one cancellable group per branch",
          branch_a == branch_b
          and cancel_for(event_name="push", ref="refs/heads/feature-same-name",
                         head_ref="", sha=SHA_B),
          f"a={branch_a} b={branch_b}")

print(f"SUMMARY: {len(passes)} passed, {len(failures)} failed")
sys.exit(1 if failures else 0)
PY
)"
PY_STATUS=$?
set -e
if [[ $PY_STATUS -ne 0 ]]; then
  # A crash still leaves FAIL lines when the evaluator ran; only invent a
  # failure line when it produced none, so a profile of failures is not
  # double-counted.
  if ! grep -q '^FAIL:' <<<"$PY_OUT"; then
    tl_fail "workflow concurrency evaluator crashed (exit $PY_STATUS): $(tail -n 1 <<<"$PY_OUT")"
  fi
fi
while IFS= read -r line; do
  case "$line" in
    PASS:*)
      if [[ "$line" == *": declares"* ]] || [[ "$line" == *": group expression"* ]] || [[ "$line" == *": three"* ]] || [[ "$line" == *": main pushes"* ]] || [[ "$line" == *": release"* ]] || [[ "$line" == *": tag pushes"* ]] || [[ "$line" == *": two PRs"* ]] || [[ "$line" == *": PR group"* ]] || [[ "$line" == *": a second"* ]] || [[ "$line" == *": a superseded"* ]] || [[ "$line" == *": other branch"* ]]; then
        tl_pass "${line#PASS: }"
      fi
      ;;
    FAIL:*)
      tl_fail "${line#FAIL: }"
      ;;
  esac
done <<<"$PY_OUT"
# Static fallback evidence when PyYAML is absent: the evaluator above already
# ran on the text-extracted block, so presence of the expressions in the raw
# YAML is checked through the same PASS/FAIL lines.

tl_results
