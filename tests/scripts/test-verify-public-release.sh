#!/usr/bin/env bash
# scripts/verify-public-release.sh: the read-only public release verifier.
#
# The public release path is what a user installs from (GitHub tag + Release,
# both marketplace manifests, the site). This pins the verifier's contract:
# snapshot mode (no network), live capture through stub gh/curl, the
# incident/pending/usage exit codes and the daily workflow's shape.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

SCRIPT="$TL_REPO_ROOT/scripts/verify-public-release.sh"
WORKFLOW="$TL_REPO_ROOT/.github/workflows/public-release-check.yml"
FIXTURES="$TL_REPO_ROOT/tests/fixtures/public-release"
GOOD="$FIXTURES/good"
INCIDENT="$FIXTURES/incident-2026-12"

GOOD_SHA="a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4"
DEAD_SHA="6f453954c192dde27099d6c03738309a2f414320"
OTHER_SHA="c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f6"
# Fixed clock for the pending checks (2027-01-15T08:00:00Z). The good fixture's
# release was published 2027-01-15T03:00:00Z, exactly 300 minutes before it.
NOW_EPOCH=1800000000

run_verifier() {
  tl_run bash "$SCRIPT" "$@"
  TL_OUT+=$'\n'"$TL_ERR"
}

# fresh_copy NAME: a mutable copy of the good snapshot under $TL_TMP.
fresh_copy() {
  local dest="$TL_TMP/$1"
  mkdir -p "$dest"
  cp -a "$GOOD/." "$dest/"
  printf '%s' "$dest"
}

# shellcheck disable=SC2016  # the jq filters passed to rewrite use $vars supplied with --arg
rewrite() { # rewrite FILE JQ-FILTER...
  local file="$1"
  shift
  jq "$@" "$file" >"$TL_TMP/rewrite.json"
  mv "$TL_TMP/rewrite.json" "$file"
}

assert_file_exists "verifier script exists" "$SCRIPT"
assert_file_exists "daily workflow exists" "$WORKFLOW"

# ---- usage errors exit 2 ---------------------------------------------------
run_verifier
assert_eq "no arguments: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54
assert_eq "two-part version: exit 2" 2 "$TL_STATUS"
run_verifier --version v0.54.0
assert_eq "v-prefixed version: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --bogus
assert_eq "unknown flag: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --snapshot "$GOOD" --capture "$TL_TMP/capture"
assert_eq "snapshot and capture together: exit 2" 2 "$TL_STATUS"
run_verifier --capture "$TL_TMP/capture"
assert_eq "capture without a version to pin to: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --snapshot "$TL_TMP/no-such-dir"
assert_eq "missing snapshot directory: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --now soon --snapshot "$GOOD"
assert_eq "non-numeric --now: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --pending-grace -5 --snapshot "$GOOD"
assert_eq "negative --pending-grace: exit 2" 2 "$TL_STATUS"
run_verifier --version 0.54.0 --repo noslash --snapshot "$GOOD"
assert_eq "malformed --repo: exit 2" 2 "$TL_STATUS"

# ---- the good fixture is fully consistent ----------------------------------
run_verifier --version 0.54.0 --snapshot "$GOOD"
assert_eq "good snapshot: exit 0" 0 "$TL_STATUS"
assert_contains "good snapshot: OK line" "$TL_OUT" "OK: v0.54.0 is publicly released and consistent."
assert_not_contains "good snapshot: no FAIL" "$TL_OUT" "FAIL:"
assert_not_contains "good snapshot: no PENDING" "$TL_OUT" "PENDING:"

# A different --repo must fail the claude canonical-repo check (input error free).
run_verifier --version 0.54.0 --repo alo-exp/other --snapshot "$GOOD"
assert_eq "wrong canonical repo: exit 1" 1 "$TL_STATUS"
assert_contains "wrong canonical repo: named" "$TL_OUT" "FAIL:"

# ---- today's live state is the incident fixture ----------------------------
run_verifier --version 0.54.0 --snapshot "$INCIDENT"
assert_eq "incident snapshot: exit 1" 1 "$TL_STATUS"
assert_contains "incident snapshot: tag missing named" "$TL_OUT" "FAIL: tag v0.54.0"
assert_contains "incident snapshot: dead marketplace sha named" "$TL_OUT" "$DEAD_SHA"
assert_contains "incident snapshot: stale cursor surface named" "$TL_OUT" "FAIL:"
assert_not_contains "incident snapshot: no pending downgrade" "$TL_OUT" "PENDING:"

# ---- removing each input file in turn --------------------------------------
for f in repo.json tag-ref.json tag-object.json release.json latest.json \
  marketplace-claude.json marketplace-codex.json marketplace-tree.json site.html \
  "commit-$GOOD_SHA.json"; do
  case_dir="$(fresh_copy "missing-$f")"
  rm -f "$case_dir/$f"
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  case "$f" in
    repo.json|marketplace-claude.json|marketplace-codex.json|marketplace-tree.json|site.html)
      assert_eq "missing $f: exit 2" 2 "$TL_STATUS"
      ;;
    tag-ref.json|tag-object.json|release.json|latest.json)
      assert_eq "missing $f: exit 1" 1 "$TL_STATUS"
      assert_contains "missing $f: FAIL named" "$TL_OUT" "FAIL:"
      ;;
    *)
      assert_eq "missing $f: exit 1" 1 "$TL_STATUS"
      ;;
  esac
done

# ---- unreadable / malformed JSON is an input error (2), never a silent pass -
for f in repo.json tag-ref.json tag-object.json release.json latest.json \
  marketplace-claude.json marketplace-codex.json marketplace-tree.json \
  "commit-$GOOD_SHA.json"; do
  case_dir="$(fresh_copy "garbage-$f")"
  printf 'not json' >"$case_dir/$f"
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "unparseable $f: exit 2" 2 "$TL_STATUS"
done

# ---- mutations generated from good/ ---------------------------------------
# Private repo.
case_dir="$(fresh_copy private)"
rewrite "$case_dir/repo.json" '.private = true | .visibility = "private"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "private repo: exit 1" 1 "$TL_STATUS"
assert_contains "private repo: FAIL" "$TL_OUT" "FAIL:"

# Lightweight tag: the ref points straight at the commit, no tag-object file.
case_dir="$(fresh_copy lightweight)"
rewrite "$case_dir/tag-ref.json" --arg sha "$GOOD_SHA" '.object = {sha: $sha, type: "commit"}'
rm -f "$case_dir/tag-object.json"
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "lightweight tag: exit 1" 1 "$TL_STATUS"
assert_contains "lightweight tag: FAIL" "$TL_OUT" "FAIL:"

# Annotated tag whose object file is missing.
case_dir="$(fresh_copy tagobject-missing)"
rm -f "$case_dir/tag-object.json"
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "tag object file missing: exit 1" 1 "$TL_STATUS"

# Tag object peels to a commit that does not exist.
case_dir="$(fresh_copy peeled-missing)"
rewrite "$case_dir/tag-object.json" --arg sha "$OTHER_SHA" '.object.sha = $sha'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "peeled commit missing: exit 1" 1 "$TL_STATUS"
assert_contains "peeled commit missing: sha named" "$TL_OUT" "$OTHER_SHA"

# Draft and prerelease releases.
case_dir="$(fresh_copy draft)"
rewrite "$case_dir/release.json" '.draft = true'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "draft release: exit 1" 1 "$TL_STATUS"
assert_contains "draft release: FAIL" "$TL_OUT" "FAIL:"

case_dir="$(fresh_copy prerelease)"
rewrite "$case_dir/release.json" '.prerelease = true'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "prerelease: exit 1" 1 "$TL_STATUS"
assert_contains "prerelease: FAIL" "$TL_OUT" "FAIL:"

# latest.json naming another version.
case_dir="$(fresh_copy latest-other)"
rewrite "$case_dir/latest.json" '.tag_name = "v0.33.0"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "latest is another version: exit 1" 1 "$TL_STATUS"
assert_contains "latest is another version: FAIL" "$TL_OUT" "FAIL:"

# Invalid release notes.
case_dir="$(fresh_copy notes-invalid)"
rewrite "$case_dir/release.json" '.body = "too short"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "invalid notes: exit 1" 1 "$TL_STATUS"
assert_contains "invalid notes: FAIL" "$TL_OUT" "FAIL:"

# Duplicate marketplace entries (always an incident, never pending).
case_dir="$(fresh_copy duplicate-claude)"
rewrite "$case_dir/marketplace-claude.json" '.plugins += [.plugins[0]]'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "duplicate claude entry: exit 1" 1 "$TL_STATUS"
assert_contains "duplicate claude entry: FAIL" "$TL_OUT" "FAIL:"

case_dir="$(fresh_copy duplicate-codex)"
rewrite "$case_dir/marketplace-codex.json" '.plugins += [.plugins[0]]'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "duplicate codex entry: exit 1" 1 "$TL_STATUS"

# No silver-bullet entry at all.
case_dir="$(fresh_copy no-entry)"
rewrite "$case_dir/marketplace-claude.json" '.plugins = [.plugins[] | select(.name != "silver-bullet")]'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "no claude entry: exit 1" 1 "$TL_STATUS"

# Wrong sha / ref / version per host.
for host in claude codex; do
  mfile="marketplace-$host.json"

  case_dir="$(fresh_copy "wrong-sha-$host")"
  rewrite "$case_dir/$mfile" --arg sha "$OTHER_SHA" \
    '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $sha'
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "wrong $host sha: exit 1" 1 "$TL_STATUS"
  assert_contains "wrong $host sha: sha named" "$TL_OUT" "$OTHER_SHA"

  # The advertised sha names no commit in the repo: always an incident.
  case_dir="$(fresh_copy "dead-sha-$host")"
  rewrite "$case_dir/$mfile" --arg dead "$DEAD_SHA" \
    '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead'
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "dead $host sha: exit 1" 1 "$TL_STATUS"
  assert_contains "dead $host sha: sha named" "$TL_OUT" "$DEAD_SHA"

  # The pinned sha is right, but its commit record is missing from the repo.
  case_dir="$(fresh_copy "missing-commit-$host")"
  rm -f "$case_dir/commit-$GOOD_SHA.json"
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "missing good commit file ($host): exit 1" 1 "$TL_STATUS"

  case_dir="$(fresh_copy "wrong-ref-$host")"
  rewrite "$case_dir/$mfile" '(.plugins[] | select(.name=="silver-bullet") | .source.ref) = "v0.51.5"'
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "wrong $host ref: exit 1" 1 "$TL_STATUS"
  assert_contains "wrong $host ref: FAIL" "$TL_OUT" "FAIL:"

  case_dir="$(fresh_copy "wrong-version-$host")"
  rewrite "$case_dir/$mfile" '(.plugins[] | select(.name=="silver-bullet") | .version) = "0.51.7"'
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "wrong $host version: exit 1" 1 "$TL_STATUS"
  assert_contains "wrong $host version: FAIL" "$TL_OUT" "FAIL:"

  case_dir="$(fresh_copy "wrong-path-$host")"
  rewrite "$case_dir/$mfile" '(.plugins[] | select(.name=="silver-bullet") | .source.path) = "plugins/other"'
  run_verifier --version 0.54.0 --snapshot "$case_dir"
  assert_eq "wrong $host source path: exit 1" 1 "$TL_STATUS"
done

# Non-canonical repo per host.
case_dir="$(fresh_copy wrong-repo-claude)"
rewrite "$case_dir/marketplace-claude.json" '(.plugins[] | select(.name=="silver-bullet") | .source.repo) = "alo-exp/other"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "non-canonical claude repo: exit 1" 1 "$TL_STATUS"
assert_contains "non-canonical claude repo: FAIL" "$TL_OUT" "FAIL:"

case_dir="$(fresh_copy wrong-url-codex)"
rewrite "$case_dir/marketplace-codex.json" '(.plugins[] | select(.name=="silver-bullet") | .source.url) = "https://github.com/alo-exp/other.git"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "non-canonical codex url: exit 1" 1 "$TL_STATUS"
assert_contains "non-canonical codex url: FAIL" "$TL_OUT" "FAIL:"

# Stale cursor surface in the marketplace tree.
case_dir="$(fresh_copy cursor-present)"
rewrite "$case_dir/marketplace-tree.json" '.tree += [{path: ".cursor-plugin/marketplace.json", type: "blob"}]'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "cursor tree path: exit 1" 1 "$TL_STATUS"
assert_contains "cursor tree path: FAIL" "$TL_OUT" "FAIL:"

# Site pill at an old version.
case_dir="$(fresh_copy site-old)"
printf '%s' "$(sed 's/data-version="0.54.0"/data-version="0.53.0"/' "$case_dir/site.html")" >"$case_dir/site.html"
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "site pill old: exit 1" 1 "$TL_STATUS"
assert_contains "site pill old: FAIL" "$TL_OUT" "FAIL:"

# ---- pending window --------------------------------------------------------
# Marketplace still old, release published 30 minutes before --now.
case_dir="$(fresh_copy pending30)"
rewrite "$case_dir/marketplace-claude.json" \
  '(.plugins[] | select(.name=="silver-bullet") | .version) = "0.53.0"
   | (.plugins[] | select(.name=="silver-bullet") | .source.ref) = "v0.53.0"'
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --pending-grace 120 --snapshot "$case_dir"
# good release published_at is 300 min before NOW_EPOCH: this only pends with a
# wider grace window, checked below. With 120 it is already past grace.
assert_eq "marketplace old past grace (300m > 120m): exit 1" 1 "$TL_STATUS"

# Published 30 minutes before --now (2027-01-15T07:30:00Z), grace 120 -> pending.
case_dir="$(fresh_copy pending-30m)"
rewrite "$case_dir/release.json" '.published_at = "2027-01-15T07:30:00Z"'
rewrite "$case_dir/latest.json" '.published_at = "2027-01-15T07:30:00Z"'
rewrite "$case_dir/marketplace-claude.json" \
  '(.plugins[] | select(.name=="silver-bullet") | .version) = "0.53.0"
   | (.plugins[] | select(.name=="silver-bullet") | .source.ref) = "v0.53.0"'
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --pending-grace 120 --snapshot "$case_dir"
assert_eq "marketplace old at 30m with 120m grace: exit 3" 3 "$TL_STATUS"
assert_contains "pending names the marketplace" "$TL_OUT" "PENDING:"
assert_contains "pending names the marketplace manifest" "$TL_OUT" "marketplace-claude"
assert_not_contains "pending: no FAIL line" "$TL_OUT" "FAIL:"

# Same state at 300 minutes is an incident.
case_dir="$(fresh_copy pending-300m)"
rewrite "$case_dir/marketplace-claude.json" \
  '(.plugins[] | select(.name=="silver-bullet") | .version) = "0.53.0"
   | (.plugins[] | select(.name=="silver-bullet") | .source.ref) = "v0.53.0"'
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --pending-grace 120 --snapshot "$case_dir"
assert_eq "marketplace old at 300m with 120m grace: exit 1" 1 "$TL_STATUS"
assert_contains "past grace: FAIL" "$TL_OUT" "FAIL:"

# A dead marketplace sha inside the pending window is always an incident.
case_dir="$(fresh_copy pending-dead-sha)"
rewrite "$case_dir/release.json" '.published_at = "2027-01-15T07:30:00Z"'
rewrite "$case_dir/latest.json" '.published_at = "2027-01-15T07:30:00Z"'
rewrite "$case_dir/marketplace-claude.json" --arg dead "$DEAD_SHA" \
  '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead'
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --pending-grace 120 --snapshot "$case_dir"
assert_eq "dead sha inside pending window: exit 1" 1 "$TL_STATUS"
assert_contains "dead sha inside pending window: sha named" "$TL_OUT" "$DEAD_SHA"
assert_not_contains "dead sha inside pending window: not pending" "$TL_OUT" "PENDING:"

# ---- capture mode (stub gh + curl, no network) -----------------------------
export CAPTURE_SRC="$TL_TMP/capture-source"
mkdir -p "$CAPTURE_SRC"
cp -a "$GOOD/." "$CAPTURE_SRC/"
# The stub gh serves the good fixture's files for the endpoints the script
# captures; the marketplace manifests and tree are handed over as the decoded
# contents the real capture would write.
tl_stub gh "$(cat <<'STUB'
set -euo pipefail
src="$CAPTURE_SRC"
endpoint=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    api) shift ;;
    --jq|--header|-H) shift 2 ;;
    -f|--field) shift 2 ;;
    -*) shift ;;
    *) endpoint="$1"; shift ;;
  esac
done
case "$endpoint" in
  repos/alo-exp/silver-bullet) cat "$src/repo.json" ;;
  repos/alo-exp/silver-bullet/git/ref/tags/v0.54.0) cat "$src/tag-ref.json" ;;
  repos/alo-exp/silver-bullet/git/tags/*) cat "$src/tag-object.json" ;;
  repos/alo-exp/silver-bullet/releases/tags/v0.54.0) cat "$src/release.json" ;;
  repos/alo-exp/silver-bullet/releases/latest) cat "$src/latest.json" ;;
  repos/alo-exp/silver-bullet/commits/*) c="${endpoint##*/}"; cat "$src/commit-$c.json" ;;
  repos/alo-labs/agent-plugins/git/trees/HEAD*) cat "$src/marketplace-tree.json" ;;
  repos/alo-labs/agent-plugins/contents/.claude-plugin/marketplace.json) jq -n --slurpfile m "$src/marketplace-claude.json" '{content: ($m[0] | tojson | @base64), encoding: "base64"}' ;;
  repos/alo-labs/agent-plugins/contents/.agents/plugins/marketplace.json) jq -n --slurpfile m "$src/marketplace-codex.json" '{content: ($m[0] | tojson | @base64), encoding: "base64"}' ;;
  *) echo "unexpected endpoint: $endpoint" >&2; exit 1 ;;
esac
STUB
)"
tl_stub curl "$(cat <<'STUB'
cat "$CAPTURE_SRC/site.html"
STUB
)"
cp "$TL_BIN/gh" "$TL_BIN/gh.good"
CAPTURE_DIR="$TL_TMP/captured"
run_verifier --capture "$CAPTURE_DIR" --version 0.54.0
assert_eq "capture: exit 0" 0 "$TL_STATUS"
for f in repo.json tag-ref.json tag-object.json release.json latest.json \
  marketplace-claude.json marketplace-codex.json marketplace-tree.json site.html \
  "commit-$GOOD_SHA.json"; do
  assert_file_exists "capture wrote $f" "$CAPTURE_DIR/$f"
done
assert_eq "capture: claude manifest decoded" "0.54.0" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$CAPTURE_DIR/marketplace-claude.json")"
assert_eq "capture: codex manifest decoded" "0.54.0" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$CAPTURE_DIR/marketplace-codex.json")"
assert_eq "capture: site page written" "$(cat "$GOOD/site.html")" "$(cat "$CAPTURE_DIR/site.html")"

# An endpoint that 404s in capture writes no file, and verify then reports the
# incident instead of aborting with a usage error.
tl_stub gh "$(cat <<'STUB'
set -euo pipefail
printf 'Not Found\n' >&2
exit 1
STUB
)"
CAPTURE_DIR2="$TL_TMP/captured-missing"
run_verifier --capture "$CAPTURE_DIR2" --version 0.54.0
assert_eq "capture with every endpoint missing: incident" 1 "$TL_STATUS"
assert_contains "capture with every endpoint missing: repo FAIL" "$TL_OUT" "FAIL:"
assert_file_absent "capture with every endpoint missing: no tag-ref" "$CAPTURE_DIR2/tag-ref.json"

# ---- edge cases (coverage) -------------------------------------------------
run_verifier --version
assert_eq "option without a value: exit 2" 2 "$TL_STATUS"
run_verifier --help
assert_eq "--help: exit 0" 0 "$TL_STATUS"
assert_contains "--help: prints usage" "$TL_OUT" "Usage:"
run_verifier --version 0.54.0 --marketplace noslash --snapshot "$GOOD"
assert_eq "malformed --marketplace: exit 2" 2 "$TL_STATUS"

case_dir="$(fresh_copy tag-peels-tree)"
rewrite "$case_dir/tag-object.json" '.object.type = "tree"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "tag peels to a tree: exit 1" 1 "$TL_STATUS"
assert_contains "tag peels to a tree: named" "$TL_OUT" "does not peel to a commit"

case_dir="$(fresh_copy release-other-tag)"
rewrite "$case_dir/release.json" '.tag_name = "v0.53.0"'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "release names another tag: exit 1" 1 "$TL_STATUS"
assert_contains "release names another tag: named" "$TL_OUT" "names another tag"

case_dir="$(fresh_copy no-source-sha)"
rewrite "$case_dir/marketplace-claude.json" \
  '(.plugins[] | select(.name == "silver-bullet") | .source) |= del(.sha)'
run_verifier --version 0.54.0 --snapshot "$case_dir"
assert_eq "manifest without source.sha: exit 1" 1 "$TL_STATUS"
assert_contains "manifest without source.sha: named" "$TL_OUT" "has no source.sha"

# A manifest pinned to a real commit that is not the tag's commit.
case_dir="$(fresh_copy sha-not-tag)"
cp "$case_dir/commit-$GOOD_SHA.json" "$case_dir/commit-$OTHER_SHA.json"
rewrite "$case_dir/marketplace-codex.json" --arg sha "$OTHER_SHA" \
  '(.plugins[] | select(.name == "silver-bullet") | .source.sha) = $sha'
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --snapshot "$case_dir"
assert_eq "manifest sha is another commit: exit 1" 1 "$TL_STATUS"
assert_contains "manifest sha is another commit: named" "$TL_OUT" "is not v0.54.0"

# An unparseable publication time cannot open a pending window.
case_dir="$(fresh_copy bad-published-at)"
rewrite "$case_dir/release.json" '.published_at = "not-a-date"'
sed -i.bak 's/data-version="0.54.0"/data-version="0.53.0"/' "$case_dir/site.html"
rm -f "$case_dir/site.html.bak"
run_verifier --version 0.54.0 --now "$NOW_EPOCH" --snapshot "$case_dir"
assert_eq "unparseable published_at: incident" 1 "$TL_STATUS"
assert_not_contains "unparseable published_at: no PENDING" "$TL_OUT" "PENDING:"

# Live mode with no --capture works in a temporary directory it removes.
cp "$TL_BIN/gh.good" "$TL_BIN/gh"
run_verifier --version 0.54.0
assert_eq "live mode: exit 0" 0 "$TL_STATUS"
assert_contains "live mode: OK" "$TL_OUT" "OK: v0.54.0"

run_verifier --version 0.54.0 --site-url https://example.invalid/sb/ --now "$NOW_EPOCH" \
  --snapshot "$(fresh_copy site-url)"
assert_eq "--site-url: exit 0" 0 "$TL_STATUS"

# The site cannot be fetched.
tl_stub curl 'exit 22'
CAPTURE_DIR3="$TL_TMP/captured-nosite"
run_verifier --capture "$CAPTURE_DIR3" --version 0.54.0 --now "$NOW_EPOCH"
assert_eq "site unreachable: incident" 1 "$TL_STATUS"
assert_contains "site unreachable: named" "$TL_OUT" "could not be read"
assert_file_absent "site unreachable: no partial page" "$CAPTURE_DIR3/site.html.part"

# ---- the daily workflow ----------------------------------------------------
if python3 -c 'import yaml' >/dev/null 2>&1; then
  tl_run python3 - "$WORKFLOW" <<'PY'
import re
import sys

import yaml

data = yaml.safe_load(open(sys.argv[1], encoding="utf-8").read())
problems = []
on = data.get("on", data.get(True)) or {}
triggers = set(on) if isinstance(on, dict) else {on}
for trigger in ("schedule", "workflow_dispatch"):
    if trigger not in triggers:
        problems.append(f"missing trigger: {trigger}")
schedule = on.get("schedule") or []
if not any(entry.get("cron") == "17 21 * * *" for entry in schedule if isinstance(entry, dict)):
    problems.append("schedule is not daily 17 21 * * *")
permissions = data.get("permissions") or {}
if permissions != {"contents": "read", "issues": "write"}:
    problems.append(f"permissions are not exactly contents:read + issues:write: {permissions!r}")
pin = re.compile(r"@[0-9a-f]{40}$")
for job_name, job in (data.get("jobs") or {}).items():
    for step in (job.get("steps") or []):
        uses = step.get("uses") or ""
        if uses and not pin.search(uses):
            problems.append(f"unpinned action in job {job_name}: {uses}")
runs = "\n".join(
    step.get("run", "")
    for job in (data.get("jobs") or {}).values()
    for step in (job.get("steps") or [])
    if isinstance(step, dict)
)
for needle in (
    "scripts/verify-public-release.sh",
    'jq -r .version package.json',
    "Public release check failing",
    "release-incident",
    "github.run_id",
):
    if needle not in runs:
        problems.append(f"workflow run steps do not mention: {needle}")
for problem in problems:
    print(problem)
sys.exit(1 if problems else 0)
PY
  assert_eq "workflow: schedule, permissions and pins are as contracted" 0 "$TL_STATUS"
  if [[ "$TL_STATUS" -ne 0 ]]; then
    printf '%s\n' "$TL_OUT" "$TL_ERR"
  fi
else
  echo "SKIP: PyYAML unavailable, workflow shape not parsed"
fi

tl_results
