#!/usr/bin/env bash
# hooks/lib/completion-audit/classify.sh: the last uncovered lines, covered retrospectively.
# This is retrospective coverage of existing behaviour, not TDD: it pins the helper-unavailable
# regex fallback (the false arm of line 176 and its closing fi at 250, reached when no
# shell-analysis helper can run and the command is neither plainly read-only nor a lazy
# load) and the ok=false arm at line 195 (release delivery whose tag/version cannot be
# read with certainty). Mutating either line must turn the matching case below red.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

CA="$TL_REPO_ROOT/hooks/lib/completion-audit"
DRIVER='source "$1"; ca_classify_command "$2"; rc=$?; printf "rc=%s tier=%s status=%s inter=%s comp=%s rel_ok=%s rel_kind=%s\n" "$rc" "$ca_tier" "$ca_analysis_status" "$is_intermediate" "$is_completion" "${ca_release_ok:-unset}" "${ca_release_kind:-unset}"'

# show <cmd>: classify with the real shell-analysis helper available.
show() { tl_run bash -c "$DRIVER" _ "$CA/classify.sh" "$1"; }
# show_nopy <cmd>: classify with python3 hidden from PATH, so the helper cannot run.
show_nopy() { tl_run env PATH="$NOPY" bash -c "$DRIVER" _ "$CA/classify.sh" "$1"; }

# ── helper unavailable: the regex fallback decides the tier ───────────────────
NOPY="$(tl_path_without python3)"
show_nopy 'gh pr create --fill'
assert_contains "no python3: gh pr create is completion via the regex fallback" "$TL_OUT" \
  "rc=0 tier=completion status=helper_unavailable inter=false comp=true"
show_nopy 'git push origin main'
assert_contains "no python3: git push is intermediate via the regex fallback" "$TL_OUT" \
  "rc=0 tier=intermediate status=helper_unavailable inter=true comp=false"
show_nopy 'git status'
assert_contains "no python3: git status is not gated" "$TL_OUT" \
  "rc=1 tier=none status=helper_unavailable inter=false comp=false"

# ── unreadable release delivery: ok=false at completion tier ──────────────────
show 'git push --tags origin'
assert_contains "many-tags push: ok=false tag_push at completion" "$TL_OUT" \
  "rc=0 tier=completion status=ok inter=false comp=true rel_ok=false rel_kind=tag_push"
show 'git push origin "$TAG"'
assert_contains "computed tag push: ok=false tag_push at completion" "$TL_OUT" \
  "rc=0 tier=completion status=ok inter=false comp=true rel_ok=false rel_kind=tag_push"
show 'bash scripts/sync-marketplace-version.sh --publish abc'
assert_contains "unreadable marketplace publish: ok=false at completion" "$TL_OUT" \
  "rc=0 tier=completion status=ok inter=false comp=true rel_ok=false rel_kind=marketplace_publish"

tl_results
