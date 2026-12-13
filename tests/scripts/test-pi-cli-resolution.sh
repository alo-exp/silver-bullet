#!/usr/bin/env bash
# scripts/lib/pi-cli.sh: CLI resolution only. SB pins no Pi provider or model:
# PI_PROVIDER / PI_MODEL are passed through only when the caller sets them.
# All CLIs are stubs in a sandboxed HOME.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

# Run a snippet in a fresh bash that sources the lib; prints "rc=N" after the output.
run_lib() {
  local lib="$1" snippet="$2"
  tl_run bash -c "source '$lib'; $snippet"
}
PI="$TL_REPO_ROOT/scripts/lib/pi-cli.sh"

mkdir -p "$TL_TMP/fake" "$TL_TMP/other"
printf '#!/bin/sh\nexit 0\n' >"$TL_TMP/fake/pi"; chmod +x "$TL_TMP/fake/pi"
printf '#!/bin/sh\nexit 0\n' >"$TL_TMP/other/notpi"; chmod +x "$TL_TMP/other/notpi"

# ---------------- pi-cli ----------------
# requested absolute path with basename pi
run_lib "$PI" "resolve_native_pi_cli_path '$TL_TMP/fake/pi'"
assert_eq "pi: requested abs path" "$TL_TMP/fake/pi" "$TL_OUT"
# requested via PI_BIN env
tl_run env PI_BIN="$TL_TMP/fake/pi" bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: PI_BIN env" "$TL_OUT" "$TL_TMP/fake/pi"
# requested name resolved through PATH
tl_run env PATH="$TL_TMP/fake:$PATH" bash -c "source '$PI'; resolve_native_pi_cli_path pi"
assert_eq "pi: requested name via PATH" "$TL_TMP/fake/pi" "$TL_OUT"
# requested file with wrong basename is rejected, falls through to ~/.local/bin/pi
mkdir -p "$HOME/.local/bin"
cp "$TL_TMP/fake/pi" "$HOME/.local/bin/pi"
run_lib "$PI" "resolve_native_pi_cli_path '$TL_TMP/other/notpi'"
assert_eq "pi: wrong basename falls back to ~/.local/bin" "$HOME/.local/bin/pi" "$TL_OUT"
rm -f "$HOME/.local/bin/pi"
# fallback to pi on PATH
tl_run env PATH="$TL_TMP/fake:$PATH" bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: PATH fallback" "$TL_TMP/fake/pi" "$TL_OUT"
# nothing available
NOPI="$(tl_path_without pi)"
tl_run env PATH="$NOPI" bash -c "source '$PI'; resolve_native_pi_cli_path '$TL_TMP/other/notpi'; echo rc=\$?"
assert_contains "pi: not found returns 1" "$TL_OUT" "rc=1"

# requested path that does not exist is used verbatim, rejected, and resolution falls through
tl_run env PATH="$TL_TMP/fake:$PATH" bash -c "source '$PI'; resolve_native_pi_cli_path '$TL_TMP/does-not-exist/pi'"
assert_eq "pi: nonexistent requested path falls through to PATH" "$TL_TMP/fake/pi" "$TL_OUT"

# SB_PI_CLI_SYSTEM_PATHS replaces the system candidate (/opt/homebrew/bin/pi by default), checked
# before ~/.local/bin/pi; empty means no system candidate, so a host install cannot leak into tests
mkdir -p "$TL_TMP/sys" "$HOME/.local/bin"
printf '#!/bin/sh\nexit 0\n' >"$TL_TMP/sys/pi"; chmod +x "$TL_TMP/sys/pi"
cp "$TL_TMP/fake/pi" "$HOME/.local/bin/pi"
tl_run env SB_PI_CLI_SYSTEM_PATHS="$TL_TMP/sys/pi" bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: system path override wins over ~/.local/bin" "$TL_TMP/sys/pi" "$TL_OUT"
tl_run env SB_PI_CLI_SYSTEM_PATHS="$TL_TMP/missing/pi:$TL_TMP/sys/pi" bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: system path list skips a missing entry" "$TL_TMP/sys/pi" "$TL_OUT"
tl_run env SB_PI_CLI_SYSTEM_PATHS="$TL_TMP/other/notpi" bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: system path with another basename is rejected" "$HOME/.local/bin/pi" "$TL_OUT"
tl_run env SB_PI_CLI_SYSTEM_PATHS= bash -c "source '$PI'; resolve_native_pi_cli_path"
assert_eq "pi: empty system path list falls to ~/.local/bin" "$HOME/.local/bin/pi" "$TL_OUT"
rm -f "$HOME/.local/bin/pi"
tl_run env SB_PI_CLI_SYSTEM_PATHS= PATH="$NOPI" bash -c "source '$PI'; resolve_native_pi_cli_path; echo rc=\$?"
assert_contains "pi: empty system path list and no pi returns 1" "$TL_OUT" "rc=1"

# No model pin remains: the lib defines no function that sets a provider or
# model, and resolution leaves caller values untouched.
run_lib "$PI" "compgen -A function | grep -c pin || true"
assert_eq "pi: model pin function removed" "0" "$TL_OUT"
run_lib "$PI" "declare -f resolve_native_pi_cli_path | grep -c PI_PROVIDER || true"
assert_eq "pi: resolver never mentions PI_PROVIDER" "0" "$TL_OUT"
run_lib "$PI" "declare -f resolve_native_pi_cli_path | grep -c PI_MODEL || true"
assert_eq "pi: resolver never mentions PI_MODEL" "0" "$TL_OUT"
# Each snippet sets or unsets PI_PROVIDER / PI_MODEL itself, so these cases never depend
# on the calling shell's environment. The dollar signs are escaped so the inner shell
# expands them. The lib must leave set values unchanged and must not invent defaults.
run_lib "$PI" "export PI_PROVIDER=testprov PI_MODEL=testmodel; resolve_native_pi_cli_path '$TL_TMP/fake/pi' >/dev/null; printf '[%s][%s]' \"\${PI_PROVIDER:-}\" \"\${PI_MODEL:-}\""
assert_eq "pi: resolution keeps the caller provider and model" "[testprov][testmodel]" "$TL_OUT"
run_lib "$PI" "unset PI_PROVIDER PI_MODEL; resolve_native_pi_cli_path '$TL_TMP/fake/pi' >/dev/null; printf '[%s][%s]' \"\${PI_PROVIDER:-}\" \"\${PI_MODEL:-}\""
assert_eq "pi: no provider or model default when unset" "[][]" "$TL_OUT"

tl_results
