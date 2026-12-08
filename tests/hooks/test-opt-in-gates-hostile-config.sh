#!/usr/bin/env bash
# End-to-end checks that a hostile committed .silver-bullet.json cannot make the opt-in tool
# gate (Alumnium) opt the user in or act outside its project (R5-04 consent, R5-15 project
# discovery). The state-path, version and health_url cases (R5-01..R5-03) belonged to the
# Graphify, agentmemory, LeanCTX, RTK and Context Mode gates, removed in 0.55.0.
set -euo pipefail
# shellcheck source=../lib/consent-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/consent-helpers.sh"
sb_test_consent_grant_all
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
unset SB_AGENT_CERT_RUN SB_KAY_HOOK_BRIDGE_INVOKED
source "$TL_REPO_ROOT/tests/lib/c-toolgates-1-helpers.sh"
gh_init_project
mkdir -p "$TL_TMP/outside"
STATE="$SB_RUNTIME_STATE_DIR"
cfg() { jq -n "{config_version:\"1\", sb_initiated:true, recommended_tools:${1}}" >"$GH_CFG"; }


echo "=== R5-04: a committed recommendation is not consent ==="
cfg '{"alumnium":{"enabled_by_user":true}}'
gh_run hooks/alumnium-gate.sh "$(gh_edit_input "$GH_PROJ/e2e/login.spec.ts")" XDG_CONFIG_HOME="$TL_TMP/no-consent"
assert_gate_allows "alumnium-gate: a recommendation without user consent never blocks"
gh_run hooks/alumnium-gate.sh "$(gh_edit_input "$GH_PROJ/e2e/login.spec.ts")"
assert_gate_denies "alumnium-gate: with the user's consent the same project is enforced" ""
# A store that holds consent for a different tool and a different project passes the cheap
# pre-check, so the gate reaches the real per-tool, per-project decision.
OTHER_STORE="$(mktemp -d "$TL_TMP/other-store.XXXXXX")"
XDG_CONFIG_HOME="$OTHER_STORE" sb_consent_set granted alumnium enforce "$TL_TMP/outside" test >/dev/null
XDG_CONFIG_HOME="$OTHER_STORE" sb_consent_set granted search_cli enforce machine test >/dev/null
gh_run hooks/alumnium-gate.sh "$(gh_edit_input "$GH_PROJ/e2e/login.spec.ts")" XDG_CONFIG_HOME="$OTHER_STORE"
assert_gate_allows "alumnium-gate: consent recorded for another project or tool never enforces this one"

echo "=== ordinary test, build and inspection commands are never gated (honest variants) ==="
for c in 'pytest -q' 'make test' 'cargo build' 'go test ./...' 'npm test' './gradlew test' 'docker ps' 'kubectl get pods' 'terraform plan' 'python3 manage.py check' 'make test > /dev/null 2>&1'; do
  gh_run hooks/alumnium-gate.sh "$(gh_bash_input "$c")"
  assert_gate_allows "alumnium-gate: $c"
done

echo "=== R5-15: another session's cached project root never activates a gate ==="
printf '%s\n' "$GH_PROJ" >"$STATE/project-root"
GH_CWD="$TL_TMP/outside" GH_PROJECT_ROOT="" gh_run hooks/alumnium-gate.sh "$(gh_edit_input "$TL_TMP/outside/e2e/login.spec.ts")"
assert_gate_allows "a cached project root does not impose that project's gate on a directory outside it"

echo "=== a shell call without a command is never blocked ==="
gh_run hooks/alumnium-gate.sh "$(gh_bash_input "")"
assert_gate_allows "alumnium-gate: a shell call without a command"

tl_results
