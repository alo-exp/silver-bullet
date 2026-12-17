#!/usr/bin/env bash
# P13e coverage lane: behaviour tests for the lines of
# hooks/lib/completion-audit/release-decision.sh that the existing hook-level
# suites cannot reach (measured 83.0% at c6bc540). The decision function is
# exercised in a subshell through its documented caller contract (deploy-tier
# globals + has_skill/sb_ci_* helpers), against a real git repo with a bare
# remote; gh, jq and mktemp are PATH stubs inside the test temp dir and fail
# on purpose where a fallback arm is under test. Each case asserts the
# observable decision (allow, or deny with the exact reason text).
#
# Line map (c6bc540 numbering, unchanged in this tree):
#   slug forms 55-59, unparsable 66 ............ section 1 (direct calls)
#   handoff default 439 ........................ section 2 (direct calls)
#   non-literal tag 136-137, missing tag 148-149, blob tag 151/154-155,
#   peel fallback 159, sha mismatch 161-162 .... section 3
#   canonical: config jq fail 82, cd fail 86, catalog jq fail 89,
#   package-repo match 93-94, package jq fail 91, slug fail 98,
#   approved-version jq fail 116 -> package.json 119, registry absent 233
#   ............................................ section 4
#   integrity helper missing 212-213, plugin-root cd fail 282,
#   ledger helper missing 320-321 .............. section 5
#   mktemp fail 344, decide fail 350, fetch error 354-355, blank diagnostic
#   lines 362/384, no diagnostic line 391 ....... section 6
#   marketplace: gh missing 399-400, no Release 403-404, jq fails 406-408,
#   prerelease 414-415, target differs 418-419, remote peeled tag 197-201
#   ............................................ section 7
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
set -E
trap 'printf "FAIL: unexpected exit %s at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR

REAL_GIT="$(command -v git)"
REAL_JQ="$(command -v jq)"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"

# ── caller-contract harness (sourced inside each decision subshell) ─────────
RD_HARNESS="$TL_TMP/rd-harness.sh"
cat >"$RD_HARNESS" <<'HARNESS'
# shellcheck shell=bash
source "$RD_REPO_ROOT/hooks/lib/ci-decision.sh"
state_contents="$(cat "${RD_STATE:-/nonexistent}" 2>/dev/null || true)"
has_skill() { grep -Fqx -- "$1" <<<"$state_contents" 2>/dev/null; }
sb_skill_is_installed() { return 0; }
sb_iv_jq() { jq "$@" <"${RD_IV_FILE:-/dev/null}"; }
sb_runtime_in_test_sandbox() { return 0; }
sb_ci_fetch_runs() {
  if [[ -n "${RD_CI_FETCH_FAIL:-}" && -f "$RD_CI_FETCH_FAIL" ]]; then
    printf '%s' "$(cat "$RD_CI_FETCH_FAIL")" >"$4"
    return 1
  fi
  cp "${RD_CI_RUNS:-/nonexistent}" "$3" || { printf 'transient' >"$4"; return 1; }
}
if [[ "${RD_STUB_INTEGRITY_OK:-}" == "1" ]]; then
  sb_core_rules_integrity_ok() { return 0; }
fi
if [[ "${RD_PRELOAD_INTEGRITY:-}" == "1" ]]; then
  # shellcheck source=/dev/null
  source "$RD_REPO_ROOT/hooks/lib/core-rules-integrity.sh"
fi
if [[ -n "${RD_CI_DECIDE_STUB:-}" && -f "$RD_CI_DECIDE_STUB" ]]; then
  # shellcheck source=/dev/null
  source "$RD_CI_DECIDE_STUB"
fi
HARNESS
export TL_REPO_ROOT RD_REPO_ROOT="$TL_REPO_ROOT"
RD_FILE="$TL_REPO_ROOT/hooks/lib/completion-audit/release-decision.sh"
# Direct-call surface in this shell (slug/canonical/handoff unit cases).
# shellcheck source=../../hooks/lib/completion-audit/release-decision.sh
source "$RD_FILE"
sb_iv_jq() { jq "$@" <"${RD_IV_FILE:-/dev/null}"; }

PLUGIN="$(tl_fake_plugin_root)"

# git stub: ls-remote reads the bare remote ($RD_BARE); everything else passes through.
{
  printf '#!/usr/bin/env bash\n'
  printf 'if [[ "$*" == *"ls-remote"* ]]; then exec %q -C "${RD_BARE:?}" ls-remote . "${@: -1}"; fi\n' "$REAL_GIT"
  printf 'exec %q "$@"\n' "$REAL_GIT"
} >"$TL_BIN/git"
chmod +x "$TL_BIN/git"
# gh stub: RD_GH_MODE=fail fails; otherwise prints $RD_GH_RELEASE_FILE.
{
  printf '#!/usr/bin/env bash\n'
  printf 'if [[ "${RD_GH_MODE:-ok}" == "fail" ]]; then printf "gh stubbed failure\\n" >&2; exit 1; fi\n'
  printf 'cat "${RD_GH_RELEASE_FILE:-/dev/null}"\n'
} >"$TL_BIN/gh"
chmod +x "$TL_BIN/gh"

# jq fault stub: exits 1 when any argument contains a needle from $TL_TMP/jq-needles.
install_jq_fault() {
  local dir="$1"
  mkdir -p "$dir"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'while IFS= read -r n; do [[ -n "$n" ]] || continue; for a in "$@"; do [[ "$a" == *"$n"* ]] && exit 1; done; done < %q\n' "$TL_TMP/jq-needles"
    printf 'exec %q "$@"\n' "$REAL_JQ"
  } >"$dir/jq"
  chmod +x "$dir/jq"
}

state() { printf '%s\n' "$@" >"$RD_STATE"; }

# run_decision KIND TAG [VAR=value ...]: sets RD_DECISION (allow|deny|error) and RD_REASON.
RD_SCRIPT='set -o pipefail
cd "$RD_ROOT" || exit 70
# shellcheck disable=SC1090
source "$RD_HARNESS" || exit 70
# shellcheck disable=SC1090
source "$RD_FILE" || exit 70
if ca_release_decision "$RD_KIND" "$RD_TAG"; then printf "ALLOW\n"; else printf "DENY\n%s\n" "$CA_RELEASE_DECISION_REASON"; fi'
run_decision() {
  local kind="$1" tag="$2"; shift 2
  local out_file="$TL_TMP/.rd-out" rd_rc=0 first=""
  env RD_KIND="$kind" RD_TAG="$tag" RD_ROOT="${RD_ROOT:-$PROJ}" RD_HARNESS="$RD_HARNESS" RD_FILE="$RD_FILE" RD_REPO_ROOT="$TL_REPO_ROOT" TL_REPO_ROOT="$TL_REPO_ROOT" \
    SB_IV_ROOT="$SB_IV_ROOT" _lib_dir="$_lib_dir" \
    CA_RELEASE_COMMIT_SHA="${CA_RELEASE_COMMIT_SHA:-}" \
    CA_RELEASE_REMOTE_TAG_REQUIRED="${CA_RELEASE_REMOTE_TAG_REQUIRED:-false}" \
    CA_RELEASE_REQUIRED_SKILLS="${CA_RELEASE_REQUIRED_SKILLS:-inst-a inst-b silver-create-release}" \
    CA_RELEASE_SKIP_SKILLS="${CA_RELEASE_SKIP_SKILLS:-false}" \
    release_require_pre_release_quality_gate="${release_require_pre_release_quality_gate:-false}" \
    quality_gate_state_file="${quality_gate_state_file:-/nonexistent-qg}" \
    SILVER_BULLET_INSTALLED_PLUGINS_FILE="${SILVER_BULLET_INSTALLED_PLUGINS_FILE:-$TL_TMP/no-registry.json}" \
    "$@" bash -c "$RD_SCRIPT" _ >"$out_file" 2>"$TL_TMP/.rd-err" || rd_rc=$?
  RD_DECISION=error; RD_REASON=""
  first="$(head -n 1 "$out_file" 2>/dev/null || true)"
  if [[ "$first" == "ALLOW" ]]; then
    RD_DECISION=allow
  elif [[ "$first" == "DENY" ]]; then
    RD_DECISION=deny; RD_REASON="$(tail -n +2 "$out_file")"
  else
    RD_REASON="subshell rc=$rd_rc: $(cat "$TL_TMP/.rd-err" 2>/dev/null || true)"
  fi
}
assert_allow() { if [[ "$RD_DECISION" != "allow" ]]; then printf 'DIAG %s: decision=%s reason=%s err=%s\n' "$1" "$RD_DECISION" "$RD_REASON" "$(cat "$TL_TMP/.rd-err" 2>/dev/null || true)" >&2; fi; assert_eq "$1" "allow" "$RD_DECISION"; }
assert_deny() { # name needle
  assert_eq "$1: denied" "deny" "$RD_DECISION"
  assert_contains "$1: reason" "$RD_REASON" "$2"
}

# write_runs SHA: green/red/mixed/missing CI fixtures for the generic decider.
write_runs() {
  jq -cn --arg sha "$1" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}}]' >"$TL_TMP/runs-green.json"
  jq -cn --arg sha "$1" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"failure",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}}]' >"$TL_TMP/runs-red.json"
  jq -cn --arg sha "$1" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}},{id:102,name:"Test",path:".github/workflows/test.yml",event:"push",status:"completed",conclusion:"failure",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}}]' >"$TL_TMP/runs-mixed.json"
  printf '[]\n' >"$TL_TMP/runs-empty.json"
  cp "$TL_TMP/runs-green.json" "$RD_CI_RUNS"
}

good_registry() { printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.54.0"}]}}' >"$TL_TMP/registry.json"; }
stale_registry() { printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.1.0"}]}}' >"$TL_TMP/registry.json"; }

new_proj() { # name [jq-filter over the default config]
  local name="$1" filter="${2:-.}"
  PROJ="$TL_TMP/proj-$name"
  BARE="$TL_TMP/proj-$name.bare.git"
  git init -q -b main "$PROJ"
  git -C "$PROJ" config user.email "t@e.x"; git -C "$PROJ" config user.name "T"; git -C "$PROJ" config commit.gpgsign false
  mkdir -p "$PROJ/.planning/phases/launch-readiness-adversarial-review" "$PROJ/docs/audits/sentinel-skills"
  printf -- '---\nstatus: clean\ndiscovery_clean_streak: 2\n---\nbody\n' >"$PROJ/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
  printf '{"audit-skill":{"status":"clean","findings_open":0}}\n' >"$PROJ/docs/audits/sentinel-skills/manifest.json"
  printf '{"version":"0.54.0"}\n' >"$PROJ/package.json"
  printf 'x\n' >"$PROJ/code.txt"
  jq -n --arg v "$CFG_VERSION" "{config_version:\$v, sb_initiated:true, project:{active_workflow:\"full-dev-cycle\"}, release:{canonical_repo:\"acme/app\", approved_plugin_version:\"0.54.0\"}, skills:{required_planning:[\"inst-a\"], required_deploy:[\"inst-a\",\"inst-b\"], required_release:[\"silver-create-release\"]}} | $filter" >"$PROJ/.silver-bullet.json"
  git -C "$PROJ" add -A; git -C "$PROJ" commit -q -m init
  SHA="$(git -C "$PROJ" rev-parse HEAD)"
  git -C "$PROJ" tag -a v0.1.0 -m "release v0.1.0" "$SHA"
  printf 'y\n' >>"$PROJ/code.txt"; git -C "$PROJ" commit -qam second
  SHA2="$(git -C "$PROJ" rev-parse HEAD)"
  git -C "$PROJ" tag -a vother -m "other" "$SHA2"
  git init -q --bare "$BARE"
  git -C "$PROJ" remote add origin "$BARE"
  git -C "$PROJ" push -q "$BARE" "$SHA:refs/heads/main" v0.1.0 "$SHA2:refs/heads/topic"
  git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"
  export OTHER_SHA="$SHA2" RD_BARE="$BARE" RD_IV_FILE="$PROJ/.silver-bullet.json"
  export RD_STATE="$TL_TMP/state-$name" RD_CI_RUNS="$TL_TMP/runs.json"
  SB_IV_ROOT="$PROJ"; _lib_dir="$PLUGIN/hooks/lib"
  CA_RELEASE_COMMIT_SHA=""; CA_RELEASE_REMOTE_TAG_REQUIRED=false
  release_require_pre_release_quality_gate=false
  quality_gate_state_file="$TL_TMP/qg-markers-$name"
  printf '%s\n' adversarial-review-clean sentinel-skills-clean quality-gate-stage-3 full-test-suite-rerun >"$quality_gate_state_file"
  state inst-a inst-b silver-create-release
  good_registry
  export SILVER_BULLET_INSTALLED_PLUGINS_FILE="$TL_TMP/registry.json"
  write_runs "$SHA"
  jq -cn --arg sha "$SHA" '{tag_name:"v0.1.0",target_commitish:$sha,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"
  export RD_GH_RELEASE_FILE="$TL_TMP/gh-release.json"
}

# seed_ledger SHA: a real quality-gate ledger for the tag commit (mirrors cov-a-ca).
seed_ledger() {
  rm -f "$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl" "$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"
  (
    cd "$PROJ" || exit 1
    # shellcheck source=../../hooks/lib/quality-gate-ledger.sh
    source "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh"
    local stg
    for stg in 1 2 3 4a; do
      QG_STAGE="$stg" QG_SHA="$1" QG_PERFORMER="sess-seed" QG_TOOL="Bash" \
        QG_COMMAND="seed" QG_EXIT=0 QG_ARTIFACTS='{}' sb_quality_gate_append >/dev/null || return 1
    done
    QG_STAGE=4a QG_SHA="$1" QG_PERFORMER="sess-owner" QG_PREFIX="${1:0:7}" \
      sb_quality_gate_append_approval >/dev/null || return 1
    QG_STAGE=manual-review QG_SHA="$1" QG_PERFORMER="sess-owner" QG_PREFIX="${1:0:7}" \
      sb_quality_gate_append_approval >/dev/null || return 1
    QG_STAGE=4b QG_SHA="$1" QG_PERFORMER="sess-seed" QG_TOOL="Bash" \
      QG_COMMAND="seed" QG_EXIT=0 QG_ARTIFACTS='{}' sb_quality_gate_append >/dev/null || return 1
  )
}

new_proj main

# ── 1. slug parsing: every remote form, and the unparsable shapes ───────────
slug_of() { # url -> SLUG_OUT / SLUG_RC
  git -C "$PROJ" config remote.origin.url "$1"
  SLUG_RC=0; SLUG_OUT="$(ca_release_slug "$PROJ" 2>/dev/null)" || SLUG_RC=$?
}
slug_of "https://github.com/acme/app.git";        assert_eq "slug https" "acme/app" "$SLUG_OUT"; assert_eq "slug https rc" 0 "$SLUG_RC"
slug_of "http://github.com/acme/app.git";         assert_eq "slug http (55)" "acme/app" "$SLUG_OUT"
slug_of "git@github.com:acme/app.git";            assert_eq "slug git@ (56)" "acme/app" "$SLUG_OUT"
slug_of "ssh://git@github.com/acme/app.git";      assert_eq "slug ssh path (57)" "acme/app" "$SLUG_OUT"
slug_of "ssh://git@github.com:2222/acme/app.git"; assert_eq "slug ssh port (58)" "acme/app" "$SLUG_OUT"
slug_of "git://github.com/acme/app.git";          assert_eq "slug git protocol (59)" "acme/app" "$SLUG_OUT"
slug_of "https://github.com/acme/app/";           assert_eq "slug trailing slash trimmed" "acme/app" "$SLUG_OUT"
slug_of "https://gitlab.com/acme/app.git";        assert_eq "slug non-github rc" 1 "$SLUG_RC"
slug_of "https://github.com/";                    assert_eq "slug empty owner/repo rc (66)" 1 "$SLUG_RC"
slug_of "https://github.com/acme/";               assert_eq "slug empty repo rc (66)" 1 "$SLUG_RC"
slug_of "https://github.com/acme/app/extra";      assert_eq "slug nested repo rc (66)" 1 "$SLUG_RC"
slug_of "$BARE"; slug_of ""; assert_eq "slug unconfigured origin rc (51-52)" 1 "$SLUG_RC"                                  assert_eq "slug local path rc" 1 "$SLUG_RC"
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"

# ── 2. handoff strings, including the default arm (439) ─────────────────────
assert_eq "handoff tag_push" "git push origin v1.2.3" "$(ca_release_handoff tag_push v1.2.3 abc)"
assert_eq "handoff release_create" 'gh release create v1.2.3 --verify-tag --title "v1.2.3" --notes-file notes.md' "$(ca_release_handoff release_create v1.2.3 abc)"
assert_eq "handoff marketplace_publish" "bash scripts/sync-release-marketplace-versions.sh --publish 1.2.3" "$(ca_release_handoff marketplace_publish v1.2.3 abc)"
assert_eq "handoff default kind (439)" "git push origin v1.2.3" "$(ca_release_handoff something_else v1.2.3 abc)"

# ── 3. tag resolution blocks ────────────────────────────────────────────────
run_decision tag_push v0.1.0
assert_allow "baseline tag push fully satisfied"
run_decision tag_push 'v0.1.0$(id)'
assert_deny "non-literal tag (136-137)" "cannot determine release tag: the tag name in the command is not a literal tag"
run_decision tag_push ''
assert_deny "empty tag (136-137)" "cannot determine release tag"
run_decision tag_push v9.9.9
assert_deny "tag missing with no local ref (148-149)" "cannot determine release commit: tag v9.9.9 does not exist in this checkout"
# A blob tag: local_ref exists, peeling to a commit fails (151 || true, 154-155).
BLOB="$(git -C "$PROJ" hash-object -w code.txt)"
git -C "$PROJ" update-ref refs/tags/vblob "$BLOB"
run_decision tag_push vblob
assert_deny "blob tag does not point at a commit (154-155)" "tag vblob does not point at a commit in this checkout"
# Characterization (159 || true): with a caller-supplied release sha, an
# unpeelable local tag has nothing to compare against, so the mismatch check
# is skipped and the decision proceeds on the supplied sha.
CA_RELEASE_COMMIT_SHA="$SHA" run_decision tag_push vblob
assert_allow "caller sha governs over unpeelable local tag (159 fallback)"
CA_RELEASE_COMMIT_SHA="$OTHER_SHA" run_decision release_create v0.1.0
assert_deny "tag sha differs from release commit (161-162)" "points at $SHA but the release commit is $OTHER_SHA"
CA_RELEASE_COMMIT_SHA=""
# http origin parses to the canonical slug, so the foreign-origin check passes.
git -C "$PROJ" config remote.origin.url "http://github.com/acme/app.git"
run_decision tag_push v0.1.0
assert_allow "http origin is the canonical repo (55 decision-level)"
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"

# ── 4. canonical slug and approved version fallbacks ────────────────────────
# Config variants live in RD_IV_FILE; the verified-config reader (sb_iv_jq in
# the harness) reads whichever file the test points at.
jq -n --arg v "$CFG_VERSION" '{config_version:$v, release:{approved_plugin_version:"0.54.0"}}' >"$TL_TMP/cfg-nopin.json"
jq -n --arg v "$CFG_VERSION" '{config_version:$v, release:{canonical_repo:"acme/app", approved_plugin_version:"0.54.0"}}' >"$TL_TMP/cfg-pin.json"
FB_JQ="$TL_TMP/fb-jq"; install_jq_fault "$FB_JQ"
# 82 || true + 116 || true: the verified-config jq fails for both pins, so the
# canonical slug falls back to the origin and the approved version to
# package.json at the release commit.
printf 'canonical_repo\napproved_plugin_version\n' >"$TL_TMP/jq-needles"
export RD_IV_FILE="$TL_TMP/cfg-pin.json"
run_decision tag_push v0.1.0 PATH="$FB_JQ:$PATH"
assert_allow "config jq failure falls back to origin + package.json (82, 116)"
stale_registry
run_decision tag_push v0.1.0 PATH="$FB_JQ:$PATH"
assert_deny "fallback approved version is package.json at the sha (116-119)" "not the approved v0.54.0 for v0.1.0"
good_registry
# 119 || true: even package.json's version unreadable -> no approved version,
# so the installed-plugin check is skipped rather than guessed.
printf 'approved_plugin_version\n.version // ""\n' >"$TL_TMP/jq-needles"
stale_registry
run_decision tag_push v0.1.0 PATH="$FB_JQ:$PATH"
assert_allow "unreadable package.json version skips the installed check (119)"
good_registry
: >"$TL_TMP/jq-needles"
# 93-94: no config pin; the plugin catalog slug wins when package.json's
# repository matches it, and the foreign origin is refused by name.
printf '{"version":"0.54.0","repository":{"url":"https://github.com/alo-exp/silver-bullet.git"}}\n' >"$PROJ/package.json"
export RD_IV_FILE="$TL_TMP/cfg-nopin.json"
run_decision tag_push v0.1.0
assert_deny "catalog slug is canonical when package.json matches (93-94)" "is not the project's canonical repository (alo-exp/silver-bullet)"
# 89 || true: the catalog read fails -> origin fallback -> allowed.
printf '.repo // empty\n' >"$TL_TMP/jq-needles"
run_decision tag_push v0.1.0 PATH="$FB_JQ:$PATH"
assert_allow "catalog read failure falls back to the origin slug (89)"
: >"$TL_TMP/jq-needles"
# 91 || true: the package.json repository read fails -> no catalog match ->
# origin fallback -> allowed.
printf '.repository.url\n' >"$TL_TMP/jq-needles"
run_decision tag_push v0.1.0 PATH="$FB_JQ:$PATH"
assert_allow "package repository read failure falls back to origin (91)"
: >"$TL_TMP/jq-needles"
printf '{"version":"0.54.0"}\n' >"$PROJ/package.json"
# 98 || true: a non-github origin has no slug; with no pin and no catalog
# match the canonical slug is empty and the origin is canonical for itself.
git -C "$PROJ" config remote.origin.url "$BARE"
run_decision tag_push v0.1.0
assert_allow "non-github origin with no pin is self-canonical (98)"
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"
export RD_IV_FILE="$PROJ/.silver-bullet.json"
# 86 || true (direct): the plugin-root cd fails, so the catalog path is
# unusable and the origin slug is printed.
CANON_OUT="$( (cd "$PROJ" || exit 70; RD_IV_FILE="$TL_TMP/cfg-nopin.json"; _lib_dir="$TL_TMP/ghost/nope/lib"; root="$PROJ"; sb_iv_jq() { jq "$@" <"$RD_IV_FILE"; }; ca_release_canonical_slug "$root") 2>/dev/null || true)"
assert_eq "canonical slug with unresolvable plugin root (86)" "acme/app" "$CANON_OUT"
# 233 || true: approved version pinned but no registry entry -> nothing to
# compare against -> allowed; a stale registry entry blocks by exact text.
SILVER_BULLET_INSTALLED_PLUGINS_FILE="$TL_TMP/absent-registry.json" run_decision tag_push v0.1.0
assert_allow "absent plugin registry skips the installed check (233)"
stale_registry
run_decision tag_push v0.1.0
assert_deny "stale installed plugin (contrast for 233)" "the installed Silver Bullet plugin is v0.1.0, not the approved v0.54.0 for v0.1.0"
good_registry

# ── 5. missing plugin helpers ───────────────────────────────────────────────
mk_min_plugin() { # name: core-rules pair only; no integrity/ledger helpers
  local d="$TL_TMP/$1"
  mkdir -p "$d/hooks/lib" "$d/scripts"
  cp "$TL_REPO_ROOT/hooks/core-rules.md" "$TL_REPO_ROOT/hooks/core-rules.sha256" "$d/hooks/"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$d/scripts/validate-launch-review.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$d/scripts/validate-sentinel-skills-manifest.sh"
  chmod +x "$d/scripts/"*.sh
  MIN_LIB="$d/hooks/lib"
}
mk_min_plugin min-a
_lib_dir="$MIN_LIB"
run_decision tag_push v0.1.0
assert_deny "core-rules integrity helper missing (212-213)" "core-rules integrity cannot be checked (the plugin's integrity helper is missing"
_lib_dir="$PLUGIN/hooks/lib"
mv "$PLUGIN/hooks/lib/quality-gate-ledger.sh" "$TL_TMP/ledger-hidden.sh"
release_require_pre_release_quality_gate=true
run_decision tag_push v0.1.0
assert_eq "quality gate with the ledger helper missing: denied" "deny" "$RD_DECISION"
assert_contains "ledger helper missing (320-321)" "$RD_REASON" "the quality-gate ledger cannot be verified (hooks/lib/quality-gate-ledger.sh is missing from the plugin)"
mv "$TL_TMP/ledger-hidden.sh" "$PLUGIN/hooks/lib/quality-gate-ledger.sh"
assert_not_contains "real plugin root resolves validators (282 contrast)" "$RD_REASON" "validate-launch-review.sh is missing"
# 282 || true: with the plugin root unresolvable the validator check fails
# closed and names the (empty) plugin root. The integrity helper is
# preloaded so the gate reaches the quality stage.
_lib_dir="$TL_TMP/ghost/lib"
rm -f "$TL_TMP/ghost/deep/scripts/validate-launch-review.sh" "$TL_TMP/ghost/deep/scripts/validate-sentinel-skills-manifest.sh"
run_decision tag_push v0.1.0 RD_STUB_INTEGRITY_OK=1
assert_eq "quality gate with unresolvable plugin root: denied" "deny" "$RD_DECISION"
assert_contains "validator missing names the plugin root (282)" "$RD_REASON" "the plugin validator scripts/validate-launch-review.sh is missing or not executable"
release_require_pre_release_quality_gate=false
_lib_dir="$PLUGIN/hooks/lib"
release_require_pre_release_quality_gate=false
_lib_dir="$PLUGIN/hooks/lib"
# Green path through the same stage: markers + stub validators + a real
# seeded ledger for the tag commit allow the decision.
seed_ledger "$SHA"
release_require_pre_release_quality_gate=true
run_decision tag_push v0.1.0
assert_allow "quality gate satisfied through the real ledger (323-328)"
release_require_pre_release_quality_gate=false

# ── 6. CI stage fault paths ─────────────────────────────────────────────────
cp "$TL_TMP/runs-empty.json" "$RD_CI_RUNS"
run_decision tag_push v0.1.0
assert_deny "no CI runs for the commit" "No GitHub Actions runs were found for commit $SHA"
cp "$TL_TMP/runs-mixed.json" "$RD_CI_RUNS"
run_decision tag_push v0.1.0
assert_deny "mixed CI lists only the non-green workflow (386-387)" ".github/workflows/test.yml [push@main]: red -"
assert_not_contains "green workflow line is not listed" "$RD_REASON" "ci.yml [push@main]: green"
# 362: a blank diagnostic line inside a missing verdict is skipped, and the
# verdict stays missing.
cat >"$TL_TMP/decide-missing-blank.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=missing\n\n(-): missing - no runs for %s (run -, attempt -)\n' "$2"; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-missing-blank.sh"
run_decision tag_push v0.1.0
assert_deny "blank line in missing diagnostics (362)" "No GitHub Actions runs were found for commit $SHA"
# 384: a blank diagnostic line inside a red verdict is skipped.
cat >"$TL_TMP/decide-red-blank.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=red\n\n%s [push@main]: green - CI conclusion=success (run 1, attempt 1)\n%s [push@main]: red - CI conclusion=failure (run 2, attempt 1)\n' ".github/workflows/ci.yml" ".github/workflows/test.yml"; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-red-blank.sh"
run_decision tag_push v0.1.0
assert_deny "blank line in red diagnostics (384)" ".github/workflows/test.yml [push@main]: red -"
assert_not_contains "green line filtered from block (386)" "$RD_REASON" "ci.yml [push@main]: green"
# 350 || true + 391: the decider fails and prints no diagnostic line.
cat >"$TL_TMP/decide-bare-red.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=red\n'; return 1; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-bare-red.sh"
run_decision tag_push v0.1.0
assert_deny "no diagnostic line (391)" "(no diagnostic line)"
unset RD_CI_DECIDE_STUB
# 354-355: a failed fetch classifies the decision from the error file.
export RD_CI_FETCH_FAIL="$TL_TMP/fetch-fail"
printf 'denied' >"$RD_CI_FETCH_FAIL"
run_decision tag_push v0.1.0
assert_deny "fetch error denied (354-355)" "Unable to verify GitHub Actions status for commit $SHA (tag v0.1.0) (denied)"
printf 'bogus-class' >"$RD_CI_FETCH_FAIL"
run_decision tag_push v0.1.0
assert_deny "unknown fetch error class becomes transient (354-355)" "(transient)"
# 354 || echo: a failed fetch that leaves no error file at all still
# classifies as transient (the cat fails, the echo arm supplies the class).
cat >"$TL_TMP/fetch-nofile.sh" <<'STUB'
sb_ci_fetch_runs() { rm -f "$4"; return 1; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/fetch-nofile.sh"
rm -f "$RD_CI_FETCH_FAIL"
run_decision tag_push v0.1.0
assert_deny "missing fetch error file becomes transient (354)" "(transient)"
unset RD_CI_DECIDE_STUB
rm -f "$RD_CI_FETCH_FAIL"; unset RD_CI_FETCH_FAIL
# 344 || true: mktemp failing leaves no scratch dir, so CI cannot be verified.
FB_MKTEMP="$TL_TMP/fb-mktemp"; mkdir -p "$FB_MKTEMP"
printf '#!/usr/bin/env bash\nexit 1\n' >"$FB_MKTEMP/mktemp"; chmod +x "$FB_MKTEMP/mktemp"
cp "$TL_TMP/runs-green.json" "$RD_CI_RUNS"
run_decision tag_push v0.1.0 PATH="$FB_MKTEMP:$PATH"
assert_deny "mktemp failure blocks as transient (344)" "Unable to verify GitHub Actions status for commit $SHA (tag v0.1.0) (transient)"

# ── 7. marketplace publication stage ────────────────────────────────────────
new_proj mkt
run_decision marketplace_publish v0.1.0
assert_allow "baseline marketplace publish"
# 399-400: no gh on PATH (symlink farm without it; the git stub is copied in
# so ls-remote still reads the bare remote).
NOGH="$(tl_path_without gh)"
ln -sf "$TL_BIN/git" "$NOGH/git" 2>/dev/null || true
run_decision marketplace_publish v0.1.0 PATH="$NOGH"
assert_deny "gh missing blocks publication (399-400)" "gh is required to confirm the published GitHub Release for v0.1.0 (gh api repos/acme/app/releases/tags/v0.1.0)"
# 403-404: gh answers with failure -> no public Release.
run_decision marketplace_publish v0.1.0 RD_GH_MODE=fail
assert_deny "no GitHub Release (403-404)" "no public GitHub Release exists for v0.1.0 in acme/app"
FB_JQ2="$TL_TMP/fb-jq2"; install_jq_fault "$FB_JQ2"
# git fault stub: fails rev-parse peel attempts (lines 139/151/159 class) so
# the caller-supplied sha governs; config reads are untouched.
FB_GIT_PEEL="$TL_TMP/fb-git-peel"; mkdir -p "$FB_GIT_PEEL"
{
  printf '#!/usr/bin/env bash\n'
  printf 'if [[ "$*" == *"rev-parse"* && "$*" == *"{commit}"* ]]; then exit 1; fi\n'
  printf 'exec %s "$@"\n' "$TL_BIN/git"
} >"$FB_GIT_PEEL/git"
chmod +x "$FB_GIT_PEEL/git"
printf '.draft // false\n' >"$TL_TMP/jq-needles"
run_decision marketplace_publish v0.1.0 PATH="$FB_JQ2:$PATH"
assert_allow "unreadable draft flag treated as not-a-draft (406)"
printf '.prerelease // false\n' >"$TL_TMP/jq-needles"
jq -cn --arg sha "$SHA" '{tag_name:"v0.1.0",target_commitish:$sha,draft:false,prerelease:true}' >"$TL_TMP/gh-release.json"
run_decision marketplace_publish v0.1.0 PATH="$FB_JQ2:$PATH"
assert_allow "unreadable prerelease flag treated as not-a-prerelease (407)"
: >"$TL_TMP/jq-needles"
jq -cn --arg sha "$SHA" '{tag_name:"v0.1.0",target_commitish:$sha,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"
printf 'target_commitish // ""\n' >"$TL_TMP/jq-needles"
run_decision marketplace_publish v0.1.0 PATH="$FB_JQ2:$PATH"
assert_deny "unreadable target blocks as empty (408)" "has target_commitish <empty>, expected the release commit $SHA"
: >"$TL_TMP/jq-needles"
jq -cn --arg sha "$SHA" '{tag_name:"v0.1.0",target_commitish:$sha,draft:false,prerelease:true}' >"$TL_TMP/gh-release.json"
run_decision marketplace_publish v0.1.0
assert_deny "prerelease Release (414-415)" "the GitHub Release for v0.1.0 in acme/app is a prerelease; set SB_ALLOW_PRERELEASE_RELEASE=1"
run_decision marketplace_publish v0.1.0 SB_ALLOW_PRERELEASE_RELEASE=1
assert_allow "prerelease allowed with the explicit opt-in (414 contrast)"
jq -cn --arg sha "$SHA" --arg other "$SHA2" '{tag_name:"v0.1.0",target_commitish:$other,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"
run_decision marketplace_publish v0.1.0
assert_deny "Release target differs from release commit (418-419)" "has target_commitish ${OTHER_SHA:-x}, expected the release commit $SHA"
jq -cn --arg sha "$SHA" '{tag_name:"v0.1.0",target_commitish:$sha,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"

# Remote peeled-tag stage (197-201): no local tag, release sha supplied.
# Lightweight remote tag at another commit: no peeled line exists, so the
# gate falls back to the ref itself (for a lightweight tag the ref IS the commit).
git -C "$PROJ" tag -d v0.1.0 >/dev/null
git -C "$PROJ" push -q "$BARE" "$SHA2:refs/heads/topic"
git -C "$BARE" update-ref refs/tags/v0.1.0 "$SHA2"
CA_RELEASE_COMMIT_SHA="$SHA"
run_decision marketplace_publish v0.1.0
assert_deny "remote lightweight tag peels to nothing (197-201)" "the remote tag v0.1.0 on origin does not point at the release commit $SHA"
assert_contains "peeled sha named for a lightweight tag" "$RD_REASON" "(it points at $SHA2)"
# Lightweight remote tag at the release commit, no local tag: the gate
# falls back to the ref itself (P13c _rd_peeled), which IS the commit.
git -C "$BARE" update-ref refs/tags/v0.1.0 "$SHA"
run_decision marketplace_publish v0.1.0
assert_allow "lightweight remote tag at the release commit, no local tag (197-201 pass)"
git -C "$BARE" update-ref refs/tags/v0.1.0 "$SHA2"
# Annotated remote tag at another commit: the peeled sha is named.
git -C "$PROJ" push -q -f "$BARE" "vother:refs/tags/v0.1.0"
run_decision marketplace_publish v0.1.0
assert_deny "remote annotated tag peels elsewhere (197-201)" "does not point at the release commit $SHA (it points at $SHA2)"
# Annotated remote tag at the release commit: the stage passes.
git -C "$PROJ" tag -a v0.1.0 -m "release v0.1.0" "$SHA"
git -C "$PROJ" push -q -f "$BARE" "v0.1.0:refs/tags/v0.1.0"
git -C "$PROJ" tag -d v0.1.0 >/dev/null
git -C "$PROJ" tag -a v0.1.0 -m "release v0.1.0" "$SHA"
git -C "$PROJ" push -q -f "$BARE" "v0.1.0:refs/tags/v0.1.0"
git -C "$PROJ" tag -d v0.1.0 >/dev/null
run_decision marketplace_publish v0.1.0
assert_allow "remote annotated tag peels to the release commit (197-201 pass)"
CA_RELEASE_COMMIT_SHA=""

# ── 8. remaining arms: quality-gate internals, CI invalid/odd-missing ───────
new_proj qg2
release_require_pre_release_quality_gate=true
quality_gate_state_file="$TL_TMP/no-markers-here"
run_decision tag_push v0.1.0
assert_deny "quality markers file absent (285-286)" "no markers file at "
printf 'adversarial-review-clean\n' >"$quality_gate_state_file"
run_decision tag_push v0.1.0
assert_deny "quality markers incomplete (291,295-296)" "missing marker(s): sentinel-skills-clean"
printf '%s\n' adversarial-review-clean sentinel-skills-clean quality-gate-stage-3 full-test-suite-rerun >"$quality_gate_state_file"
printf '#!/usr/bin/env bash\nexit 1\n' >"$PLUGIN/scripts/validate-launch-review.sh"; chmod +x "$PLUGIN/scripts/validate-launch-review.sh"
run_decision tag_push v0.1.0
assert_deny "launch validator fails (305-306)" "LAUNCH-REVIEW.md does not satisfy adversarial exit criteria"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PLUGIN/scripts/validate-launch-review.sh"; chmod +x "$PLUGIN/scripts/validate-launch-review.sh"
rm -f "$PLUGIN/scripts/validate-sentinel-skills-manifest.sh"
run_decision tag_push v0.1.0
assert_deny "sentinel validator missing (308-309)" "validate-sentinel-skills-manifest.sh is missing or not executable"
printf '#!/usr/bin/env bash\nexit 1\n' >"$PLUGIN/scripts/validate-sentinel-skills-manifest.sh"; chmod +x "$PLUGIN/scripts/validate-sentinel-skills-manifest.sh"
run_decision tag_push v0.1.0
assert_deny "sentinel validator fails (311-312)" "SENTINEL per-skill manifest is incomplete"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PLUGIN/scripts/validate-sentinel-skills-manifest.sh"; chmod +x "$PLUGIN/scripts/validate-sentinel-skills-manifest.sh"
release_require_pre_release_quality_gate=false
printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.1.0"}]}}\n' >"$TL_TMP/registry-stale.json"
run_decision tag_push v0.1.0 SILVER_BULLET_INSTALLED_PLUGINS_FILE="$TL_TMP/registry-stale.json"
assert_deny "installed version readback (233 contrast)" "not the approved v0.54.0 for v0.1.0"
cat >"$TL_TMP/decide-invalid.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=invalid\n%s [decision]: invalid - runs payload is missing or unparsable (run -, attempt -)\n' "/x/runs.json"; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-invalid.sh"
run_decision tag_push v0.1.0
assert_deny "CI decider invalid (375-376)" "is invalid; wait for CI to finish and retry"
unset RD_CI_DECIDE_STUB
cat >"$TL_TMP/decide-missing-odd.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=missing\nsomething else entirely (run -, attempt -)\n'; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-missing-odd.sh"
run_decision tag_push v0.1.0
assert_deny "CI missing with odd line becomes unrecognised (365)" "still running or not green yet"
unset RD_CI_DECIDE_STUB
cp "$TL_TMP/runs-green.json" "$RD_CI_RUNS"

# 168 fallback: git config reading origin_url fails -> empty origin in the reason.
FB_GIT="$TL_TMP/fb-git"; mkdir -p "$FB_GIT"
printf '#!/usr/bin/env bash\nif [[ "$*" == *"config --get remote.origin.url"* ]]; then exit 1; fi\nexec %s "$@"\n' "$REAL_GIT" >"$FB_GIT/git"; chmod +x "$FB_GIT/git"
export RD_IV_FILE="$TL_TMP/cfg-pin.json"
run_decision tag_push v0.1.0 PATH="$FB_GIT:$PATH"
assert_deny "origin_url read failure (168 fallback)" "is not the project's canonical repository (acme/app)"
export RD_IV_FILE="$PROJ/.silver-bullet.json"

# ── 9. git fault fallbacks, CI transient arm, installed-version arm ─────────
# 139/151 || true: rev-parse of the local tag peel fails; with no caller sha
# the decision cannot determine the commit.
run_decision tag_push v0.1.0 PATH="$FB_GIT_PEEL:$PATH"
assert_deny "tag peel failure without a caller sha (139,151)" "tag v0.1.0 does not point at a commit in this checkout"
# 159 || true (contrast): rev-parse of the peel fails but the caller sha
# carries the decision through.
CA_RELEASE_COMMIT_SHA="$SHA" run_decision tag_push v0.1.0 PATH="$FB_GIT_PEEL:$PATH"
assert_allow "tag peel failure with a caller sha (159)"
CA_RELEASE_COMMIT_SHA=""
# 51-52/168 || true via the direct slug call: no origin configured at all.
git -C "$PROJ" config --unset remote.origin.url 2>/dev/null || true
SLUG_RC=0; SLUG_OUT="$(ca_release_slug "$PROJ" 2>/dev/null)" || SLUG_RC=$?
assert_eq "slug with no origin configured (51-52)" 1 "$SLUG_RC"
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"
# 378/379 transient arm: the decider reports a transient verdict.
cat >"$TL_TMP/decide-transient.sh" <<'STUB'
sb_ci_decide() { printf 'DECISION=transient\n'; }
STUB
export RD_CI_DECIDE_STUB="$TL_TMP/decide-transient.sh"
run_decision tag_push v0.1.0
assert_deny "CI decider transient (378-379)" "Unable to verify GitHub Actions status for commit $SHA (tag v0.1.0) (transient)"
unset RD_CI_DECIDE_STUB
# 233: the installed-version resolver succeeds but prints nothing readable
# (empty registry value) -> the mismatch arm is skipped, decision allows.
printf '{"plugins":{"silver-bullet@alo-labs":[{"version":""}]}}\n' >"$TL_TMP/registry-empty.json"
run_decision tag_push v0.1.0 SILVER_BULLET_INSTALLED_PLUGINS_FILE="$TL_TMP/registry-empty.json"
assert_allow "empty installed version skips the mismatch arm (233)"

tl_results
