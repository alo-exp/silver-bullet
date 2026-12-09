#!/usr/bin/env bash
# sb-doctor.sh D23, the Optimax context-stack check: installed and verified is PASS, missing, below
# the floor or failing verification is WARN with the exact command to run, an unsupported or
# undeterminable host is INFO, and --fix only ever prints commands. Fake host CLI and stack.py.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
source "$(dirname "${BASH_SOURCE[0]}")/../lib/h-recommended-helpers.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/h-doctor-stage.sh"
cd "$TL_TMP"
unset SB_DOCTOR_FIX SB_DOCTOR_FIX_SCOPE SB_DOCTOR_DEEP SB_DOCTOR_DRY_RUN SB_DOCTOR_FORMAT SB_DOCTOR_RECONCILER SB_DOCTOR_ASSUME_YES SB_DOCTOR_STUB_HOST_INSTALL CI SB_OPTIMAX_SKIP_INSTALL
hd_stage

HOSTLOG="$TL_TMP/host.log"
PLUG="$TL_TMP/plugin/optimax/0.7.5"
mkdir -p "$PLUG/skills/context-stack/scripts"
cat >"$PLUG/skills/context-stack/scripts/stack.py" <<'PY'
import json, os, sys
with open(os.environ["STACK_LOG"], "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\n")
mode = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "mode.json")))
print(mode.get("stdout", ""))
sys.exit(mode.get("rc", 0))
PY
stack_mode() { printf '%s\n' "$1" >"$PLUG/skills/context-stack/scripts/mode.json"; }
tl_stub claude 'printf "%s\n" "$*" >>"$FAKE_LOG"; if [[ "$1 $2" == "plugin list" ]]; then cat "$FAKE_LIST_FILE"; fi; exit 0'
tl_stub codex 'printf "%s\n" "$*" >>"$FAKE_LOG"; if [[ "$1 $2" == "plugin list" ]]; then cat "$FAKE_LIST_FILE"; fi; exit 0'
mklist() { printf '%s\n' "$2" >"$TL_TMP/list-$1.json"; }
mklist installed '[{"id":"optimax@alo-labs","version":"0.7.5","enabled":true,"installPath":"'"$PLUG"'"}]'
mklist old '[{"id":"optimax@alo-labs","version":"0.7.4","enabled":true,"installPath":"'"$PLUG"'"}]'
mklist none '[]'
mklist codexnone '{"installed":[]}'
mklist codex '{"installed":[{"pluginId":"optimax@alo-labs-codex","name":"optimax","marketplaceName":"alo-labs-codex","version":"0.7.5","installed":true,"enabled":true}]}'
link_codex_cache() {  # the codex host lists no install path: the adapter derives the plugin cache directory
  mkdir -p "$HOME/.codex/plugins/cache/alo-labs-codex/optimax"
  ln -sfn "$PLUG" "$HOME/.codex/plugins/cache/alo-labs-codex/optimax/0.7.5"
}
STACKLOG="$TL_TMP/stack.log"

# run <list name> [VAR=val ...] -- doctor args...
run() {
  local list="$1"; shift
  : >"$HOSTLOG"; : >"$STACKLOG"
  hd_run SILVER_BULLET_RUNTIME="${RT:-claude}" SB_CLAUDE_BIN="$TL_BIN/claude" SB_CODEX_BIN="$TL_BIN/codex" \
    FAKE_LOG="$HOSTLOG" STACK_LOG="$STACKLOG" FAKE_LIST_FILE="$TL_TMP/list-$list.json" "$@"
}

hd_happy claude
RT=claude

stack_mode '{"rc":0,"stdout":"{\"ok\":true}"}'
run installed -- "$HD_PROJ"
assert_eq "installed and verified exits 0" 0 "$TL_STATUS"
assert_contains "installed + verify ok is PASS" "$TL_OUT" "PASS: D23 — Optimax 0.7.5 installed (minimum 0.7.5); context stack verify ok"
assert_contains "the summary counts the new pass" "$TL_OUT" "22 PASS, 1 WARN, 0 FAIL"
assert_eq "verify ran read-only" "--platform claude verify --json" "$(cat "$STACKLOG")"

run none -- "$HD_PROJ"
assert_eq "missing Optimax does not fail the doctor" 0 "$TL_STATUS"
assert_contains "missing is WARN" "$TL_OUT" "WARN: D23 — Optimax is not installed"
assert_contains "missing names the install command" "$TL_OUT" "claude plugin marketplace add alo-labs/agent-plugins && claude plugin install optimax@alo-labs"
assert_contains "missing names the stack skill" "$TL_OUT" "/optimax:context-stack"
assert_contains "the summary counts the warning" "$TL_OUT" "21 PASS, 2 WARN, 0 FAIL"
assert_eq "a missing Optimax is never verified" "" "$(cat "$STACKLOG")"

run old -- "$HD_PROJ"
assert_contains "below the floor is WARN" "$TL_OUT" "WARN: D23 — Optimax 0.7.4 is older than the minimum 0.7.5"
assert_contains "below the floor names the update command" "$TL_OUT" "claude plugin marketplace update alo-labs && claude plugin update optimax@alo-labs"

stack_mode '{"rc":1,"stdout":"{\"ok\":false,\"checks\":[{\"name\":\"mcp-leanctx\",\"status\":\"fail\"}]}"}'
run installed -- "$HD_PROJ"
assert_eq "a failing stack does not fail the doctor" 0 "$TL_STATUS"
assert_contains "verify failure is WARN" "$TL_OUT" "WARN: D23 — Optimax 0.7.5 installed, but the context stack verify failed (mcp-leanctx)"
assert_contains "verify failure names the stack skill" "$TL_OUT" "/optimax:context-stack"
stack_mode '{"rc":2,"stdout":""}'
run installed -- "$HD_PROJ"
assert_contains "an unverifiable stack is WARN" "$TL_OUT" "WARN: D23 — Optimax 0.7.5 installed, but the context stack could not be verified"

# unknown: the host CLI cannot be asked
: >"$HOSTLOG"
hd_run SILVER_BULLET_RUNTIME=claude SB_CLAUDE_BIN="$TL_TMP/no-such-claude" -- "$HD_PROJ"
assert_contains "an unknown state is INFO" "$TL_OUT" "INFO: D23 — Optimax state unknown"
assert_contains "INFO is not counted as a pass or a warning" "$TL_OUT" "21 PASS, 1 WARN, 0 FAIL"

# unsupported host
RT=opencode
run none -- "$HD_PROJ"
assert_contains "an unsupported host is INFO" "$TL_OUT" "INFO: D23 — Optimax is available only on the claude and codex hosts (host: opencode)"
assert_eq "an unsupported host calls no host CLI" "" "$(cat "$HOSTLOG")"
RT=claude

# codex
hd_happy codex
link_codex_cache
RT=codex
stack_mode '{"rc":0,"stdout":"{}"}'
run codex -- "$HD_PROJ"
assert_contains "codex installed + verified is PASS" "$TL_OUT" "PASS: D23 — Optimax 0.7.5 installed (minimum 0.7.5); context stack verify ok"
assert_eq "codex verify is platform-scoped" "--platform codex verify --json" "$(cat "$STACKLOG")"
run codexnone -- "$HD_PROJ"
assert_contains "codex missing names the codex install command" "$TL_OUT" "codex plugin marketplace add alo-labs/agent-plugins && codex plugin add optimax@alo-labs-codex"
assert_contains "codex names its stack skill" "$TL_OUT" '$context-stack'
RT=claude
hd_happy claude

# --fix never installs or runs a mutating stack command
run none SB_DOCTOR_FIX=1 -- "$HD_PROJ"
assert_contains "--fix still reports the warning" "$TL_OUT" "WARN: D23 — Optimax is not installed"
assert_not_contains "--fix does not install Optimax" "$(cat "$HOSTLOG")" "plugin install"
assert_not_contains "--fix does not touch the marketplace" "$(cat "$HOSTLOG")" "marketplace"
run installed SB_DOCTOR_FIX=1 -- --fix "$HD_PROJ"
assert_not_contains "--fix never runs a mutating stack command" "$(cat "$STACKLOG")" "install"
assert_not_contains "--fix never passes --yes" "$(cat "$STACKLOG")" "--yes"

# json output carries the line
run installed SB_DOCTOR_FORMAT=json -- "$HD_PROJ"
assert_contains "json lines include D23" "$(jq -r '.lines | join("\n")' <<<"$TL_OUT")" "D23 — Optimax"

# an Optimax problem never aborts the doctor: unreadable host output and a crashing probe are unknown
mklist deep "$(printf '[%.0s' $(seq 1 20000))"
run deep -- "$HD_PROJ"
assert_eq "deeply nested host output does not fail the doctor" 0 "$TL_STATUS"
assert_contains "deeply nested host output is INFO unknown" "$TL_OUT" "INFO: D23 — Optimax state unknown"
assert_contains "the doctor still prints its summary" "$TL_OUT" "0 FAIL"
# the staged probe is a link to the repo's file: replace the link, never write through it
rm -f "$HD_ST/scripts/lib/optimax_probe.py"
printf 'raise SystemExit("probe crashed")\n' >"$HD_ST/scripts/lib/optimax_probe.py"
run installed -- "$HD_PROJ"
assert_eq "a crashing probe does not fail the doctor" 0 "$TL_STATUS"
assert_contains "a crashing probe is INFO unknown" "$TL_OUT" "INFO: D23 — Optimax state unknown"
assert_contains "the doctor still prints its summary after a probe crash" "$TL_OUT" "0 FAIL"
assert_eq "the crashing probe never reached the repo's probe" 0 \
  "$(grep -c 'probe crashed' "$TL_REPO_ROOT/scripts/lib/optimax_probe.py" || true)"
ln -sf "$TL_REPO_ROOT/scripts/lib/optimax_probe.py" "$HD_ST/scripts/lib/optimax_probe.py"

# adapter missing from the install
rm -f "$HD_ST/scripts/lib/optimax.sh"
run installed -- "$HD_PROJ"
assert_contains "a missing adapter is a WARN, not a failure" "$TL_OUT" "WARN: D23 — Optimax adapter scripts/lib/optimax.sh not found; skipped"
assert_eq "a missing adapter does not fail the doctor" 0 "$TL_STATUS"

tl_results
