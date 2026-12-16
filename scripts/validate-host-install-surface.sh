#!/usr/bin/env bash
# Cross-host installation surface audit — repo layout, manifests, cache bleed.
#
# Composes validate-host-skill-surface.sh and validate-claude-agent-token-budget.sh
# with structural checks that foreign host bundles never appear on the wrong surface.
#
# Usage:
#   scripts/validate-host-install-surface.sh [--repo-root PATH]
#   scripts/validate-host-install-surface.sh --cache-root PATH --host claude|codex
#   scripts/validate-host-install-surface.sh --repo-root PATH --host all|claude|codex

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"
cache_root=""
host_filter="all"
max_claude_tokens=14000

need_value() {
  if [[ "$1" -lt 2 ]]; then
    printf 'validate-host-install-surface: %s requires a value\n' "$2" >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-root)
      need_value "$#" "$1"
      repo_root="${2:-}"
      shift 2
      ;;
    --cache-root)
      need_value "$#" "$1"
      cache_root="${2:-}"
      shift 2
      ;;
    --host)
      need_value "$#" "$1"
      host_filter="${2:-}"
      shift 2
      ;;
    --max-claude-tokens)
      need_value "$#" "$1"
      max_claude_tokens="${2:-}"
      shift 2
      ;;
    -h|--help)
      sed -n '1,14p' "$0"
      exit 0
      ;;
    *)
      printf 'validate-host-install-surface: unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

# shellcheck source=scripts/lib/agent-bundle-paths.sh
source "${script_dir}/lib/agent-bundle-paths.sh"

if ! command -v python3 >/dev/null 2>&1; then
  printf 'validate-host-install-surface: python3 required\n' >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  printf 'validate-host-install-surface: jq required\n' >&2
  exit 1
fi

skill_surface_script="${script_dir}/validate-host-skill-surface.sh"
token_budget_script="${script_dir}/validate-claude-agent-token-budget.sh"

run_repo_checks() {
  local filter="$1"
  python3 - "$repo_root" "$filter" <<'PY'
from __future__ import annotations

import json
import sys
from pathlib import Path

repo_root = Path(sys.argv[1])
host_filter = sys.argv[2]
failures: list[str] = []
host_ok: dict[str, bool] = {"claude": True, "codex": True}


def fail(host: str, message: str) -> None:
    host_ok[host] = False
    failures.append(f"[{host}] {message}")


def should_check(host: str) -> bool:
    return host_filter in {"all", host}


agents_root = repo_root / "agents"
host_bundles = repo_root / "host-bundles"

if should_check("claude"):
    claude_bundle = agents_root / "claude"
    if not claude_bundle.is_dir():
        fail("claude", "missing agents/claude bundle")
    if agents_root.is_dir():
        foreign = sorted(
            child.name
            for child in agents_root.iterdir()
            if child.is_dir() and child.name not in {"claude"}
        )
        for name in foreign:
            fail("claude", f"foreign host directory agents/{name} (only agents/claude allowed)")
    for stray in ("codex",):
        if (agents_root / stray).exists():
            fail("claude", f"agents/{stray} must not exist — use host-bundles/{stray}")

    manifest = repo_root / ".claude-plugin" / "plugin.json"
    if not manifest.is_file():
        fail("claude", "missing .claude-plugin/plugin.json")
    else:
        data = json.loads(manifest.read_text())
        skills = data.get("skills", "")
        if skills != "./agents/claude":
            fail("claude", f".claude-plugin skills path must be ./agents/claude — got {skills!r}")
        if data.get("agents"):
            fail("claude", ".claude-plugin must not declare agents (skills path is sufficient; Claude schema rejects agents)")
        if "commands" in data:
            fail("claude", ".claude-plugin must not declare commands")

    if (repo_root / "commands").is_dir():
        fail("claude", "repo-root commands/ must not exist")

    # Claude plugin auto-discovers agents/<subdir>/ as silver-bullet:<subdir>: namespaces.
    forbidden_ns = (":codex:", "silver-bullet:codex")
    if claude_bundle.is_dir():
        for skill in sorted(claude_bundle.glob("**/SKILL.md")):
            text = skill.read_text(errors="ignore")
            for needle in forbidden_ns:
                if needle in text:
                    fail(
                        "claude",
                        f"{skill.relative_to(repo_root)}: contains foreign namespace ref {needle!r}",
                    )
                    break
            meta_name = ""
            for line in text.splitlines():
                if line.strip() == "---":
                    break
                if line.startswith("name:"):
                    meta_name = line.split(":", 1)[1].strip()
                    break
            for prefix in ("silver-bullet:codex:",):
                if meta_name.startswith(prefix):
                    fail(
                        "claude",
                        f"{skill.relative_to(repo_root)}: agent name {meta_name!r} is a foreign host namespace",
                    )

if should_check("codex"):
    codex_bundle = host_bundles / "codex"
    if not codex_bundle.is_dir():
        fail("codex", "missing host-bundles/codex")
    if (agents_root / "codex").exists():
        fail("codex", "agents/codex must not exist — use host-bundles/codex")

    codex_manifest = repo_root / "plugins" / "silver-bullet" / ".codex-plugin" / "plugin.json"
    if not codex_manifest.is_file():
        fail("codex", "missing plugins/silver-bullet/.codex-plugin/plugin.json")
    else:
        data = json.loads(codex_manifest.read_text())
        if data.get("skills"):
            fail("codex", ".codex-plugin must not declare skills (uses skill-source mirror)")
        if data.get("agents"):
            fail("codex", ".codex-plugin must not declare agents path")
        if "commands" in data:
            fail("codex", ".codex-plugin must not declare commands (Codex uses the native skill-source mirror)")

    pkg = repo_root / "plugins" / "silver-bullet"
    if pkg.is_dir():
        for forbidden in ("skills", ".generated-skills"):
            if (pkg / forbidden).exists():
                fail("codex", f"plugins/silver-bullet/{forbidden} must not ship in Codex package")
        agents_pkg = pkg / "agents"
        if agents_pkg.is_dir():
            for child in agents_pkg.iterdir():
                if child.is_dir():
                    fail(
                        "codex",
                        f"plugins/silver-bullet/agents/{child.name} must not ship in Codex package",
                    )
        if not (pkg / "skill-source").is_dir():
            fail("codex", "plugins/silver-bullet/skill-source missing")

if host_bundles.is_dir() and should_check("claude"):
    if (host_bundles / "claude").exists():
        fail("claude", "host-bundles/claude must not exist — Claude bundle lives under agents/claude")

print("validate-host-install-surface: repo layout summary")
for host in ("claude", "codex"):
    if not should_check(host):
        continue
    status = "OK" if host_ok[host] else "FAIL"
    print(f"  {host}: {status}")

if failures:
    print("validate-host-install-surface: repo violations:", file=sys.stderr)
    for line in failures:
        print(f"  {line}", file=sys.stderr)
    raise SystemExit(1)
PY
}

run_cache_checks() {
  local root="$1"
  local host="$2"
  python3 - "$root" "$host" <<'PY'
from __future__ import annotations

import json
import sys
from pathlib import Path

cache_root = Path(sys.argv[1])
host = sys.argv[2]
failures: list[str] = []

if not cache_root.is_dir():
    print(f"validate-host-install-surface: cache root missing: {cache_root}", file=sys.stderr)
    raise SystemExit(1)

agents = cache_root / "agents"


def forbid(path: Path, label: str) -> None:
    if path.exists():
        failures.append(f"[{host}] cache bleed: {label} present at {path.relative_to(cache_root)}")


def require(path: Path, label: str) -> None:
    if not path.is_dir():
        failures.append(f"[{host}] cache missing required {label}: {path.relative_to(cache_root)}")


if host == "claude":
    require(agents / "claude", "agents/claude")
    forbid(agents / "codex", "agents/codex")
    forbid(cache_root / "host-bundles", "host-bundles")
    forbid(cache_root / "commands", "commands")
    if agents.is_dir():
        foreign = [
            child.name
            for child in agents.iterdir()
            if child.is_dir() and child.name != "claude"
        ]
        for name in foreign:
            failures.append(f"[claude] cache bleed: agents/{name}")

elif host == "codex":
    forbid(agents / "claude", "agents/claude")
    forbid(agents / "codex", "agents/codex")
    forbid(cache_root / "host-bundles", "host-bundles")
    if agents.is_dir():
        foreign = [
            child.name
            for child in agents.iterdir()
            if child.is_dir()
        ]
        for name in foreign:
            failures.append(f"[codex] cache bleed: agents/{name}")
    if not (cache_root / "skill-source").is_dir() and not (cache_root / "hooks").is_dir():
        failures.append("[codex] cache missing skill-source/ and hooks/ — not a Codex package root")

    migrated_commands = cache_root / ".codex-plugin" / "migrated-command-skills"
    if migrated_commands.exists():
        stale = sorted(path.name for path in migrated_commands.glob("source-command-*") if path.is_dir())
        label = ", ".join(stale[:3]) if stale else migrated_commands.name
        failures.append(
            f"[codex] stale command-migration surface present: {label}; remove source-command-* artifacts"
        )

else:
    print(f"validate-host-install-surface: unknown host for cache check: {host}", file=sys.stderr)
    raise SystemExit(2)

# Resolver (P5 thin install): every symlink and every path the installed
# manifests reference must resolve INSIDE this cache root. A dangling or
# escaping link means the install silently depends on files outside it
# (e.g. a developer checkout), which a fat-tree smoke cannot see.
def _inside(path):
    try:
        return path.resolve().is_relative_to(cache_root.resolve())
    except Exception:
        return False

for entry in sorted(cache_root.rglob("*")):
    if entry.is_symlink():
        target = entry.resolve()
        if not target.exists():
            failures.append(f"[{host}] dangling symlink: {entry.relative_to(cache_root)}")
        elif not _inside(target) and target != cache_root.resolve():
            failures.append(f"[{host}] symlink escapes install: {entry.relative_to(cache_root)}")

import re as _re
_manifests = (".claude-plugin/plugin.json",) if host == "claude" else (".codex-plugin/plugin.json",)
for manifest_rel in _manifests:
    manifest = cache_root / manifest_rel
    if not manifest.is_file():
        continue
    try:
        mdata = json.loads(manifest.read_text())
    except Exception:
        continue
    for key in ("skills", "hooks", "agents"):
        val = mdata.get(key)
        if isinstance(val, str) and val:
            target = (cache_root / val).resolve()
            if not target.exists():
                failures.append(f"[{host}] {manifest_rel} {key}={val} missing")
            elif not _inside(target):
                failures.append(f"[{host}] {manifest_rel} {key} escapes install")

hooks_file = cache_root / "hooks" / "hooks.json"
if hooks_file.is_file():
    try:
        hdata = json.loads(hooks_file.read_text())
    except Exception:
        hdata = {}
    def _walk(obj):
        if isinstance(obj, dict):
            cmd = obj.get("command")
            if isinstance(cmd, str):
                # The placeholder form must resolve inside this cache. An
                # absolute hooks/ path inside the cache must exist; one
                # outside it is judged by the host rules below.
                for prog in _re.findall(r"\$\{CLAUDE_PLUGIN_ROOT\}(/[^\s\"']+)", cmd):
                    if not (cache_root / prog.lstrip("/")).exists():
                        failures.append(f"[{host}] hook command missing: {prog}")
                for prog in _re.findall(r"(?:^|[\s\"'])((?:/[^\s\"']*?/hooks/[^\s\"']+))", cmd):
                    resolved = Path(prog)
                    try:
                        inside = resolved.resolve().is_relative_to(cache_root.resolve())
                    except Exception:
                        inside = False
                    if inside:
                        if not resolved.exists():
                            failures.append(f"[{host}] hook command missing: {prog}")
                    elif host == "codex" and not resolved.exists():
                        # A dangling absolute hook path is broken in every
                        # layout. An existing one outside this cache is the
                        # fat checkouts' documented shape (the installer
                        # rewrites cache hooks to the marketplace package it
                        # keeps as source of truth, R7-09), so: only the
                        # public/thin cache, whose hooks must be
                        # self-contained, fails on an outside path. The
                        # public installer validates before the rewrite, on
                        # the placeholder form, so this never fires there.
                        failures.append(f"[{host}] hook command missing: {prog}")
                    elif host != "codex":
                        failures.append(f"[{host}] hook command escapes install: {prog}")
            for v in obj.values():
                _walk(v)
        elif isinstance(obj, list):
            for v in obj:
                _walk(v)
    _walk(hdata.get("hooks", {}))

if failures:
    print(f"validate-host-install-surface: cache violations ({host}):", file=sys.stderr)
    for line in failures:
        print(f"  {line}", file=sys.stderr)
    raise SystemExit(1)

print(f"validate-host-install-surface: cache OK for host={host} ({cache_root})")
PY
}

exit_code=0

if [[ -n "$cache_root" ]]; then
  if [[ "$host_filter" == "all" ]]; then
    printf 'validate-host-install-surface: --cache-root requires --host claude|codex\n' >&2
    exit 2
  fi
  run_cache_checks "$cache_root" "$host_filter" || exit_code=1
else
  if [[ "$host_filter" == "all" || "$host_filter" == "claude" || "$host_filter" == "codex" ]]; then
    run_repo_checks "$host_filter" || exit_code=1
  else
    printf 'validate-host-install-surface: invalid --host %s\n' "$host_filter" >&2
    exit 2
  fi

  # Sub-validators run through bash, so a checkout or archive that dropped the
  # exec bits still runs them; a missing one is a failure, never a silent skip.
  if [[ -f "$skill_surface_script" ]]; then
    if ! bash "$skill_surface_script" --repo-root "$repo_root"; then
      exit_code=1
    fi
  else
    printf 'validate-host-install-surface: missing sub-validator %s\n' "$skill_surface_script" >&2
    exit_code=1
  fi

  if [[ "$host_filter" == "all" || "$host_filter" == "claude" ]]; then
    if [[ -f "$token_budget_script" ]]; then
      if ! bash "$token_budget_script" --repo-root "$repo_root" --max-tokens "$max_claude_tokens"; then
        exit_code=1
      fi
    else
      printf 'validate-host-install-surface: missing sub-validator %s\n' "$token_budget_script" >&2
      exit_code=1
    fi
  fi
fi

if [[ "$exit_code" -eq 0 ]]; then
  echo "validate-host-install-surface: OK — no cross-host installation bleed detected"
fi
exit "$exit_code"
