#!/usr/bin/env bash
# Verify that a repository's effective GitHub rulesets protect the release path.
#
#   check-github-protections.sh [--repo OWNER/REPO | --rulesets-file FILE] [--min-approvals N]
#
# Required (S0 of the release-process repair plan, docs/RELEASE.md):
#   * the default branch requires a pull request (with at least --min-approvals approvals,
#     default 0), an up-to-date branch (strict policy) and every always-emitted CI context
#     below, reported by GitHub Actions;
#   * the default branch requires signed commits;
#   * v* release tags cannot be updated or deleted by anyone (no bypass actors);
#   * creating a v* tag is restricted (only listed bypass actors may create one).
# Every ruleset counted must be enforced ("active"). --rulesets-file reads a JSON array of
# detailed rulesets (the shape `gh api repos/<repo>/rulesets/<id>` returns); --repo fetches
# them with gh. Exit 0 = protected, 1 = a protection is missing, 2 = usage or read error.
set -euo pipefail

REQUIRED_CONTEXTS=("validate" "test (claude)" "test (codex)" "test-macos" "coverage" "gitleaks")
GITHUB_ACTIONS_APP_ID=15368
TAG_PATTERN="refs/tags/v*"

usage() { sed -n '4,16p' "$0" | sed 's/^# \{0,1\}//' >&2; }

REPO=""
RULESETS_FILE=""
MIN_APPROVALS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo|--rulesets-file|--min-approvals)
      [[ $# -ge 2 ]] || { printf 'ERROR: %s requires a value\n' "$1" >&2; exit 2; } ;;
  esac
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --rulesets-file) RULESETS_FILE="$2"; shift 2 ;;
    --min-approvals) MIN_APPROVALS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'ERROR: unknown argument: %s\n' "$1" >&2; usage; exit 2 ;;
  esac
done
[[ "$MIN_APPROVALS" =~ ^[0-9]+$ ]] || { echo "ERROR: --min-approvals must be a whole number" >&2; exit 2; }
if [[ -n "$REPO" && -n "$RULESETS_FILE" ]] || [[ -z "$REPO" && -z "$RULESETS_FILE" ]]; then
  echo "ERROR: pass exactly one of --repo or --rulesets-file" >&2; exit 2
fi
command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required" >&2; exit 2; }

if [[ -n "$RULESETS_FILE" ]]; then
  [[ -r "$RULESETS_FILE" ]] || { printf 'ERROR: cannot read %s\n' "$RULESETS_FILE" >&2; exit 2; }
  RULESETS="$(cat "$RULESETS_FILE")"
else
  command -v gh >/dev/null 2>&1 || { echo "ERROR: gh is required for --repo" >&2; exit 2; }
  ids="$(gh api "repos/${REPO}/rulesets?includes_parents=true&per_page=100" --jq '.[].id')" \
    || { printf 'ERROR: cannot list rulesets for %s\n' "$REPO" >&2; exit 2; }
  RULESETS="[]"
  for id in $ids; do
    one="$(gh api "repos/${REPO}/rulesets/${id}")" || { printf 'ERROR: cannot read ruleset %s\n' "$id" >&2; exit 2; }
    RULESETS="$(jq -c --argjson one "$one" '. + [$one]' <<<"$RULESETS")"
  done
fi
if ! jq -e 'type == "array"' <<<"$RULESETS" >/dev/null 2>&1; then
  echo "ERROR: rulesets are not a JSON array" >&2; exit 2
fi

contexts_json="$(printf '%s\n' "${REQUIRED_CONTEXTS[@]}" | jq -R . | jq -sc .)"

# One jq program reports every missing protection, one per line.
problems="$(jq -r \
  --argjson contexts "$contexts_json" \
  --argjson app "$GITHUB_ACTIONS_APP_ID" \
  --argjson min_approvals "$MIN_APPROVALS" \
  --arg tag_pattern "$TAG_PATTERN" '
  def active: map(select(.enforcement == "active"));
  def on_default: map(select(.target == "branch"
      and ((.conditions.ref_name.include // []) | any(. == "~DEFAULT_BRANCH" or . == "~ALL"))));
  def on_tags: map(select(.target == "tag"
      and ((.conditions.ref_name.include // []) | any(. == $tag_pattern or . == "~ALL"))));
  def rules_of($type): [ .[] | .rules[]? | select(.type == $type) ];
  def no_bypass: map(select((.bypass_actors // []) | length == 0));

  (active | on_default) as $main
  | (active | on_tags) as $tags
  | [
      ( $main | rules_of("pull_request") ) as $pr
      | if ($pr | length) == 0 then "main: no active pull_request rule on the default branch"
        elif ($pr | map(.parameters.required_approving_review_count // 0) | max) < $min_approvals
        then "main: pull_request rule requires fewer than \($min_approvals) approving reviews"
        else empty end,

      ( $main | rules_of("required_status_checks") ) as $rsc
      | if ($rsc | length) == 0 then "main: no active required_status_checks rule on the default branch"
        else
          ( [ $rsc[] | .parameters.required_status_checks[]? ] ) as $checks
          | ( if ($rsc | any(.parameters.strict_required_status_checks_policy == true)) then empty
              else "main: required_status_checks is not strict (branch must be up to date before merging)" end ),
            ( $contexts[] as $c
              | ( [ $checks[] | select(.context == $c) ] ) as $m
              | if ($m | length) == 0 then "main: required check missing: \($c)"
                elif ($m | any((.integration_id // null) == $app)) then empty
                else "main: required check \($c) is not pinned to GitHub Actions (integration_id \($app))" end )
        end,

      if ( $main | no_bypass | rules_of("required_signatures") | length ) == 0
      then "main: no active required_signatures rule without bypass actors" else empty end,

      if ( $tags | rules_of("update") | length ) == 0
      then "tags: \($tag_pattern) has no active update (move) protection" else empty end,
      if ( $tags | rules_of("deletion") | length ) == 0
      then "tags: \($tag_pattern) has no active deletion protection" else empty end,
      if ( $tags | rules_of("update") | length ) > 0 and ( $tags | no_bypass | rules_of("update") | length ) == 0
      then "tags: \($tag_pattern) update protection has bypass actors (no one may move a release tag)" else empty end,
      if ( $tags | rules_of("deletion") | length ) > 0 and ( $tags | no_bypass | rules_of("deletion") | length ) == 0
      then "tags: \($tag_pattern) deletion protection has bypass actors (no one may delete a release tag)" else empty end,
      if ( $tags | rules_of("creation") | length ) == 0
      then "tags: \($tag_pattern) creation is not restricted" else empty end
    ]
  | .[]
' <<<"$RULESETS")"

if [[ -n "$problems" ]]; then
  echo "GitHub release-path protections are incomplete:"
  printf '  - %s\n' "${problems//$'\n'/$'\n'  - }"
  exit 1
fi
echo "OK: default branch and ${TAG_PATTERN} release tags are protected."
