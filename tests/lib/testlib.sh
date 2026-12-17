# shellcheck shell=bash
# Shared helpers for tests/**/test-*.sh.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
#   tl_init                      # sandbox HOME + temp dir, counters, cleanup trap
#   tl_stub jq 'echo stubbed'    # fake command first on PATH
#   tl_run_hook hooks/foo.sh "$(tl_hook_json PreToolUse Bash 'git push')"
#   assert_eq "blocks push" 2 "$TL_STATUS"
#   tl_results                   # prints "Results: N passed, M failed"; non-zero on failure
#
# Every test gets its own HOME, so runtime state (~/.claude, ~/.codex, ...) never
# touches the real home directory. Python user packages stay importable because
# PYTHONUSERBASE is pinned to the real user base before HOME changes.

TL_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=sandbox-env.sh
source "$(dirname "${BASH_SOURCE[0]}")/sandbox-env.sh"
TL_PASS=0
TL_FAIL=0

# tl_init [runtime]: create the sandbox and recompute SB runtime paths inside it.
tl_init() {
  local runtime="${1:-${SILVER_BULLET_RUNTIME:-claude}}"
  TL_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sbtest.XXXXXX")"
  TL_TMP="$(cd "$TL_TMP" && pwd -P)"
  TL_BIN="$TL_TMP/bin"
  mkdir -p "$TL_BIN" "$TL_TMP/home"
  if [[ -z "${PYTHONUSERBASE:-}" ]] && command -v python3 >/dev/null 2>&1; then
    PYTHONUSERBASE="$(python3 -m site --user-base 2>/dev/null || true)"
    export PYTHONUSERBASE
  fi
  export HOME="$TL_TMP/home"
  export PATH="$TL_BIN:$PATH"
  # Guard privilege escalation and system package managers: code under test that reaches one
  # (a hook's prerequisite repair runs `sudo apt-get install`) must record the attempt and
  # fail, never change the machine; on CI runners sudo needs no password. Commands the code
  # probes for to pick a platform branch (brew, launchctl, systemctl) are left alone so the
  # branch taken stays the host's. tl_stub replaces a guard.
  local guarded
  for guarded in sudo apt-get apt dnf yum snap; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %q "$*" >>%q\nexit 1\n' \
      "$guarded" "$TL_TMP/guarded-commands.log" >"$TL_BIN/$guarded"
    chmod +x "$TL_BIN/$guarded"
  done
  export SILVER_BULLET_RUNTIME="$runtime"
  # KAY_HOME, PI_CODING_AGENT_DIR, CODEX_HOME, CLAUDE_CONFIG_DIR, ...: none may point the
  # recomputed runtime paths, or a fixture, at the developer's real install
  sb_test_scrub_runtime_env
  # shellcheck source=../../hooks/lib/runtime-paths.sh
  source "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh"
  export SB_RUNTIME_HOME_ROOT SB_RUNTIME_STATE_DIR SB_RUNTIME_PLUGIN_CACHE_ROOT SB_RUNTIME_NAME
  sb_test_assert_sandboxed || exit 70
  mkdir -p "$SB_RUNTIME_STATE_DIR"
  trap 'tl_cleanup' EXIT
}

tl_cleanup() {
  [[ -n "${TL_TMP:-}" && -d "$TL_TMP" ]] || return 0
  rm -rf "$TL_TMP" 2>/dev/null && return 0
  # A test can leave a lock behind: the BSD immutable flag (chflags uchg, macOS) or a read-only directory.
  if command -v chflags >/dev/null 2>&1; then chflags -R nouchg "$TL_TMP" 2>/dev/null || true; fi
  find "$TL_TMP" -type d -exec chmod u+rwx {} + 2>/dev/null || true
  rm -rf "$TL_TMP" 2>/dev/null || printf 'warning: could not remove %s\n' "$TL_TMP" >&2
  return 0
}

# tl_fake_plugin_root: a throw-away copy of the plugin (hooks plus the scripts the delivery gates load from
# the plugin root, never from the project): the evidence validator and the RC predicate library are real,
# the LAUNCH-REVIEW and SENTINEL validators are stubs that exit 0. Prints the copy's path. Tests replace a
# stub (printf '#!/usr/bin/env bash\nexit 1\n') to exercise a failing validator.
tl_fake_plugin_root() {
  local dest="$TL_TMP/plugin" stub
  if [[ ! -d "$dest/hooks" ]]; then
    mkdir -p "$dest/scripts/lib" "$dest/tests"
    cp -a "$TL_REPO_ROOT/hooks" "$dest/hooks"
    # the coverage tracer (BASH_ENV of run-coverage.sh) is the one startup file the push scope accepts, and only
    # as the file the hook's own root names
    ln -s "$TL_REPO_ROOT/tests/coverage" "$dest/tests/coverage"
    for stub in skills agents templates host-bundles; do
      [[ -d "$TL_REPO_ROOT/$stub" ]] && ln -s "$TL_REPO_ROOT/$stub" "$dest/$stub"
    done
    cp "$TL_REPO_ROOT/scripts/lib/pre-release-host-isolation.sh" "$TL_REPO_ROOT/scripts/lib/evidence_common.py" "$dest/scripts/lib/"
    cp "$TL_REPO_ROOT/scripts/lib/release-surface-allowlist.txt" "$dest/scripts/lib/"
    cp "$TL_REPO_ROOT/scripts/lib/agent-plugins-catalog.json" "$dest/scripts/lib/"
    cp "$TL_REPO_ROOT/hooks/core-rules.sha256" "$dest/hooks/"
    cp "$TL_REPO_ROOT/scripts/validate-evidence-findings.sh" "$TL_REPO_ROOT/scripts/validate-evidence-findings.py" "$dest/scripts/"
    for stub in validate-launch-review.sh validate-sentinel-skills-manifest.sh; do
      printf '#!/usr/bin/env bash\nexit 0\n' >"$dest/scripts/$stub"
      chmod +x "$dest/scripts/$stub"
    done
  fi
  printf '%s' "$dest"
}

tl_pass() { echo "PASS: $1"; TL_PASS=$((TL_PASS + 1)); }
tl_fail() { echo "FAIL: $1"; TL_FAIL=$((TL_FAIL + 1)); }

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then tl_pass "$name"; else tl_fail "$name (expected '$expected', got '$actual')"; fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then tl_pass "$name"; else tl_fail "$name (missing '$needle' in: ${haystack:0:300})"; fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" != *"$needle"* ]]; then tl_pass "$name"; else tl_fail "$name (unexpected '$needle' in: ${haystack:0:300})"; fi
}

assert_match() {
  local name="$1" regex="$2" value="$3"
  if [[ "$value" =~ $regex ]]; then tl_pass "$name"; else tl_fail "$name ('$value' does not match /$regex/)"; fi
}

assert_file_exists() {
  if [[ -e "$2" ]]; then tl_pass "$1"; else tl_fail "$1 (missing file $2)"; fi
}

assert_file_absent() {
  if [[ ! -e "$2" ]]; then tl_pass "$1"; else tl_fail "$1 (unexpected file $2)"; fi
}

# tl_run <cmd...>: run a command, capturing stdout/stderr/status in TL_OUT/TL_ERR/TL_STATUS.
tl_run() {
  local out_file="$TL_TMP/.out" err_file="$TL_TMP/.err"
  TL_STATUS=0
  "$@" >"$out_file" 2>"$err_file" </dev/null || TL_STATUS=$?
  TL_OUT="$(cat "$out_file")"
  TL_ERR="$(cat "$err_file")"
}

# tl_run_stdin <input> <cmd...>: like tl_run but feeds <input> on stdin.
# shellcheck disable=SC2034  # TL_STATUS/TL_OUT/TL_ERR are outputs read by the sourcing test
tl_run_stdin() {
  local input="$1"
  shift
  local out_file="$TL_TMP/.out" err_file="$TL_TMP/.err" in_file="$TL_TMP/.tl_stdin"
  TL_STATUS=0
  # A file, not a pipe: a command that exits without reading would otherwise
  # kill the writer with SIGPIPE and pipefail would report 141.
  printf '%s' "$input" >"$in_file"
  "$@" <"$in_file" >"$out_file" 2>"$err_file" || TL_STATUS=$?
  TL_OUT="$(cat "$out_file")"
  TL_ERR="$(cat "$err_file")"
}

# tl_run_hook <hook path relative to repo or absolute> <json>: run a hook with JSON on stdin.
tl_run_hook() {
  local hook="$1" json="$2"
  [[ "$hook" == /* ]] || hook="$TL_REPO_ROOT/$hook"
  tl_run_stdin "$json" bash "$hook"
}

# tl_hook_json <event> <tool> [command-or-path] [extra-json-object]: build hook input.
tl_hook_json() {
  local event="$1" tool="$2" arg="${3:-}" extra="${4:-{\}}"
  local input_key="command"
  case "$tool" in
    Edit|Write|MultiEdit|Read) input_key="file_path" ;;
    Skill) input_key="skill" ;;
  esac
  jq -cn --arg e "$event" --arg t "$tool" --arg k "$input_key" --arg v "$arg" --argjson x "$extra" \
    '{hook_event_name:$e, tool_name:$t, tool_input:({($k):$v} + $x), cwd:env.PWD}'
}

# tl_stub <name> <bash body>: install a fake executable first on PATH.
tl_stub() {
  local name="$1" body="${2:-exit 0}"
  printf '#!/usr/bin/env bash\n%s\n' "$body" >"$TL_BIN/$name"
  chmod +x "$TL_BIN/$name"
}

# tl_path_without <cmd...>: print a PATH value under which the named commands are absent.
# Every other executable on the current PATH stays reachable through symlinks.
tl_path_without() {
  local dir="$TL_TMP/path-without-$*"
  dir="${dir// /-}"
  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir"
    local p entry name skip
    local IFS=:
    for p in $PATH; do
      [[ -d "$p" ]] || continue
      for entry in "$p"/*; do
        name="${entry##*/}"
        [[ -x "$entry" && ! -e "$dir/$name" ]] || continue
        skip=0
        local excluded
        for excluded in "$@"; do [[ "$name" == "$excluded" ]] && skip=1; done
        [[ "$skip" -eq 1 ]] || ln -s "$entry" "$dir/$name"
      done
    done
  fi
  printf '%s' "$dir"
}

# _tl_when: GNU `date -d` / `touch -d` time words, parsed the same on GNU and BSD userlands (macOS touch
# and date have no -d for these forms). <when> is @EPOCH, YYYY-MM-DD[ |T]HH:MM[:SS][ UTC|Z] (local time
# without UTC or Z), or a relative "N unit(s) ago", "+N unit(s)" or "-N unit(s)" with unit second, minute,
# hour or day. Modes: touch WHEN FILE... | date WHEN +FORMAT (the format is strftime, in UTC).
_tl_when() {
  python3 - "$@" <<'TL_WHEN_PY'
import calendar, os, re, sys, time
mode, when, rest = sys.argv[1], sys.argv[2].strip(), sys.argv[3:]
units = {"second": 1, "minute": 60, "hour": 3600, "day": 86400}
m_rel = re.fullmatch(r"([+-]?)(\d+) +(second|minute|hour|day)s?( +ago)?", when)
m_abs = re.fullmatch(r"(\d{4})-(\d\d)-(\d\d)(?:[ T](\d\d):(\d\d)(?::(\d\d))?)?( *(?:UTC|Z))?", when)
if when.startswith("@") and re.fullmatch(r"-?\d+", when[1:]):
    ts = int(when[1:])
elif m_rel:
    delta = int(m_rel.group(2)) * units[m_rel.group(3)]
    ts = time.time() + (-delta if (m_rel.group(1) == "-") != bool(m_rel.group(4)) else delta)
elif m_abs:
    y, mo, d, hh, mm, ss, utc = m_abs.groups()
    tup = (int(y), int(mo), int(d), int(hh or 0), int(mm or 0), int(ss or 0), 0, 0, -1)
    ts = calendar.timegm(tup) if utc else time.mktime(tup)
else:
    sys.exit("tl_" + mode + ": unsupported time: " + when)
if mode == "date":
    fmt = rest[0] if rest else "+%s"
    if not fmt.startswith("+"):
        sys.exit("tl_date: the format must start with +")
    print(time.strftime(fmt[1:].replace("%s", str(int(ts))), time.gmtime(ts)))
else:
    for f in rest:
        if not os.path.lexists(f):
            open(f, "a").close()
        os.utime(f, (ts, ts))
TL_WHEN_PY
}

# tl_touch_d <when> <file...>: set the access and modification times, like GNU `touch -d` (see _tl_when).
tl_touch_d() { _tl_when touch "$@"; }

# tl_date <when> [+FORMAT]: print the time, like GNU `date -u -d <when> +FORMAT` (see _tl_when); UTC only.
tl_date() { _tl_when date "$@"; }

# tl_sed_i <sed args...> <file>: edit one file in place with GNU and BSD sed alike (BSD sed reads
# the word after a bare -i as a backup suffix).
tl_sed_i() {
  local file="${*: -1}"
  sed -i.tl-sed-bak "$@" && rm -f -- "$file.tl-sed-bak"
}

# tl_stat <format> <file>: GNU `stat -c <format>` for %a (octal mode), %Y (mtime), %s (size),
# %d (device) and %i (inode), on GNU and BSD userlands alike (BSD stat has no -c).
tl_stat() {
  python3 - "$1" "$2" <<'TL_STAT_PY'
import os, re, sys
st = os.stat(sys.argv[2])
vals = {"a": format(st.st_mode & 0o7777, "o"), "Y": str(int(st.st_mtime)), "s": str(st.st_size),
        "d": str(st.st_dev), "i": str(st.st_ino), "%": "%"}
print(re.sub(r"%(.)", lambda m: vals[m.group(1)], sys.argv[1]))
TL_STAT_PY
}

# tl_git_repo <dir>: initialise a git repo with one commit on branch feature/test.
tl_git_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test"
  git -C "$dir" config commit.gpgsign false
  : >"$dir/.gitkeep"
  git -C "$dir" add .gitkeep
  git -C "$dir" commit -q -m init
  git -C "$dir" checkout -q -b feature/test
}

tl_results() {
  echo
  echo "Results: ${TL_PASS} passed, ${TL_FAIL} failed"
  [[ "$TL_FAIL" -eq 0 ]]
}
