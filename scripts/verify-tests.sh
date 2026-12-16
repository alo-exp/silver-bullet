#!/usr/bin/env bash
set -euo pipefail

# Silver Bullet test execution gate.
# Runs the project's configured verify commands (or stack defaults), then writes
# a freshness marker consumed by the delivery hooks.
#
# GitHub mode (--github, or "verify": {"mode": "github"} in .silver-bullet.json)
# runs NO local test command: it observes the required workflows' results on
# GitHub for the unchanged HEAD commit and records them itself. Push-event
# runs count, so the first pull request does not depend on a not-yet-open PR
# check. The default stays local, so downstream projects keep today's
# behaviour. NOTE: this lane carries a small local evaluator for the runs
# payload; when P3's shared hooks/lib/ci-decision.sh lands it should replace
# vt_evaluate_runs_json below.

umask 0077

# Source runtime path selector so the freshness marker follows the host runtime.
_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd 2>/dev/null)" || _repo_root=""
if [[ -f "$_repo_root/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$_repo_root/hooks/lib/runtime-paths.sh"
fi

find_repo_root() {
  local start="${1:-$PWD}"
  while true; do
    if [[ -f "$start/.silver-bullet.json" ]]; then
      printf '%s' "$start"
      return 0
    fi
    if [[ -d "$start/.git" ]] || [[ "$start" == "/" ]]; then
      break
    fi
    start=$(dirname "$start")
  done
  return 1
}

resolve_marker_file() {
  local default="${SB_RUNTIME_STATE_DIR}/verify-tests-state"
  local candidate="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-$default}"
  case "$candidate" in
    "${SB_RUNTIME_HOME_ROOT}"/.silver-bullet/*) printf '%s' "$candidate" ;;
    *) printf '%s' "$default" ;;
  esac
}

load_configured_commands() {
  local config_file="$1"
  if command -v jq >/dev/null 2>&1 && [[ -f "$config_file" ]]; then
    jq -r '.verify_commands[]? // empty' "$config_file" 2>/dev/null || true
  fi
}

load_configured_mode() {
  local config_file="$1"
  if command -v jq >/dev/null 2>&1 && [[ -f "$config_file" ]]; then
    jq -r '.verify.mode // empty' "$config_file" 2>/dev/null || true
  fi
}

detect_default_commands() {
  local repo_root="$1"

  if [[ -f "$repo_root/tests/run-all-tests.sh" ]]; then
    printf '%s\n' "bash tests/run-all-tests.sh"
    return 0
  fi

  # a package.json without a test script has no tests to run: `npm test --if-present` would exit 0 and
  # the marker would claim a test run that never happened (R1-35)
  if [[ -f "$repo_root/package.json" ]] && jq -e '(.scripts.test // "") != ""' "$repo_root/package.json" >/dev/null 2>&1; then
    printf '%s\n' "npm test"
    return 0
  fi

  if [[ -f "$repo_root/pyproject.toml" ]] || [[ -f "$repo_root/pytest.ini" ]] || [[ -f "$repo_root/setup.py" ]] || [[ -f "$repo_root/setup.cfg" ]]; then
    printf '%s\n' "pytest"
    return 0
  fi

  if [[ -f "$repo_root/Cargo.toml" ]]; then
    printf '%s\n' "cargo test"
    return 0
  fi

  if [[ -f "$repo_root/go.mod" ]]; then
    printf '%s\n' "go test ./..."
    return 0
  fi

  if [[ -f "$repo_root/Gemfile" ]]; then
    printf '%s\n' "bundle exec rspec"
    return 0
  fi

  if [[ -f "$repo_root/composer.json" ]]; then
    printf '%s\n' "composer run test"
    return 0
  fi

  if compgen -G "$repo_root/*.csproj" >/dev/null || compgen -G "$repo_root/*.sln" >/dev/null; then
    printf '%s\n' "dotnet test --no-build"
    return 0
  fi

  if [[ -f "$repo_root/mix.exs" ]]; then
    printf '%s\n' "mix test"
    return 0
  fi

  if [[ -f "$repo_root/Package.swift" ]]; then
    printf '%s\n' "swift test"
    return 0
  fi

  if [[ -f "$repo_root/pubspec.yaml" ]]; then
    printf '%s\n' "flutter test"
    return 0
  fi

  return 1
}

run_command() {
  local repo_root="$1"
  local command_str="$2"
  printf '[verify-tests] Running: %s\n' "$command_str"
  if ! (cd "$repo_root" && bash -e -u -o pipefail -c "$command_str"); then
    printf '[verify-tests] Failed: %s\n' "$command_str" >&2
    return 1
  fi
  printf '[verify-tests] Passed: %s\n' "$command_str"
}

vt_usage() {
  cat <<'EOF'
usage: verify-tests.sh [--github [--repo OWNER/REPO] [--max-age MINUTES] [--workflows LIST]]

Local mode (default): run .silver-bullet.json verify_commands (or stack
defaults) and write the freshness marker.

GitHub mode (--github, or verify.mode="github" in .silver-bullet.json):
run no local test command. Observe the required workflows on GitHub for
the unchanged HEAD commit and record the observation in the marker.
Push-event runs count; no pull_request run is required. The marker is
treated as stale by the delivery hooks once it is older than --max-age
minutes (default 360) or names a different commit.

  --github              select GitHub mode
  --repo OWNER/REPO     require the origin remote to name this repository
  --max-age MINUTES     marker validity window in minutes (default 360)
  --workflows LIST      comma-separated required workflow names
                        (default: CI, Secret Scan)
  --help, -h            show this help

Environment:
  SILVER_BULLET_VERIFY_TESTS_STATE_FILE  marker path (inside the runtime root)
EOF
}

# vt_evaluate_runs_json RUNS_JSON HEAD_SHA WORKFLOW...
# Prints one TSV line per required workflow: name, run-id (or -), verdict,
# detail. Verdict is "ok" only when a run for exactly HEAD_SHA completed
# with conclusion success and every job of that run succeeded. Any event
# counts (push runs satisfy a candidate branch before its PR exists).
# NOTE(P4/P3): swap this local evaluator for hooks/lib/ci-decision.sh when P3 lands.
vt_evaluate_runs_json() {
  local runs_json="$1"
  local head_sha="$2"
  shift 2
  local workflow
  for workflow in "$@"; do
    printf '%s\n' "$runs_json" | jq -r --arg sha "$head_sha" --arg wf "$workflow" '
      def pick(f): [ .workflow_runs[] | select(f) ] | sort_by(.id // 0) | last;
      pick((.name // "") == $wf) as $latest
      | if $latest == null then [$wf, "-", "missing", "no run for this head sha"]
        elif ($latest.head_sha // "") != $sha then [$wf, "-", "wrong-sha", "run head_sha is " + ($latest.head_sha // "")]
        elif ($latest.status // "") != "completed" then [$wf, ($latest.id // "-" | tostring), "pending", "status is " + ($latest.status // "")]
        elif ($latest.conclusion // "") != "success" then [$wf, ($latest.id // "-" | tostring), "not-success", "conclusion is " + ($latest.conclusion // "")]
        else [$wf, ($latest.id // "-" | tostring), "ok", $latest.event // ""]
        end | @tsv'
  done
}

# vt_evaluate_jobs_json JOBS_JSON -> prints "ok" or " <job> is <conclusion>".
vt_evaluate_jobs_json() {
  local jobs_json="$1"
  local verdict
  verdict="$(printf '%s\n' "$jobs_json" | jq -r '
    [ .jobs[]? | select((.conclusion // "") != "success") ]
    | first
    | if . == null then "ok"
      else "bad\t" + (.name // "job") + " is " + (.conclusion // "not completed")
      end')"
  printf '%s' "$verdict"
}

vt_gh_api() {
  # vt_gh_api ENDPOINT...: one gh api call, bounded by the caller's pipefail.
  gh api "$@"
}

run_github_mode() {
  local repo_root="$1"
  local marker_file="$2"
  local want_repo="$3"
  local max_age="$4"
  local workflows_csv="$5"

  if [[ "$max_age" =~ ^[0-9]+$ ]] && [[ "$max_age" -gt 0 ]]; then
    :
  else
    printf '[verify-tests] --max-age must be a positive number of minutes (got: %s)\n' "$max_age" >&2
    return 1
  fi

  local required_workflows=()
  local wf_item
  if [[ -n "$workflows_csv" ]]; then
    local IFS=,
    read -ra required_workflows <<<"$workflows_csv"
    unset IFS
  else
    required_workflows=("CI" "Secret Scan")
  fi
  if [[ ${#required_workflows[@]} -eq 0 ]]; then
    printf '[verify-tests] --workflows names no workflow\n' >&2
    return 1
  fi
  for wf_item in "${required_workflows[@]}"; do
    if [[ -z "$wf_item" ]]; then
      printf '[verify-tests] --workflows contains an empty name\n' >&2
      return 1
    fi
  done

  if [[ -n "$want_repo" && ! "$want_repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    printf '[verify-tests] --repo must be OWNER/REPO (got: %s)\n' "$want_repo" >&2
    return 1
  fi

  if ! command -v jq >/dev/null 2>&1; then
    printf '[verify-tests] GitHub mode requires jq\n' >&2
    return 1
  fi
  if ! command -v gh >/dev/null 2>&1; then
    printf '[verify-tests] GitHub mode requires the gh CLI on PATH\n' >&2
    return 1
  fi

  local porcelain
  porcelain="$(git -C "$repo_root" status --porcelain 2>/dev/null)" || {
    printf '[verify-tests] could not read git status in %s\n' "$repo_root" >&2
    return 1
  }
  if [[ -n "$porcelain" ]]; then
    printf '[verify-tests] refusing GitHub mode on a dirty tree; commit or stash the changes first:\n%s\n' "$porcelain" >&2
    return 1
  fi

  local head_sha
  head_sha="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null)" || {
    printf '[verify-tests] could not resolve HEAD in %s\n' "$repo_root" >&2
    return 1
  }
  if [[ ! "$head_sha" =~ ^[0-9a-f]{40}$ ]]; then
    printf '[verify-tests] HEAD did not resolve to a commit sha (got: %s)\n' "$head_sha" >&2
    return 1
  fi

  local origin_url repo
  origin_url="$(git -C "$repo_root" remote get-url origin 2>/dev/null)" || {
    printf '[verify-tests] no origin remote; GitHub mode needs a github remote\n' >&2
    return 1
  }
  repo=""
  if [[ "$origin_url" =~ github\.com[:/]([^/]+)/([^/]+)$ ]]; then
    repo="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
  fi
  if [[ -z "$repo" ]]; then
    printf '[verify-tests] origin is not a GitHub remote: %s\n' "$origin_url" >&2
    return 1
  fi
  if [[ -n "$want_repo" && "$want_repo" != "$repo" ]]; then
    printf '[verify-tests] repo mismatch: --repo %s but origin resolves to %s\n' "$want_repo" "$repo" >&2
    return 1
  fi

  printf '[verify-tests] GitHub mode: observing required workflows for %s at %s (no local test command will run)\n' "$repo" "$head_sha"

  # List every run for exactly this HEAD sha (paginated, newest pages first
  # is not guaranteed, so read all pages and let the evaluator keep the
  # latest run per workflow by id).
  local runs_json="" page=1 page_json page_runs
  while true; do
    if ! page_json="$(vt_gh_api "repos/${repo}/actions/runs?head_sha=${head_sha}&per_page=100&page=${page}")"; then
      printf '[verify-tests] gh api failed listing runs for %s\n' "$head_sha" >&2
      return 1
    fi
    if ! printf '%s' "$page_json" | jq -e '.workflow_runs | type == "array"' >/dev/null 2>&1; then
      printf '[verify-tests] gh api returned a malformed runs payload\n' >&2
      return 1
    fi
    page_runs="$(printf '%s' "$page_json" | jq -r '.workflow_runs | length')"
    if [[ "$page" -eq 1 ]]; then
      runs_json="$page_json"
    else
      runs_json="$(printf '%s\n%s\n' "$runs_json" "$page_json" | jq -s '{total_count: .[0].total_count, workflow_runs: ([.[].workflow_runs[]] | unique_by(.id))}')"
    fi
    [[ "$page_runs" -ge 100 ]] || break
    page=$((page + 1))
    if [[ "$page" -gt 10 ]]; then
      printf '[verify-tests] paginated runs listing exceeded 10 pages\n' >&2
      return 1
    fi
  done

  if ! printf '%s' "$runs_json" | jq -e '.workflow_runs | type == "array"' >/dev/null 2>&1; then
    printf '[verify-tests] gh api returned a malformed runs payload\n' >&2
    return 1
  fi

  local eval_lines eval_failed=0 run_ids="" detail
  eval_lines="$(vt_evaluate_runs_json "$runs_json" "$head_sha" "${required_workflows[@]}")"
  while IFS=$'\t' read -r workflow run_id verdict detail; do
    [[ -n "$workflow" ]] || continue
    case "$verdict" in
      ok)
        local jobs_json jobs_verdict job_detail
        if ! jobs_json="$(vt_gh_api "repos/${repo}/actions/runs/${run_id}/jobs?per_page=100")"; then
          printf '[verify-tests] gh api failed listing jobs for run %s (%s)\n' "$run_id" "$workflow" >&2
          eval_failed=1
          continue
        fi
        if ! printf '%s' "$jobs_json" | jq -e '.jobs | type == "array"' >/dev/null 2>&1; then
          printf '[verify-tests] gh api returned a malformed jobs payload for run %s (%s)\n' "$run_id" "$workflow" >&2
          eval_failed=1
          continue
        fi
        jobs_verdict="$(vt_evaluate_jobs_json "$jobs_json")"
        job_detail="${jobs_verdict#bad$'\t'}"
        if [[ "$jobs_verdict" == ok ]]; then
          run_ids="${run_ids}${run_ids:+,}${workflow}:${run_id}"
          detail="(${detail}) every job succeeded"
        else
          printf '[verify-tests] required workflow %s run %s has a non-success job: %s\n' "$workflow" "$run_id" "$job_detail" >&2
          eval_failed=1
          continue
        fi
        ;;
      missing)
        printf '[verify-tests] required workflow %s has no run for HEAD %s\n' "$workflow" "$head_sha" >&2
        eval_failed=1
        ;;
      wrong-sha)
        printf '[verify-tests] required workflow %s run is for another sha: %s\n' "$workflow" "$detail" >&2
        eval_failed=1
        ;;
      pending)
        printf '[verify-tests] required workflow %s run %s is %s\n' "$workflow" "$run_id" "$detail" >&2
        eval_failed=1
        ;;
      *)
        printf '[verify-tests] required workflow %s run %s: %s (%s)\n' "$workflow" "$run_id" "$verdict" "$detail" >&2
        eval_failed=1
        ;;
    esac
  done <<<"$eval_lines"
  if [[ "$eval_failed" -ne 0 ]]; then
    return 1
  fi

  local head_after
  head_after="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null)" || head_after=""
  if [[ "$head_after" != "$head_sha" ]]; then
    printf '[verify-tests] HEAD changed during the GitHub check (%s -> %s); refusing to record the observation\n' "$head_sha" "$head_after" >&2
    return 1
  fi

  local observed_at observed_epoch
  observed_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  observed_epoch="$(date -u '+%s')"

  mkdir -p "$(dirname "$marker_file")"
  {
    printf 'verified_at=%s\n' "$observed_at"
    printf 'verified_epoch=%s\n' "$observed_epoch"
    printf 'repo_root=%s\n' "$repo_root"
    printf 'mode=github\n'
    printf 'sha=%s\n' "$head_sha"
    printf 'repo=%s\n' "$repo"
    printf 'runs=%s\n' "$run_ids"
    printf 'max_age_minutes=%s\n' "$max_age"
    printf 'commands:\n'
    printf '  - github: observed %s\n' "$run_ids"
  } >"$marker_file"

  printf '[verify-tests] ✅ GitHub results verified for %s at %s (runs: %s); marker written to %s\n' "$repo" "$head_sha" "$run_ids" "$marker_file"
}

main() {
  local github_mode=0 want_repo="" max_age=360 workflows_csv=""
  local -a raw_args=("$@")
  local i=0
  while [[ $i -lt ${#raw_args[@]} ]]; do
    local arg="${raw_args[$i]}"
    case "$arg" in
      --github)
        github_mode=1
        i=$((i + 1))
        ;;
      --repo)
        if [[ $((i + 1)) -ge ${#raw_args[@]} ]]; then
          printf '[verify-tests] --repo needs a value (OWNER/REPO)\n' >&2
          exit 1
        fi
        want_repo="${raw_args[$((i + 1))]}"
        i=$((i + 2))
        ;;
      --repo=*)
        want_repo="${arg#--repo=}"
        i=$((i + 1))
        ;;
      --max-age)
        if [[ $((i + 1)) -ge ${#raw_args[@]} ]]; then
          printf '[verify-tests] --max-age needs a value (minutes)\n' >&2
          exit 1
        fi
        max_age="${raw_args[$((i + 1))]}"
        i=$((i + 2))
        ;;
      --max-age=*)
        max_age="${arg#--max-age=}"
        i=$((i + 1))
        ;;
      --workflows)
        if [[ $((i + 1)) -ge ${#raw_args[@]} ]]; then
          printf '[verify-tests] --workflows needs a value (comma-separated names)\n' >&2
          exit 1
        fi
        workflows_csv="${raw_args[$((i + 1))]}"
        i=$((i + 2))
        ;;
      --workflows=*)
        workflows_csv="${arg#--workflows=}"
        i=$((i + 1))
        ;;
      --help | -h)
        vt_usage
        exit 0
        ;;
      *)
        printf '[verify-tests] unknown argument: %s\n' "$arg" >&2
        vt_usage >&2
        exit 1
        ;;
    esac
  done

  local repo_root config_file marker_file
  if ! repo_root="$(find_repo_root "$PWD")"; then
    echo "[verify-tests] Could not locate a Silver Bullet project root (.silver-bullet.json missing)." >&2
    exit 1
  fi

  config_file="$repo_root/.silver-bullet.json"
  marker_file="$(resolve_marker_file)"

  if [[ "$github_mode" -eq 0 ]]; then
    local configured_mode=""
    configured_mode="$(load_configured_mode "$config_file")"
    if [[ "$configured_mode" == "github" ]]; then
      github_mode=1
    fi
  fi

  if [[ "$github_mode" -eq 1 ]]; then
    if ! run_github_mode "$repo_root" "$marker_file" "$want_repo" "$max_age" "$workflows_csv"; then
      exit 1
    fi
    return 0
  fi

  local configured_commands=()
  if [[ -f "$config_file" ]]; then
    while IFS= read -r command_str; do
      [[ -n "$command_str" ]] || continue
      configured_commands+=("$command_str")
    done < <(load_configured_commands "$config_file")
  fi

  local commands=()
  if [[ ${#configured_commands[@]} -gt 0 ]]; then
    commands=("${configured_commands[@]}")
    echo "[verify-tests] Using verify_commands from .silver-bullet.json"
  else
    local default_commands=()
    if default_output=$(detect_default_commands "$repo_root"); then
      while IFS= read -r command_str; do
        default_commands+=("$command_str")
      done <<< "$default_output"
    fi

    if [[ ${#default_commands[@]} -gt 0 ]]; then
      commands=("${default_commands[@]}")
      echo "[verify-tests] Using stack default test command(s)"
    fi
  fi

  if [[ ${#commands[@]} -eq 0 ]]; then
    echo "[verify-tests] No verify commands found." >&2
    echo "[verify-tests] Add .silver-bullet.json verify_commands or create tests/run-all-tests.sh." >&2
    exit 1
  fi

  printf '[verify-tests] Repo root: %s\n' "$repo_root"

  local command_str
  for command_str in "${commands[@]}"; do
    if ! run_command "$repo_root" "$command_str"; then
      exit 1
    fi
  done

  mkdir -p "$(dirname "$marker_file")"
  {
    printf 'verified_at=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    printf 'repo_root=%s\n' "$repo_root"
    printf 'commands:\n'
    for command_str in "${commands[@]}"; do
      printf '  - %s\n' "$command_str"
    done
  } > "$marker_file"

  printf '[verify-tests] ✅ Test execution gate passed; marker written to %s\n' "$marker_file"
}

main "$@"
