# shellcheck shell=bash
# Helpers for the K-agents-live-2 coverage tests: staged copies of the smoke scripts.
# Source after tl_init.

# k2_stage_smoke_tree <dir>: staged repo for host-smoke-cell.sh / run-pre-release-host-smoke.sh.
# The scripts under test are byte-identical copies (so coverage maps to the repo files); every
# collaborator they launch is a stub that appends a line to $STUB_LOG.
k2_stage_smoke_tree() {
  local d="$1" f host
  mkdir -p "$d/scripts/lib" "$d/hooks/lib" "$d/tests/hooks" "$d/agents/claude" \
    "$d/host-bundles/codex" "$d/plugins/silver-bullet"
  cp "$TL_REPO_ROOT/scripts/lib/host-smoke-cell.sh" "$TL_REPO_ROOT/scripts/lib/pre-release-host-isolation.sh" \
    "$TL_REPO_ROOT/scripts/lib/agent-bundle-paths.sh" "$d/scripts/lib/"
  cp "$TL_REPO_ROOT/scripts/run-pre-release-host-smoke.sh" "$d/scripts/"
  cp "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh" "$d/hooks/lib/"
  # Cleanup hook: keep a copy of the smoke root so tests can inspect files the script removes on exit.
  cat >>"$d/scripts/lib/pre-release-host-isolation.sh" <<'EOS'

_sb_smoke_cleanup_orig_body_marker=1
sb_smoke_cleanup() {
  if [[ -n "${SMOKE_KEEP:-}" && -n "${SB_PRE_RELEASE_SMOKE_ROOT:-}" && -d "$SB_PRE_RELEASE_SMOKE_ROOT" ]]; then
    mkdir -p "$SMOKE_KEEP" && cp -a "$SB_PRE_RELEASE_SMOKE_ROOT/." "$SMOKE_KEEP/"
  fi
  local root
  if ((${#sb_smoke_roots[@]} > 0)); then
    for root in "${sb_smoke_roots[@]}"; do rm -rf "$root" 2>/dev/null || true; done
  fi
  [[ -n "${SB_PRE_RELEASE_SMOKE_ROOT:-}" && -d "$SB_PRE_RELEASE_SMOKE_ROOT" ]] && rm -rf "$SB_PRE_RELEASE_SMOKE_ROOT"
  unset SB_PRE_RELEASE_SMOKE_ROOT
}
EOS
  printf '{"name":"silver-bullet","version":"2.0.0"}\n' >"$d/package.json"
  for host in codex claude; do
    cat >"$d/scripts/install-$host.sh" <<EOS
#!/usr/bin/env bash
tree="\$(cd "\$(dirname "\$0")/.." && pwd)"
ver="\$(jq -r '.version // empty' "\$tree/package.json" 2>/dev/null || true)"
if [[ -n "\${STUB_VERSION_FROM_FILE:-}" && -f "\$STUB_VERSION_FROM_FILE" ]]; then
  ver="\$(jq -r '.version // empty' "\$STUB_VERSION_FROM_FILE" 2>/dev/null || true)"
fi
[[ -n "\$ver" ]] || ver="0.0.0"
echo "install $host repo=\${SB_PRE_RELEASE_REPO_ROOT:-} tree=\$tree home=\$HOME version=\$ver" >>"\${STUB_LOG:?}"
count_file="\$HOME/.sb-stub-install-count"
n="\$(cat "\$count_file" 2>/dev/null || echo 0)"; n="\$((n + 1))"; echo "\$n" >"\$count_file"
[[ -n "\${STUB_FAIL_INSTALL:-}" ]] && exit 1
[[ "\${STUB_FAIL_ON_CALL:-}" == "\$n" ]] && exit 1
if [[ -n "\${STUB_SKIP_INSTALL_WRITE_ON_CALL:-}" && "\${STUB_SKIP_INSTALL_WRITE_ON_CALL}" == "\$n" ]]; then
  exit 0
fi
case "$host" in
  codex) cache_root="\$HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet"; registry="\$HOME/.codex/plugins/installed_plugins.json"; plugin_id="silver-bullet@alo-labs-codex" ;;
  claude) cache_root="\$HOME/.claude/plugins/cache/alo-labs/silver-bullet"; registry="\$HOME/.claude/plugins/installed_plugins.json"; plugin_id="silver-bullet@alo-labs" ;;
esac
if [[ -n "\${STUB_STALE_BEFORE_INSTALL:-}" ]]; then
  mkdir -p "\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts"
  printf '#!/usr/bin/env bash\necho stale\n' >"\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts/silver-bullet"; chmod +x "\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts/silver-bullet"
  rm -rf "\$cache_root/current"; ln -s "\$STUB_STALE_BEFORE_INSTALL" "\$cache_root/current"
fi
install_ver="\$ver"
[[ -n "\${STUB_WRONG_VERSION:-}" ]] && install_ver="\$STUB_WRONG_VERSION"
mkdir -p "\$cache_root/\$install_ver/scripts"
printf '#!/usr/bin/env bash\necho %s\n' "\$install_ver" >"\$cache_root/\$install_ver/scripts/silver-bullet"; chmod +x "\$cache_root/\$install_ver/scripts/silver-bullet"
if [[ "\${STUB_PAYLOAD_MODE:-full}" != "bare" ]]; then
  rm -rf "\$cache_root/current"; ln -s "\$install_ver" "\$cache_root/current"
  mkdir -p "\$(dirname "\$registry")"
  if [[ "$host" == "codex" ]]; then
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "\$plugin_id" '{version:2,plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$registry"
  else
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "\$plugin_id" '{plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$registry"
  fi
fi
if [[ "\${STUB_CLOBBER_CONFIG:-}" == "1" ]]; then
  if [[ "$host" == "codex" ]]; then
    mkdir -p "\$HOME/.codex"; printf '[model]\nname = "installer"\n' >"\$HOME/.codex/config.toml"
  else
    mkdir -p "\$HOME/.claude"; printf '{"installerOnly":true}\n' >"\$HOME/.claude/settings.json"
  fi
fi
if [[ "\${STUB_CLOBBER_ON_CALL:-}" == "\$n" ]]; then
  if [[ "$host" == "codex" ]]; then
    mkdir -p "\$HOME/.codex"; printf '[model]\nname = "installer"\n' >"\$HOME/.codex/config.toml"
  else
    mkdir -p "\$HOME/.claude"; printf '{"installerOnly":true}\n' >"\$HOME/.claude/settings.json"
  fi
fi
if [[ "\$n" == 1 ]]; then echo "\$ver" >"\$HOME/.sb-stub-prior-version"; fi
if [[ "\${STUB_KEEP_STALE_CURRENT:-}" == "1" && "\$n" -gt 1 && -f "\$HOME/.sb-stub-prior-version" ]]; then
  rm -rf "\$cache_root/current"; ln -s "\$(cat "\$HOME/.sb-stub-prior-version")" "\$cache_root/current"
  rm -f "\$registry"
fi
if [[ "\${STUB_SAME_PATH_AS_PRIOR:-}" == "1" && "\$n" -gt 1 && -f "\$HOME/.sb-stub-prior-version" ]]; then
  prior="\$(cat "\$HOME/.sb-stub-prior-version")"
  rm -rf "\$cache_root/\$install_ver"; ln -s "\$prior" "\$cache_root/\$install_ver"
  mkdir -p "\$(dirname "\$registry")"
  if [[ "$host" == "codex" ]]; then
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "\$plugin_id" '{version:2,plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$registry"
  else
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "\$plugin_id" '{plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$registry"
  fi
fi
if [[ "\${STUB_REMOVE_PAYLOAD_ON_CALL:-}" == "\$n" ]]; then
  rm -rf "\$cache_root"; rm -f "\$registry"
fi

exit 0
EOS
    chmod +x "$d/scripts/install-$host.sh"
  done
  k2_stub_script "$d/scripts/sb-diagnostics.sh" 'diagnostics runtime=${SILVER_BULLET_RUNTIME:-} smoke=${SB_DIAG_SMOKE:-}' STUB_FAIL_DIAG
  k2_stub_script "$d/scripts/claims-audit.sh" 'claims rtk=${RTK_DISABLED:-}' STUB_FAIL_CLAIMS
  for f in validate-host-agnostic-core validate-host-install-surface validate-host-skill-surface; do
    k2_stub_script "$d/scripts/$f.sh" "$f args=\$*" "STUB_FAIL_${f//-/_}"
  done
  f=test-runtime-paths
    k2_stub_script "$d/tests/hooks/$f.sh" "$f" "STUB_FAIL_${f//-/_}"
  # invoke-skill adapter: prints a recognizable skill banner unless told otherwise
  cat >"$d/scripts/silver-bullet" <<'EOS'
#!/usr/bin/env bash
echo "adapter $* roots=${SILVER_BULLET_SKILL_ROOTS:-} plugin=${SB_PLUGIN_ROOT:-}" >>"${STUB_LOG:?}"; echo "adapter-env home=$HOME state=${SB_RUNTIME_STATE_DIR:-}" >>"${STUB_LOG:?}"
case "${STUB_ADAPTER_MODE:-ok}" in
  ok) echo "BEGIN SKILL silver-verify" ;;
  fail) echo "adapter failed"; exit 1 ;;
  *) echo "no skill here" ;;
esac
EOS
  chmod +x "$d/scripts/silver-bullet"
}

# k2_stub_script <path> <log text> <fail-env-var>: stub that logs and optionally fails.
k2_stub_script() {
  local path="$1" text="$2" failvar="$3"
  cat >"$path" <<EOS
#!/usr/bin/env bash
echo "$text" >>"\${STUB_LOG:?}"
[[ -n "\${$failvar:-}" ]] && exit 1
exit 0
EOS
  chmod +x "$path"
}

# k2_assert_no_stray_processes <tag>: fail when any process started under the unique sleep tag remains.
k2_assert_no_stray_processes() {
  local tag="$1" n
  n="$(ps -eo args 2>/dev/null | grep -c "[s]leep $tag" || true)"
  assert_eq "no stray background processes ($tag)" 0 "$n"
}

# k2_stage_agent_lib <dir>: staged scripts/lib with the agent libraries and a stub
# pi-zero-byte-guard.py (plan "rc[:bytes]" per call in GUARD_PLAN; GUARD_OUT is echoed).
k2_stage_agent_lib() {
  local d="$1" f
  mkdir -p "$d/scripts/lib"
  for f in agent-host-exec.sh agent-mode.sh agent-delegate-common.sh agent-pi-quota-retry.sh codex-cli.sh opencode-cli.sh \
    multi-ai-opencode-worker.sh pi-cli.sh; do
    cp "$TL_REPO_ROOT/scripts/lib/$f" "$d/scripts/lib/"
  done
  cp "$TL_REPO_ROOT/scripts/lib/agent_redact.py" "$TL_REPO_ROOT/scripts/lib/agent_fifo.py" "$d/scripts/lib/"
  cat >"$d/scripts/lib/pi-zero-byte-guard.py" <<'PY'
import os, sys
a = sys.argv[1:]
plan = os.environ.get("GUARD_PLAN", "0").split(",")
cnt = os.environ.get("GUARD_COUNTER", "/dev/null")
try:
    n = int(open(cnt).read() or 0)
except Exception:
    n = 0
if cnt != "/dev/null":
    open(cnt, "w").write(str(n + 1))
ent = plan[min(n, len(plan) - 1)].split(":")
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write("GUARD idle=%s hard=%s expect=%s min=%s cwd=%s argv=%s\n" % (a[0], a[1], a[2], a[3], os.getcwd(), " ".join(a[4:])))
if "--continue" in a[4:]:
    import subprocess
    sys.exit(subprocess.call(a[4:]))
if os.environ.get("GUARD_OUT"):
    print(os.environ["GUARD_OUT"])
if len(ent) > 1 and ent[1]:
    open(a[2], "w").write("x" * int(ent[1]))
sys.exit(int(ent[0]))
PY
}

# k2_stage_e2e_tree <dir> <script-basename>: staged repo for the minimal-intent / tri-criteria e2e
# harnesses. The script is a byte-identical copy; libraries it sources are stubs that log calls to
# $STUB_LOG and answer scorer queries from env (SCORE_<OUTCOME with - as _>).
k2_stage_e2e_tree() {
  local d="$1" script="$2"
  mkdir -p "$d/scripts/lib" "$d/hooks/lib" "$d/tests/scripts"
  cp "$TL_REPO_ROOT/scripts/$script" "$d/scripts/"
  cat >"$d/scripts/lib/enterprise-e2e-row-pass-registry.sh" <<'EOS'
enterprise_e2e_install_fingerprint() { echo "fp-stub-123"; }
EOS
  cat >"$d/scripts/lib/enterprise-e2e-outcome-assessment.sh" <<'EOS'
enterprise_e2e_outcome_score_criterion() {
  echo "SCORE $*" >>"${STUB_LOG:-/dev/null}"
  local var="SCORE_${1//-/_}" failvar="SCOREFAIL_${1//-/_}"
  [[ -z "${!failvar:-}" ]] || return 1
  if [[ -n "${!var+x}" ]]; then printf '%s' "${!var}"; else printf 'pass|stub ok'; fi
}
enterprise_e2e_outcome_composition_log_path() { printf '%s/.planning/orchestrator-composition-log.jsonl' "$1"; }
enterprise_e2e_outcome_count_distinct_workflow_ids() { printf '%s' "${STUB_WF_COUNT-3}"; }
EOS
  : >"$d/hooks/lib/orchestrator-directive.sh"; : >"$d/hooks/lib/orchestrator-scheduler.sh"; : >"$d/hooks/lib/orchestrator-state.sh"
}
