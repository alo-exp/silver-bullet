#!/usr/bin/env bash
# shellcheck shell=bash
# Silver Bullet — one shared CI decision for every consumer.
#
# Four places used to decide "is CI green for this commit?" and each did it differently:
# the ci-status-check hook, the completion-audit release gate, and the two release
# scripts. This library is the single evaluator they all use now:
#
#   sb_ci_fetch_runs  REPO SHA OUTFILE ERRFILE [TIMEOUT]   paged gh api, classified errors
#   sb_ci_fetch_jobs  REPO RUN_ID OUTFILE ERRFILE [TIMEOUT] paged gh api, classified errors
#   sb_ci_decide      MODE SHA REPO BRANCH_FILTER RUNS_JSON [REQ_TSV|JOBFILES] [JOBFILES]
#   sb_ci_sb_release_requirements BRANCH                   the SB release requirement set
#
# Sourcing has no side effects and never exits; every function is safe under set -u.
#
# Matching is by workflow PATH, event and branch — never by display name (a same-name
# unrelated workflow must not satisfy a requirement). Per requirement the newest
# candidate wins (max created_at, ties by id): an older success never outranks a newer
# run, pending or failed. A "required" run must conclude success and every required job
# must have succeeded in its latest attempt. "Generic" mode derives its groups from the
# data and preserves the downstream acceptance (success/skipped/neutral) exactly.
#
# Fetch failures are classified, never collapsed: transient (timeout, HTTP 5xx,
# connection text), denied (HTTP 401/403/404, "Resource not accessible"), invalid
# (unparsable JSON). The exit status of a fetch is the bounded runner's own; the class is
# written to ERRFILE.

_sb_ci_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -f sb_run_hooked_command >/dev/null 2>&1 && [[ -f "$_sb_ci_lib_dir/hook-subproc-timeout.sh" ]]; then
  # shellcheck source=hook-subproc-timeout.sh
  source "$_sb_ci_lib_dir/hook-subproc-timeout.sh"
fi
if ! declare -f sb_runtime_in_test_sandbox >/dev/null 2>&1 && [[ -f "$_sb_ci_lib_dir/cert-bypass.sh" ]]; then
  # shellcheck source=cert-bypass.sh
  source "$_sb_ci_lib_dir/cert-bypass.sh"
fi

# sb_github_overrides_allowed (also defined by github-run-list.sh, kept identical):
# GH_*_OVERRIDE switches replace fetched CI data for the test suites, honoured only in a
# throw-away sandbox (R1-36).
if ! declare -f sb_github_overrides_allowed >/dev/null 2>&1; then
  sb_github_overrides_allowed() {
    declare -f sb_runtime_in_test_sandbox >/dev/null 2>&1 && sb_runtime_in_test_sandbox
  }
fi

# SB's own release requirement set, in one place: path, event, branch, required jobs.
sb_ci_sb_release_requirements() {
  local branch="${1:-main}"
  printf '.github/workflows/ci.yml\tpush\t%s\tvalidate,test (claude),test (codex),test-macos,coverage\n' "$branch"
  printf '.github/workflows/secret-scan.yml\tpush\t%s\tgitleaks\n' "$branch"
}

# The bounded-runner timeout for one gh call.
_sb_ci_timeout() {
  local t="${1:-${SB_GH_TIMEOUT_SECONDS:-8}}"
  [[ "$t" =~ ^[0-9]+$ ]] || t=8
  printf '%s' "$t"
}

# Classify a failed fetch from the runner status and the stderr text it left.
# Prints transient|denied|invalid. 124 (the runner timeout) and 5xx/connection text are
# transient; 401/403/404 and "Resource not accessible" are denied; anything else that is
# not recognisably either is transient (a retry may succeed), never silently green.
_sb_ci_classify() {
  local rc="$1" err_file="${2:-}"
  local text=""
  [[ -n "$err_file" && -f "$err_file" ]] && text="$(cat "$err_file" 2>/dev/null || true)"
  if [[ "$rc" -eq 124 ]] \
     || [[ "$text" == *"HTTP 5"* || "$text" == *"HTTP 502"* || "$text" == *"HTTP 503"* || "$text" == *"HTTP 504"* || "$text" == *"HTTP 500"* ]] \
     || [[ "$text" == *"timed out"* || "$text" == *"timeout"* || "$text" == *"connection refused"* || "$text" == *"dial tcp"* || "$text" == *"TLS handshake"* || "$text" == *"no such host"* || "$text" == *"Temporary failure"* || "$text" == *"i/o timeout"* ]]; then
    printf 'transient'
    return 0
  fi
  if [[ "$text" == *"HTTP 401"* || "$text" == *"HTTP 403"* || "$text" == *"HTTP 404"* || "$text" == *"Resource not accessible"* || "$text" == *"Bad credentials"* || "$text" == *"Requires authentication"* ]]; then
    printf 'denied'
    return 0
  fi
  printf 'transient'
}

# Paged fetch core: fetch_pages ENDPOINT OUT ERR [TIMEOUT] LABEL
# ENDPOINT must already contain "per_page=PAGENUM/" — no: callers pass the base URL with a
# PAGE placeholder "?page=1" style is built here: BASE ends at the query string without page.
# Actually: callers pass BASE (with ?params) and this appends &page=N (or ?page=N).
# Writes ONE JSON array of the collected items to OUT. On failure writes the class to ERR
# and returns the runner status (or the class-specific synthetic status below).
#   runner status as-is when gh itself failed; 22 when the payload was unparsable.
_sb_ci_fetch_pages() {
  local base="$1" out_file="$2" err_file="$3" timeout_s="${4:-8}" label="${5:-items}"
  local page=1 total="" count=0 rc=0
  local scratch cat_file body_file err_raw
  # Page scratch files live in a private directory under TMPDIR, as the old run-list
  # helper's did; no usable TMPDIR means no fetch (status 1, class transient).
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/sb-gh-runs.XXXXXX" 2>/dev/null)" || { printf 'transient' >"$err_file"; return 1; }
  cat_file="$scratch/collected"
  body_file="$scratch/page"
  err_raw="$scratch/pageerr"
  : >"$cat_file" 2>/dev/null || { printf 'transient' >"$err_file"; rm -rf -- "$scratch"; return 1; }
  local sep='&'
  [[ "$base" != *"?"* ]] && sep='?'
  # The per_page hint (100 in practice) lets the walk stop without waiting for total_count.
  local per_page=100
  case "$base" in *per_page=*) local pp="${base##*per_page=}"; pp="${pp%%[^0-9]*}"; [[ "$pp" =~ ^[0-9]+$ ]] && per_page="$pp" ;; esac
  while (( page <= 10 )); do
    rc=0
    sb_run_hooked_command "$timeout_s" /dev/null "$body_file" "$err_raw" gh api "${base}${sep}page=${page}" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      _sb_ci_classify "$rc" "$err_raw" >"$err_file"
      rm -rf -- "$scratch"
      return "$rc"
    fi
    if ! jq -e --arg l "$label" 'type == "object" and (.total_count | type == "number") and (.[$l] | type == "array")'          "$body_file" >/dev/null 2>&1; then
      printf 'invalid' >"$err_file"
      rm -rf -- "$scratch"
      return 22
    fi
    total="$(jq -r '.total_count' "$body_file" 2>/dev/null || echo 0)"
    local page_len
    page_len="$(jq -r --arg l "$label" '.[$l] | length' "$body_file" 2>/dev/null || echo 0)"
    if [[ "$page_len" != 0 ]]; then
      jq -c --arg l "$label" '.[$l][]' "$body_file" >>"$cat_file" 2>/dev/null || true
    fi
    count="$(wc -l <"$cat_file" 2>/dev/null | tr -d ' ')"
    [[ -n "$count" ]] || count=0
    [[ "$page_len" == 0 ]] && break
    if (( total > 0 )); then
      (( count >= total )) && break
    else
      (( page_len < per_page )) && break
    fi
    page=$((page + 1))
  done
  jq -cs '.' "$cat_file" >"$out_file" 2>/dev/null || { printf 'invalid' >"$err_file"; rm -rf -- "$scratch"; return 22; }
  rm -rf -- "$scratch"
  return 0
}

# sb_ci_fetch_runs REPO SHA OUTFILE ERRFILE [TIMEOUT]
# Pages actions/runs?head_sha=SHA (per_page=100, up to 10 pages) until total_count is
# collected or a page is empty. Writes ONE JSON array of run objects. REPO may be the
# literal {owner}/{repo} (gh fills it in from the git remote, for the hook). In the test
# sandbox, GH_RUN_LIST_OVERRIDE / GH_RUN_LIST_OVERRIDE_CMD replace the fetched JSON (never
# the decision); the command form is how sequence fixtures change answers between polls.
sb_ci_fetch_runs() {
  local repo="${1:-}" sha="${2:-}" out_file="${3:-}" err_file="${4:-}" timeout_s
  timeout_s="$(_sb_ci_timeout "${5:-}")"
  : "${out_file:?}" "${err_file:?}"
  if sb_github_overrides_allowed && declare -f sb_runtime_in_test_sandbox >/dev/null 2>&1; then
    if [[ -n "${GH_RUN_LIST_OVERRIDE_CMD:-}" ]]; then
      local orc=0
      bash -lc "$GH_RUN_LIST_OVERRIDE_CMD" >"$out_file" 2>"$err_file" || orc=$?
      if [[ "$orc" -eq 0 ]]; then
        return 0
      fi
      _sb_ci_classify "$orc" "$err_file" >"$err_file.cls" && mv -f "$err_file.cls" "$err_file"
      return "$orc"
    fi
    if [[ -n "${GH_RUN_LIST_OVERRIDE:-}" ]]; then
      printf '%s' "$GH_RUN_LIST_OVERRIDE" >"$out_file"
      return 0
    fi
  fi
  if ! command -v gh >/dev/null 2>&1; then
    printf 'transient' >"$err_file"
    return 1
  fi
  local base="repos/${repo}/actions/runs?head_sha=${sha}&per_page=100"
  _sb_ci_fetch_pages "$base" "$out_file" "$err_file" "$timeout_s" workflow_runs
}

# sb_ci_fetch_jobs REPO RUN_ID OUTFILE ERRFILE [TIMEOUT]
# Pages runs/<id>/jobs?filter=latest the same way. Only called in required mode for runs
# that completed with success.
sb_ci_fetch_jobs() {
  local repo="${1:-}" run_id="${2:-}" out_file="${3:-}" err_file="${4:-}" timeout_s
  timeout_s="$(_sb_ci_timeout "${5:-}")"
  : "${out_file:?}" "${err_file:?}"
  if ! command -v gh >/dev/null 2>&1; then
    printf 'transient' >"$err_file"
    return 1
  fi
  local base="repos/${repo}/actions/runs/${run_id}/jobs?filter=latest&per_page=100"
  _sb_ci_fetch_pages "$base" "$out_file" "$err_file" "$timeout_s" jobs
}

# sb_ci_decide MODE SHA REPO BRANCH_FILTER RUNS_FILE REQ_OR_JOBS [JOBFILES]
# MODE is required|generic. REPO is owner/repo or the literal {owner}/{repo} (fork filter
# off). BRANCH_FILTER is "" (no filter) or a branch every group must head.
# Required mode: REQ_OR_JOBS is a requirements TSV, JOBFILES a file listing one jobs JSON
# per line ("<run-id><TAB><jobs-file>" or a bare jobs file, matched by containing run id).
# Generic mode: JOBFILES unused.
# Prints "DECISION=<...>" then one diagnostic line per requirement. Always exits 0 when a
# decision was reached; the caller reads the DECISION line.
sb_ci_decide() {
  local mode="${1:-generic}" sha="${2:-}" repo="${3:-}" branch_filter="${4:-}" runs_file="${5:-}"
  local reqs_file="${6:-}" jobfiles_file="${7:-}"
  if [[ -z "$runs_file" || ! -f "$runs_file" ]] || ! jq -e 'type == "array"' "$runs_file" >/dev/null 2>&1; then
    printf 'DECISION=invalid\n'
    printf '%s [decision]: invalid - runs payload is missing or unparsable (run -, attempt -)\n' "$runs_file"
    return 0
  fi
  if [[ "$mode" == "required" ]]; then
    _sb_ci_decide_required "$sha" "$repo" "$runs_file" "$reqs_file" "$jobfiles_file"
  else
    _sb_ci_decide_generic "$sha" "$repo" "$branch_filter" "$runs_file"
  fi
}

# Clean a repository-data string for a diagnostic line: strip control characters, cap 80.
_sb_ci_clean() {
  local s="${1:-}"
  # strip control characters (including tab/newline and DEL) via tr through a pipe
  s="$(printf '%s' "$s" | tr -d '\000-\037\177')"
  if (( ${#s} > 80 )); then s="${s:0:80}"; fi
  [[ -n "$s" ]] || s="-"
  printf '%s' "$s"
}

# Overall precedence: red > denied > invalid > transient > pending > missing > green.
_sb_ci_overall() {
  local states="$1"
  local present=" $states "
  if [[ "$present" == *" red "* ]]; then printf 'red'; return; fi
  if [[ "$present" == *" denied "* ]]; then printf 'denied'; return; fi
  if [[ "$present" == *" invalid "* ]]; then printf 'invalid'; return; fi
  if [[ "$present" == *" transient "* ]]; then printf 'transient'; return; fi
  if [[ "$present" == *" pending "* ]]; then printf 'pending'; return; fi
  if [[ "$present" == *" missing "* ]]; then printf 'missing'; return; fi
  printf 'green'
}

# The winning (newest) candidate row for a filtered runs JSON (already filtered by caller).
# Status and conclusion are read by separate jq calls: when one cannot be read it becomes
# the _SB_CI_UNREADABLE marker instead of taking the whole row (and a red conclusion) with it.
_SB_CI_UNREADABLE='<unreadable>'
_SB_CI_CLEAN_DEF='def clean: tostring | gsub("[[:cntrl:]]"; "") | .[0:80] | if . == "" then "-" else . end;'
_sb_ci_winner() {
  local newest base row_status row_conclusion w_id w_attempt w_created w_name
  newest="$(jq -c 'if length == 0 then empty else (sort_by([.created_at // "", .id // 0]) | last) end' <<<"$1")" || return 0
  [[ -n "$newest" ]] || return 0
  base="$(jq -r "$_SB_CI_CLEAN_DEF"' [(.id // 0), (.run_attempt // 1), (.created_at // "" | clean), ((.name // "") | clean)] | @tsv' <<<"$newest")" || return 0
  row_status="$(jq -r "$_SB_CI_CLEAN_DEF"' (.status // "") | clean' <<<"$newest")" || row_status="$_SB_CI_UNREADABLE"
  row_conclusion="$(jq -r "$_SB_CI_CLEAN_DEF"' (.conclusion // "") | clean' <<<"$newest")" || row_conclusion="$_SB_CI_UNREADABLE"
  IFS=$'\t' read -r w_id w_attempt w_created w_name <<<"$base"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$w_id" "$w_attempt" "$w_created" "${row_status:-$_SB_CI_UNREADABLE}" "${row_conclusion:-$_SB_CI_UNREADABLE}" "$w_name"
}

# Is CONCLUSION one of the red set?
_sb_ci_is_red_conclusion() {
  case "${1:-}" in failure|cancelled|timed_out|action_required|startup_failure|stale) return 0 ;; esac
  return 1
}

# Is WORKFLOW_PATH (possibly carrying an @ref suffix) the requirement's path?
_sb_ci_path_matches() {
  local actual="${1%%@*}" wanted="${2:-}"
  [[ -n "$wanted" && "$actual" == "$wanted" ]]
}

_sb_ci_decide_required() {
  local sha="$1" repo="$2" runs_file="$3" reqs_file="$4" jobfiles_file="${5:-}"
  local all_runs diagnostics="" states=""
  all_runs="$(cat "$runs_file")"
  if [[ -z "$reqs_file" || ! -f "$reqs_file" ]]; then
    printf 'DECISION=invalid\n:- [-]: invalid - requirements file is missing (run -, attempt -)\n'
    return 0
  fi
  local req_index=0
  while IFS=$'\t' read -r req_path req_event req_branch req_jobs; do
    req_index=$((req_index + 1))
    [[ -n "$req_path" ]] || continue
    local cands
    if [[ "$repo" == "{owner}/{repo}" || -z "$repo" ]]; then
      cands="$(printf '%s' "$all_runs" | jq -c --arg sha "$sha" --arg path "$req_path" --arg ev "$req_event" --arg br "$req_branch" '
        [ .[] | select((.head_sha // "") == $sha and (.event // "") == $ev and (.head_branch // "") == $br
                       and ((.path // "") | split("@")[0]) == $path) ]')"
    else
      cands="$(printf '%s' "$all_runs" | jq -c --arg sha "$sha" --arg repo "$repo" --arg path "$req_path" --arg ev "$req_event" --arg br "$req_branch" '
        [ .[] | select((.head_sha // "") == $sha and (.event // "") == $ev and (.head_branch // "") == $br
                       and ((.path // "") | split("@")[0]) == $path
                       and ((.repository.full_name // "") == $repo)) ]')"
    fi
    local count
    count="$(printf '%s' "$cands" | jq 'length' 2>/dev/null || echo 0)"
    local label="${req_path} [${req_event}@${req_branch}]"
    if [[ "$count" == 0 ]]; then
      diagnostics+="${diagnostics:+$'\n'}${label}: missing - no ${req_event} run of ${req_path} on ${req_branch} for ${sha} (run -, attempt -)"
      states+=" missing"
      continue
    fi
    local win row_wf_id row_attempt row_status row_conclusion row_name
    win="$(_sb_ci_winner "$cands")"
    IFS=$'\t' read -r row_wf_id row_attempt _ row_status row_conclusion row_name <<<"$win"
    local clean_name
    clean_name="$(_sb_ci_clean "$row_name")"
    if [[ "$row_status" == "$_SB_CI_UNREADABLE" || "$row_conclusion" == "$_SB_CI_UNREADABLE" ]]; then
      if _sb_ci_is_red_conclusion "$row_conclusion"; then
        diagnostics+="${diagnostics:+$'\n'}${label}: red - ${clean_name} conclusion=${row_conclusion} (run ${row_wf_id}, attempt ${row_attempt})"
        states+=" red"
      else
        diagnostics+="${diagnostics:+$'\n'}${label}: missing - ${clean_name} status or conclusion unreadable (run ${row_wf_id}, attempt ${row_attempt})"
        states+=" missing"
      fi
      continue
    fi
    if [[ "$row_status" != "completed" ]]; then
      diagnostics+="${diagnostics:+$'\n'}${label}: pending - ${clean_name} status=${row_status} (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" pending"
      continue
    fi
    if [[ "$row_conclusion" != "success" ]]; then
      diagnostics+="${diagnostics:+$'\n'}${label}: red - ${clean_name} conclusion=${row_conclusion} (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" red"
      continue
    fi
    # conclusion success: every required job must appear with conclusion success.
    if [[ -z "$jobfiles_file" || ! -f "$jobfiles_file" ]]; then
      diagnostics+="${diagnostics:+$'\n'}${label}: invalid - no jobs file for run ${row_wf_id} (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" invalid"
      continue
    fi
    local jobs_file=""
    jobs_file="$(awk -F'\t' -v id="$row_wf_id" '$1 == id {print $2; found=1; exit} END{if (!found) exit 1}' "$jobfiles_file" 2>/dev/null || true)"
    if [[ -z "$jobs_file" ]]; then
      # Bare file list (one jobs file per line, in run-creation order): pick the file whose
      # jobs carry this run's id, else the file listed at this requirement's position.
      local pos=0 cand jf_by_run=""
      while IFS= read -r cand; do
        [[ -n "$cand" ]] || continue
        pos=$((pos + 1))
        case "$cand" in
          *$'\t'*) cand="${cand#*$'\t'}" ;;
        esac
        if [[ -f "$cand" ]] && jq -e --argjson rid "$row_wf_id" '((if type == "array" then . else (.jobs // []) end) | [.[] | select(.run_id == $rid)] | length > 0)' "$cand" >/dev/null 2>&1; then
          jf_by_run="$cand"
          break
        fi
      done <"$jobfiles_file"
      jobs_file="$jf_by_run"
      if [[ -z "$jobs_file" ]]; then
        jobs_file="$(awk -v n="$req_index" 'NR == n' "$jobfiles_file" 2>/dev/null || true)"
        case "$jobs_file" in *$'\t'*) jobs_file="${jobs_file#*$'\t'}" ;; esac
      fi
    fi
    if [[ -z "$jobs_file" || ! -f "$jobs_file" ]] || ! jq -e 'type == "array" or type == "object"' "$jobs_file" >/dev/null 2>&1; then
      diagnostics+="${diagnostics:+$'\n'}${label}: invalid - jobs payload for run ${row_wf_id} is missing or unparsable (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" invalid"
      continue
    fi
    local job_state="green" job_detail=""
    if [[ -n "$req_jobs" ]]; then
      local jname rest="$req_jobs"
      while [[ -n "$rest" ]]; do
        if [[ "$rest" == *","* ]]; then
          jname="${rest%%,*}"; rest="${rest#*,}"
        else
          jname="$rest"; rest=""
        fi
        local jc
        jc="$(jq -r --arg n "$jname" '((if type == "array" then . else (.jobs // []) end) | [.[] | select(.name == $n)]) | if length == 0 then "absent" else (.[0].conclusion // "") end' "$jobs_file" 2>/dev/null || echo absent)"
        if [[ "$jc" != "success" ]]; then
          job_state="red"
          local jclean
          jclean="$(_sb_ci_clean "$jname")"
          if [[ "$jc" == "absent" ]]; then
            job_detail="${jclean} absent"
          else
            job_detail="${jclean} conclusion=${jc}"
          fi
          break
        fi
      done
    fi
    if [[ "$job_state" == "red" ]]; then
      diagnostics+="${diagnostics:+$'\n'}${label}: red - ${clean_name} required job ${job_detail} (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" red"
    else
      diagnostics+="${diagnostics:+$'\n'}${label}: green - ${clean_name} conclusion=success (run ${row_wf_id}, attempt ${row_attempt})"
      states+=" green"
    fi
  done <"$reqs_file"
  local overall
  overall="$(_sb_ci_overall "$states")"
  printf 'DECISION=%s\n' "$overall"
  [[ -n "$diagnostics" ]] && printf '%s\n' "$diagnostics"
  return 0
}

_sb_ci_decide_generic() {
  local sha="$1" repo="$2" branch_filter="$3" runs_file="$4"
  local all_runs
  all_runs="$(cat "$runs_file")"
  local groups
  # Filter by sha (and branch/repo), then group by workflow path, event and branch.
  if [[ "$repo" == "{owner}/{repo}" || -z "$repo" ]]; then
    groups="$(printf '%s' "$all_runs" | jq -c --arg sha "$sha" --arg bf "$branch_filter" '
      ([ .[] | select((.head_sha // "") == $sha and ($bf == "" or (.head_branch // "") == $bf)) ]
       | sort_by([.path // "", .event // "", .head_branch // ""])
       | group_by([.path // "", .event // "", .head_branch // ""]))')"
  else
    groups="$(printf '%s' "$all_runs" | jq -c --arg sha "$sha" --arg repo "$repo" --arg bf "$branch_filter" '
      ([ .[] | select((.head_sha // "") == $sha and ($bf == "" or (.head_branch // "") == $bf) and ((.repository.full_name // "") == $repo)) ]
       | sort_by([.path // "", .event // "", .head_branch // ""])
       | group_by([.path // "", .event // "", .head_branch // ""]))')"
  fi
  local ngroups
  ngroups="$(printf '%s' "$groups" | jq 'length' 2>/dev/null || echo 0)"
  if [[ "$ngroups" == 0 || -z "$ngroups" ]]; then
    printf 'DECISION=missing\n'
    printf '%s: missing - no runs for %s (run -, attempt -)\n' "(-)" "$sha"
    return 0
  fi
  local diagnostics="" states="" idx=0
  while (( idx < ngroups )); do
    local grp
    grp="$(printf '%s' "$groups" | jq -c --argjson i "$idx" '.[$i]')"
    local gpath gevent gbranch
    gpath="$(printf '%s' "$grp" | jq -r '.[0].path // ""')"
    gevent="$(printf '%s' "$grp" | jq -r '.[0].event // ""')"
    gbranch="$(printf '%s' "$grp" | jq -r '.[0].head_branch // ""')"
    local win row_wf_id row_attempt row_status row_conclusion row_name
    win="$(_sb_ci_winner "$grp")"
    IFS=$'\t' read -r row_wf_id row_attempt _ row_status row_conclusion row_name <<<"$win"
    local clean_name label
    clean_name="$(_sb_ci_clean "$row_name")"
    label="${gpath} [${gevent}@${gbranch}]"
    # Values outside the documented sets prove nothing either way: they are reported as
    # missing (the hook stays silent, the release gate fails closed), never red or pending.
    local clean_status clean_conclusion
    clean_status="$(_sb_ci_clean "$row_status")"
    clean_conclusion="$(_sb_ci_clean "$row_conclusion")"
    if [[ "$row_status" == "$_SB_CI_UNREADABLE" ]] && _sb_ci_is_red_conclusion "$row_conclusion"; then
      row_status="completed"
    fi
    case "$row_status" in
      completed)
        case "$row_conclusion" in
          success|skipped|neutral)
            diagnostics+="${diagnostics:+$'\n'}${label}: green - ${clean_name} conclusion=${clean_conclusion} (run ${row_wf_id}, attempt ${row_attempt})"
            states+=" green" ;;
          failure|cancelled|timed_out|action_required|startup_failure|stale)
            diagnostics+="${diagnostics:+$'\n'}${label}: red - ${clean_name} conclusion=${clean_conclusion} (run ${row_wf_id}, attempt ${row_attempt})"
            states+=" red" ;;
          *)
            diagnostics+="${diagnostics:+$'\n'}${label}: missing - ${clean_name} unrecognised conclusion=${clean_conclusion} (run ${row_wf_id}, attempt ${row_attempt})"
            states+=" missing" ;;
        esac ;;
      queued|in_progress|waiting|requested|pending)
        diagnostics+="${diagnostics:+$'\n'}${label}: pending - ${clean_name} status=${clean_status} (run ${row_wf_id}, attempt ${row_attempt})"
        states+=" pending" ;;
      *)
        diagnostics+="${diagnostics:+$'\n'}${label}: missing - ${clean_name} unrecognised status=${clean_status} (run ${row_wf_id}, attempt ${row_attempt})"
        states+=" missing" ;;
    esac
    idx=$((idx + 1))
  done
  local overall
  overall="$(_sb_ci_overall "$states")"
  printf 'DECISION=%s\n' "$overall"
  [[ -n "$diagnostics" ]] && printf '%s\n' "$diagnostics"
  return 0
}
