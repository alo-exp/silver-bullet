#!/usr/bin/env bash
set -euo pipefail

PASS=0
FAIL=0

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -F "$needle" <<<"$haystack" >/dev/null; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — missing [$needle]"
    (( FAIL++ )) || true
  fi
}

workflow="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/announce-release.yml"
content="$(cat "$workflow")"

assert_contains "workflow uses fixed thread key" "silver-bullet-updates" "$content"
assert_contains "workflow sets threadKey" "threadKey" "$content"
assert_contains "workflow falls back to new thread" "messageReplyOption=REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD" "$content"
assert_contains "workflow keeps stable thread title" "Silver Bullet Updates" "$content"

# The card logo must be a tracked image served from the repository: the website is built by the
# Ālo Labs site kit, which serves no logo.png, so a site URL would show a broken image.
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
logo_url="$(sed -n 's/.*--arg logo "\([^"]*\)".*/\1/p' "$workflow")"
logo_prefix="https://raw.githubusercontent.com/alo-exp/silver-bullet/main/"
logo_path="${logo_url#"$logo_prefix"}"
if [[ -n "$logo_url" && "$logo_path" != "$logo_url" && -f "$repo_root/$logo_path" ]] \
  && git -C "$repo_root" ls-files --error-unmatch -- "$logo_path" >/dev/null 2>&1 \
  && [[ "$(head -c 8 "$repo_root/$logo_path" | od -An -tx1 | tr -d ' \n')" == "89504e470d0a1a0a" ]]; then
  echo "PASS: card logo is a tracked PNG served from main ($logo_path)"
  (( PASS++ )) || true
else
  echo "FAIL: card logo [$logo_url] is not a tracked PNG under $logo_prefix"
  (( FAIL++ )) || true
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
