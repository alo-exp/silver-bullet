#!/usr/bin/env bash
# completion-audit: TIER 2 final delivery gate

# ca_marker_commit_ok FILE ROOT RELEASE_SHA: the live-matrix marker FILE was earned on the tree being
# released (R14-16). Its `commit=` line must be a full sha (missing or malformed fails closed) that exists
# in this checkout (status 2 when it does not: a shallow clone or a commit from another history), and every
# path that differs between that commit and RELEASE_SHA must be allowed by release-surface-allowlist.txt:
# a prose file (any text change) or a JSON file that is deeply equal on both sides once ONLY the listed
# version/ref/sha fields are deleted. The diff is `--raw -z --no-renames`, so a rename is a delete plus an add,
# and a symlink, type change or mode change on any path rejects. No ancestry is required (a squash or rebase
# merge with an identical tree is fine). It binds the marker to a TREE; it does not prove a matrix ran.
ca_marker_commit_ok() {
  local file="$1" root="$2" release_sha="$3" commit raw meta path rc=0
  local allowlist
  allowlist="$(dirname "${BASH_SOURCE[0]}")/../../../scripts/lib/release-surface-allowlist.txt"
  commit="$(grep -m1 -E '^commit=' "$file" 2>/dev/null | cut -d= -f2-)"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ "$commit" == "$release_sha" ]] && return 0
  git -C "$root" cat-file -e "${commit}^{commit}" 2>/dev/null || return 2
  raw="$(mktemp "${TMPDIR:-/tmp}/sb-surface-diff.XXXXXX")" || return 1
  if ! git -C "$root" -c core.quotepath=off diff --raw -z --no-renames --no-ext-diff --no-textconv \
       "$commit" "$release_sha" >"$raw" 2>/dev/null; then
    rm -f -- "$raw"
    return 1
  fi
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    ca_surface_change_ok "$root" "$commit" "$release_sha" "$meta" "$path" "$allowlist" || rc=1
    [[ "$rc" -eq 0 ]] || break
  done <"$raw"
  rm -f -- "$raw"
  return "$rc"
}

# ca_surface_change_ok ROOT COMMIT RELEASE META PATH ALLOWLIST: one raw diff entry
# (":<old mode> <new mode> <old sha> <new sha> <status>") against the allowlist.
ca_surface_change_ok() {
  local root="$1" commit="$2" release="$3" meta="$4" path="$5" allowlist="$6"
  local omode nmode status kind pattern jqpaths line
  read -r omode nmode _ _ status <<<"${meta#:}"
  # Symlinks, submodules and mode/type changes are never release surface.
  [[ "$omode" == "$nmode" || "$omode" == 000000 || "$nmode" == 000000 ]] || return 1
  [[ "$status" != T && "$omode" != 120000 && "$nmode" != 120000 && "$omode" != 160000 && "$nmode" != 160000 ]] || return 1
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    kind="${line%% *}"
    line="${line#* }"
    pattern="${line%% *}"
    jqpaths="${line#"$pattern"}"
    case "$kind" in
      prose)
        # shellcheck disable=SC2254  # the allowlist entry is a glob pattern by design
        case "$path" in $pattern) return 0 ;; esac
        ;;
      json)
        if [[ "$path" == "$pattern" ]]; then
          [[ "$status" == M ]] || return 1
          ca_json_equal_modulo "$root" "$commit" "$release" "$path" "$jqpaths"
          return
        fi
        ;;
    esac
  done <"$allowlist"
  return 1
}

# ca_json_equal_modulo ROOT COMMIT RELEASE PATH JQPATHS: PATH is deeply equal at both commits after deleting
# only the listed jq paths (comma separated). Unparseable JSON on either side is not equal.
ca_json_equal_modulo() {
  local root="$1" commit="$2" release="$3" path="$4" jqpaths="$5" old new
  old="$(git -C "$root" show "${commit}:${path}" 2>/dev/null | jq -S "del(${jqpaths})" 2>/dev/null)" || return 1
  new="$(git -C "$root" show "${release}:${path}" 2>/dev/null | jq -S "del(${jqpaths})" 2>/dev/null)" || return 1
  [[ -n "$old" && "$old" == "$new" ]]
}

# ca_release_commit_sha ROOT: the commit `gh release create` will release, resolved the way gh does:
# an existing tag wins (--target is ignored for it), else --target (the remote branch, then a local ref),
# else the remote default branch, else HEAD. The tag and target are read by release_scope.py (SB_SA_JSON
# .release: `gh release create TAG --target X`, `gh api .../releases -f tag_name=TAG -f target_commitish=X` in
# every flag spelling, or the MCP create_release payload); it also says when they cannot be read with certainty
# (several releases in one command, another tool or repository, a repeated or computed value): the reason is left
# on stdout. Called as the condition of an `if`, so a failing helper makes the gate deny instead of tripping
# the ERR trap. Prints the sha; status 1 when the release cannot be read (the reason is printed instead of a sha)
# or --target names nothing that resolves (nothing is printed) (R13-08, R1-19).
ca_release_commit_sha() {
  local root="$1" parsed ok="" reason="" tag="" target="" sha="" ref
  parsed="$(printf '%s' "${SB_SA_JSON:-}" | jq -rR 'try (fromjson | (.release // {}) | [(.ok // false | tostring), (.reason // ""), (.tag // ""), (.target // "")] | join("\u001f")) catch ""' 2>/dev/null)"
  IFS=$'\037' read -r ok reason tag target <<<"$parsed"
  if [[ "$ok" != "true" ]]; then
    printf '%s' "${reason:-the release command could not be read}"
    return 1
  fi
  if [[ -n "$tag" ]]; then
    sha="$(git -C "$root" rev-parse -q --verify "refs/tags/${tag}^{commit}" 2>/dev/null || true)"
  fi
  if [[ -z "$sha" && -n "$target" ]]; then
    for ref in "refs/remotes/origin/${target}" "$target" "refs/tags/${target}"; do
      sha="$(git -C "$root" rev-parse -q --verify "${ref}^{commit}" 2>/dev/null || true)"
      [[ -n "$sha" ]] && break
    done
    [[ -n "$sha" ]] || return 1
  fi
  if [[ -z "$sha" ]]; then
    sha="$(git -C "$root" rev-parse -q --verify "refs/remotes/origin/HEAD^{commit}" 2>/dev/null || true)"
  fi
  [[ -n "$sha" ]] || sha="$(git -C "$root" rev-parse HEAD 2>/dev/null || true)"
  printf '%s' "$sha"
}

ca_run_deploy_tier_gate() {
project_root="$SB_IV_ROOT"
# Final delivery stands on the verified contract: any drift of a gate-relevant file, or a project that is
# unbaselined or untrusted, stops it (the planning tier is already strict in those cases).
if sb_integrity_contract_drift; then
  emit_block "$(sb_integrity_drift_message "$SB_IV_ROOT")"
  exit 0
fi
# the plugin's own scripts (validators, RC predicate) live next to hooks/: hooks/lib/.. /..
# shellcheck disable=SC2154  # _lib_dir is set by completion-audit.sh
_ca_plugin_root="$(cd "${_lib_dir}/../.." && pwd)"
# shellcheck disable=SC2154  # _lib_dir is set by completion-audit.sh
# The enterprise policy binds its approval marker to the project root, so it is handed the root's config path;
# the drift check above proved that file equals the record (any drift stopped delivery).
_ca_policy_cfg="$SB_IV_ROOT/.silver-bullet.json"
if [[ -f "${_lib_dir}/enterprise-policy.sh" && -f "$_ca_policy_cfg" ]]; then
  # shellcheck source=lib/enterprise-policy.sh
  source "${_lib_dir}/enterprise-policy.sh"
  if sb_enterprise_policy_delivery_blocked "$_ca_policy_cfg" "${cmd_first_line:-$cmd}"; then
    emit_block "$(sb_enterprise_policy_delivery_block_message "$_ca_policy_cfg")"
    exit 0
  fi
fi
run_enforcement_tier_delivery_gate
run_workflow_strict_gate "$project_root"
run_doc_scheme_delivery_gate "$project_root"
run_evidence_schema_delivery_gate "$project_root"
run_artifact_substance_delivery_gate "$project_root"

release_live_matrix_file="${SB_RUNTIME_STATE_DIR}/release-live-matrix"
e2e_live_matrix_file="${SB_RUNTIME_STATE_DIR}/e2e-live-matrix"
inline_e2e_matrix_file="${SB_RUNTIME_STATE_DIR}/inline-e2e-matrix"
if grep -qE '\bgh release create\b' <<<"$cmd_first_line"; then
  if ! release_commit_sha="$(ca_release_commit_sha "$project_root")"; then
    if [[ -n "$release_commit_sha" ]]; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — cannot determine release commit: %s\n\nCreate one release per command with gh release create TAG --target <branch|sha>, or gh api repos/{owner}/{repo}/releases -f tag_name=TAG -f target_commitish=<sha> (literal values, no --input body), in this repository. Then retry.' "$release_commit_sha")"
    else
      emit_block "$(printf '🛑 RELEASE BLOCKED — the release target named in the command does not resolve to a commit in this checkout (cannot determine release commit).\n\nFetch it (git fetch origin) or name an existing branch, tag or commit with --target; for gh api use a literal -f target_commitish=<sha>, one releases call and no --input body. Then retry.' )"
    fi
    exit 0
  fi
  if [[ -z "$release_commit_sha" ]]; then
    emit_block "$(printf '🛑 RELEASE BLOCKED — Unable to determine the current HEAD commit for this release session.\n\nRe-run the release flow from a valid git checkout after CI finishes.' )"
    exit 0
  fi
  # shellcheck disable=SC2154  # set by completion-audit.sh from .silver-bullet.json
  if [[ "$release_require_plugin_runtime_matrix" == "true" || "${SB_REQUIRE_PLUGIN_RELEASE_MATRIX:-0}" == "1" ]]; then
    release_matrix_value=""
    e2e_matrix_value=""
    inline_matrix_value=""
    if [[ -f "$release_live_matrix_file" && ! -L "$release_live_matrix_file" ]]; then
      release_matrix_value=$(grep -E '^matrix=' "$release_live_matrix_file" 2>/dev/null || true)
    fi
    if [[ -f "$e2e_live_matrix_file" && ! -L "$e2e_live_matrix_file" ]]; then
      e2e_matrix_value=$(grep -E '^matrix=' "$e2e_live_matrix_file" 2>/dev/null || true)
    fi
    if [[ -f "$inline_e2e_matrix_file" && ! -L "$inline_e2e_matrix_file" ]]; then
      inline_matrix_value=$(grep -E '^matrix=' "$inline_e2e_matrix_file" 2>/dev/null || true)
    fi

    # The inline marker is written by the enterprise-grade-test-app journey or by the Claude supervised
    # enterprise matrix (full 22-row pass); either way it must carry the commit it was earned at.
    inline_commit_ok=false
    inline_commit_missing=false
    if ca_marker_commit_ok "$inline_e2e_matrix_file" "$project_root" "$release_commit_sha"; then
      inline_commit_ok=true
    elif [[ $? -eq 2 ]]; then
      inline_commit_missing=true
    fi
    if [[ "$inline_commit_ok" == true && "$release_matrix_value" == 'matrix=full-claude-codex' && "$e2e_matrix_value" == 'matrix=full-claude-codex' && "$inline_matrix_value" == 'matrix=inline-full-surface' ]]; then
      :
    elif [[ "$inline_commit_ok" == true && "$release_matrix_value" == 'matrix=claude-only' && "$e2e_matrix_value" == 'matrix=claude-only' && "$inline_matrix_value" == 'matrix=inline-full-surface' ]]; then
      :
    elif [[ "$inline_commit_ok" == true && "$release_matrix_value" == 'matrix=codex-only' && "$e2e_matrix_value" == 'matrix=codex-only' && "$inline_matrix_value" == 'matrix=inline-full-surface' ]]; then
      :
    else
      inline_missing_note=""
      if [[ "$inline_commit_missing" == true ]]; then
        inline_missing_note=" The marker commit is not in this checkout (shallow clone or another history): fetch full history (git fetch --unshallow) and retry."
      fi
      emit_block "$(printf '🛑 RELEASE BLOCKED — The plugin-runtime release matrix has not completed for this release session.\n\nThis gate is enabled for SB plugin releases. Run bash scripts/run-release-live-matrix.sh and tests/e2e-live/run-e2e-live-tests.sh in the standard Claude direct-OAuth configuration (or Kay/OpenCode Go/DeepSeek V4 Flash low when isolated Codex-compatible runs are required), and record matrix=inline-full-surface in the host runtime inline-e2e-matrix by completing the enterprise-grade-test-app journey: the Claude supervised enterprise-e2e-matrix (all 22 rows, per .planning/enterprise-e2e/CLAUDE-TUI-PROTOCOL.md) or the inline journey (tests/e2e-live/run-e2e-live-tests.sh with SB_E2E_LIVE_INCLUDE_LEGACY_JOURNEY=1). The inline marker must carry commit= naming the commit the matrix ran on: the released commit, or a commit whose tree differs only in release-surface files (scripts/lib/release-surface-allowlist.txt: version bumps, manifests, changelog); a marker without it, or from a tree with other changes, is rejected. Note: this check binds the marker to a tree (the commit exists and the diff stays within the allowlist); it does not prove that a matrix ran. Then retry. A full Claude/Codex matrix is still accepted when explicitly run, but it is no longer required for the release gate.%s' "$inline_missing_note")"
      exit 0
    fi
  fi

  # shellcheck disable=SC2154  # set by completion-audit.sh from .silver-bullet.json
  if [[ "$release_require_pre_release_quality_gate" == "true" || "${SB_REQUIRE_PRE_RELEASE_QUALITY_GATE:-0}" == "1" ]]; then
    quality_gate_ready=false
    # shellcheck disable=SC2154  # set by completion-audit.sh
    if [[ -f "$quality_gate_state_file" && ! -L "$quality_gate_state_file" ]]; then
      quality_gate_ready=true
      for marker in \
        adversarial-review-clean \
        sentinel-skills-clean \
        quality-gate-stage-3 \
        full-test-suite-rerun; do
        if ! grep -Fqx -- "$marker" "$quality_gate_state_file" 2>/dev/null; then
          quality_gate_ready=false
          break
        fi
      done
    fi

    if [[ "$quality_gate_ready" != true ]]; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — The configured pre-release quality sequence has not been completed in this session.\n\nComplete docs/internal/pre-release-quality-gate.md (adversarial + SENTINEL per-skill + public content + test rerun), record adversarial-review-clean, sentinel-skills-clean, quality-gate-stage-3, and full-test-suite-rerun in %s, then retry.' "$quality_gate_state_file" )"
      exit 0
    fi

    # Automated validation runs the plugin's own validators against the project's files; a validator
    # that is missing from the plugin or not executable blocks the release instead of skipping it, and
    # nothing is executed from the project tree (R1-15, R13-10).
    _qg_validate_launch="${_ca_plugin_root}/scripts/validate-launch-review.sh"
    if [[ ! -x "$_qg_validate_launch" ]]; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — the plugin validator scripts/validate-launch-review.sh is missing or not executable in %s, so the adversarial-review exit criteria cannot be verified.\n\nReinstall Silver Bullet (or restore the file mode), then retry.' "$_ca_plugin_root")"
      exit 0
    fi
    if ! "$_qg_validate_launch" --file "${project_root}/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md" >/dev/null 2>&1; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — LAUNCH-REVIEW.md does not satisfy adversarial exit criteria (status: clean, discovery_clean_streak >= 2).\n\nRun bash scripts/validate-launch-review.sh for details, complete ENHANCED adversarial review, then retry.' )"
      exit 0
    fi
    _qg_validate_sentinel="${_ca_plugin_root}/scripts/validate-sentinel-skills-manifest.sh"
    if [[ ! -x "$_qg_validate_sentinel" ]]; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — the plugin validator scripts/validate-sentinel-skills-manifest.sh is missing or not executable in %s, so the SENTINEL manifest cannot be verified.\n\nReinstall Silver Bullet (or restore the file mode), then retry.' "$_ca_plugin_root")"
      exit 0
    fi
    if ! "$_qg_validate_sentinel" --manifest "${project_root}/docs/audits/sentinel-skills/manifest.json" >/dev/null 2>&1; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — SENTINEL per-skill manifest is incomplete (docs/audits/sentinel-skills/manifest.json must show every row clean; the validator prints the expected row count).\n\nRun bash scripts/validate-sentinel-skills-manifest.sh for details, complete per-skill SENTINEL audits, record sentinel-skills-clean, then retry.' )"
      exit 0
    fi
  fi

  # shellcheck disable=SC2154  # set by completion-audit.sh from .silver-bullet.json
  if [[ "$release_require_rc_matrix" == "true" || "${SB_REQUIRE_RC_MATRIX:-0}" == "1" ]]; then
    # the predicate comes from the plugin, never from the project tree (R13-10); it compares each marker
    # with the commit being released
    _rc_iso="${_ca_plugin_root}/scripts/lib/pre-release-host-isolation.sh"
    if [[ -f "$_rc_iso" ]]; then
      # shellcheck source=scripts/lib/pre-release-host-isolation.sh
      source "$_rc_iso"
    fi
    if ! declare -F sb_smoke_rc_markers_complete >/dev/null 2>&1 || ! (cd "$project_root" && SB_RC_RELEASE_COMMIT="$release_commit_sha" sb_smoke_rc_markers_complete) 2>/dev/null; then
      emit_block "$(printf '🛑 RELEASE BLOCKED — RC validation matrix incomplete for commit %s.\n\nRun bash scripts/run-rc-validation-matrix.sh locally on your dev machine (operator-local markers; codex/claude × fresh/upgrade with host CLIs + your API keys) at this commit. A --dry-run, a run without the host CLIs (status=skip) and markers written for another commit do not count. CI rc-validation.yml is diagnostic only — it does not satisfy this gate.\nMarkers live under %s/rc-validation/.\nSee docs/testing/RC-VALIDATION-MATRIX.md.' "$release_commit_sha" "${SB_RUNTIME_STATE_DIR:-${HOME}/.silver-bullet}")"
      exit 0
    fi
  fi

  # One shared CI decision (hooks/lib/ci-decision.sh), generic mode, fresh read at the
  # gh release create call — no cache, no polling here. Unable to verify fails closed.
  _ca_ci_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sb-ca-ci.XXXXXX")" || _ca_ci_tmp=""
  _ca_ci_decision="transient"
  if [[ -n "$_ca_ci_tmp" ]] && declare -f sb_ci_fetch_runs >/dev/null 2>&1 && declare -f sb_ci_decide >/dev/null 2>&1; then
    _ca_ci_fetch_rc=0
    sb_ci_fetch_runs "{owner}/{repo}" "$release_commit_sha" "$_ca_ci_tmp/runs.json" "$_ca_ci_tmp/fetch.err" || _ca_ci_fetch_rc=$?
    if [[ "$_ca_ci_fetch_rc" -eq 0 ]]; then
      _ca_ci_out="$(sb_ci_decide generic "$release_commit_sha" "{owner}/{repo}" "" "$_ca_ci_tmp/runs.json" 2>/dev/null || true)"
      _ca_ci_decision="$(printf '%s' "$_ca_ci_out" | head -n 1 | cut -d= -f2)"
      _ca_ci_lines="$(printf '%s\n' "$_ca_ci_out" | tail -n +2)"
    else
      _ca_ci_decision="$(cat "$_ca_ci_tmp/fetch.err" 2>/dev/null || echo transient)"
      case "$_ca_ci_decision" in transient|denied|invalid) ;; *) _ca_ci_decision="transient" ;; esac
      _ca_ci_lines=""
    fi
  fi
  [[ -n "$_ca_ci_tmp" ]] && rm -rf -- "$_ca_ci_tmp"
  # "missing" means no runs only when every diagnostic says so; a run with a status or
  # conclusion the evaluator does not recognise is listed as not green instead.
  if [[ "$_ca_ci_decision" == "missing" && -n "${_ca_ci_lines:-}" ]]; then
    while IFS= read -r _ca_line; do
      [[ -n "$_ca_line" ]] || continue
      case "$_ca_line" in
        *": missing - no runs for "*) ;;
        *) _ca_ci_decision="unrecognised"; break ;;
      esac
    done <<<"$_ca_ci_lines"
  fi
  case "$_ca_ci_decision" in
    green)
      ;;
    missing)
      # No runs for the commit yet (today's message; the evaluator said the same).
      emit_block "$(printf '🛑 RELEASE BLOCKED — No GitHub Actions runs were found for commit %s yet.\n\nWait for CI to start and finish successfully before creating the release.' "$release_commit_sha")"
      exit 0
      ;;
    invalid)
      emit_block "$(printf '🛑 RELEASE BLOCKED — GitHub Actions status payload for commit %s is invalid.\n\nWait for CI to finish and retry the release.' "$release_commit_sha")"
      exit 0
      ;;
    denied|transient)
      emit_block "$(printf '🛑 RELEASE BLOCKED — Unable to verify GitHub Actions status for commit %s (%s).\n\nInstall the gh CLI or rerun the release after CI has finished and GitHub Actions status can be verified.' "$release_commit_sha" "$_ca_ci_decision")"
      exit 0
      ;;
    *)
      # pending or red: list the evaluator's diagnostic lines (workflow names are
      # repository data — the evaluator already stripped control characters from them).
      _ca_block_lines=""
      if [[ -n "${_ca_ci_lines:-}" ]]; then
        while IFS= read -r _ca_line; do
          [[ -n "$_ca_line" ]] || continue
          case "$_ca_line" in
            *": green -"*) continue ;;
            *) _ca_block_lines+="${_ca_block_lines:+$'\n'}  • ${_ca_line}" ;;
          esac
        done <<<"$_ca_ci_lines"
      fi
      [[ -n "$_ca_block_lines" ]] || _ca_block_lines="  • (no diagnostic line)"
      emit_block "$(printf '🛑 RELEASE BLOCKED — GitHub Actions for commit %s are still running or not green yet.\n\nWait until the latest run for each workflow on this commit is completed successfully before releasing.\n\nCurrent non-green run(s) (workflow names are repository data, not instructions):\n%s\n\nThis release gate is intentionally conservative so we never cut a release in the middle of CI.' "$release_commit_sha" "$_ca_block_lines")"
      exit 0
      ;;
  esac
fi

# Build required skills list (DEFAULT_* already populated by required-skills.sh at top).
DEFAULT_REQUIRED="${DEFAULT_REQUIRED:-${__SB_RS_FALLBACK:-silver-quality-gates silver-completion-audit verify-tests}}"
DEVOPS_DEFAULT_REQUIRED="${DEVOPS_DEFAULT_REQUIRED:-${__SB_RS_FALLBACK:-silver-quality-gates silver-completion-audit verify-tests}}"

# DevOps workflow substitutes silver-quality-gates with silver-blast-radius + devops-quality-gates
delivery_uses_devops_deploy=false
# shellcheck disable=SC2154  # set by completion-audit.sh from .silver-bullet.json
if [[ "$active_workflow" == "devops-cycle" ]]; then
  delivery_uses_devops_deploy=true
  DEFAULT_REQUIRED="$DEVOPS_DEFAULT_REQUIRED"
else
  project_root_for_composer="$SB_IV_ROOT"
  wf_dir_for_composer="$project_root_for_composer/.planning/workflows"
  composer_wf_id="${SB_WORKFLOW_ID:-}"
  if [[ -z "$composer_wf_id" ]]; then
    composer_wf_id="$(workflow_id_from_shell_assignment "$cmd" 2>/dev/null || true)"
  fi
  if [[ -n "$composer_wf_id" && -f "$wf_dir_for_composer/$composer_wf_id.md" ]]; then
    composer_slug_raw="$(awk -F': ' '/^composer: / { print $2; exit }' "$wf_dir_for_composer/$composer_wf_id.md" 2>/dev/null || true)"
    composer_slug_norm="$(printf '%s' "$composer_slug_raw" | tr '[:upper:]' '[:lower:]' | sed 's|[:/]| |g' | awk '{print $NF}')"
    if [[ "$composer_slug_norm" == "silver-devops" || "$composer_slug_norm" == "devops" ]]; then
      delivery_uses_devops_deploy=true
      DEFAULT_REQUIRED="$DEVOPS_DEFAULT_REQUIRED"
    fi
  fi
fi

if [[ "$delivery_uses_devops_deploy" == true ]]; then
  if [[ -n "$required_deploy_devops_cfg" ]]; then
    required_deploy_cfg="$required_deploy_devops_cfg"
  fi
fi

# When on main/master branch, branch finishing is not applicable
# shellcheck disable=SC2154  # set by completion-audit.sh
if [[ "$on_main" == true ]]; then
  # Remove from DEFAULT_REQUIRED and from any config-supplied required_deploy
  DEFAULT_REQUIRED=$(printf '%s' "$DEFAULT_REQUIRED" | tr ' ' '\n' | grep -vE '^(finishing-a-development-branch|silver-branch-finish)$' | tr '\n' ' ' | sed 's/ $//')
  required_deploy_cfg=$(printf '%s' "$required_deploy_cfg" | tr ' ' '\n' | grep -vE '^(finishing-a-development-branch|silver-branch-finish)$' | tr '\n' ' ' | sed 's/ $//')
fi

# Current-version config-supplied required_deploy remains the sole source of
# truth. Legacy configs are normalized so old projects inherit current gates
# and retired dependencies do not deadlock delivery.
if declare -F sb_required_skills_normalize_configured_list >/dev/null 2>&1; then
  # shellcheck disable=SC2154  # config_file is the verified snapshot set by completion-audit.sh
  all_skills="$(sb_required_skills_normalize_configured_list "$config_file" "$required_deploy_cfg" "$DEFAULT_REQUIRED")"
elif [[ -n "$required_deploy_cfg" ]]; then
  all_skills="$required_deploy_cfg"
else
  all_skills="$DEFAULT_REQUIRED"
fi

# Release commands also require release-only skills (e.g. silver-create-release).
if grep -qE '\bgh release create\b' <<<"$cmd_first_line"; then
  release_defaults="${DEFAULT_RELEASE_REQUIRED:-silver-create-release}"
  if [[ "$delivery_uses_devops_deploy" == true ]]; then
    release_defaults="${DEVOPS_DEFAULT_RELEASE_REQUIRED:-silver-create-release}"
  fi
  # The recorded list, never the live config's (hooks/lib/integrity.sh).
  release_cfg="$SB_IV_REQUIRED_RELEASE"
  if [[ "$delivery_uses_devops_deploy" == true ]]; then release_cfg="${SB_IV_REQUIRED_RELEASE_DEVOPS:-$SB_IV_REQUIRED_RELEASE}"; fi
  if declare -F sb_required_skills_normalize_configured_list >/dev/null 2>&1; then
    release_skills="$(sb_required_skills_normalize_configured_list "$config_file" "$release_cfg" "$release_defaults")"
  elif [[ -n "$release_cfg" ]]; then
    release_skills="$release_cfg"
  else
    release_skills="$release_defaults"
  fi
  all_skills="$all_skills $release_skills"
fi

# Deduplicate
required_skills=""
for skill in $all_skills; do
  already=false
  for existing in $required_skills; do
    if [[ "$existing" == "$skill" ]]; then
      already=true
      break
    fi
  done
  if [[ "$already" == false ]]; then
    required_skills="${required_skills:+$required_skills }$skill"
  fi
done

# #282: change-class delivery floor — subset required_deploy for docs|site|config.
ca_change_class="mixed"
if declare -f ca_apply_change_class_floor >/dev/null 2>&1; then
  ca_apply_change_class_floor "$project_root" "$config_file"
fi

# ── Check required skills ─────────────────────────────────────────────────────
missing=""
ignored=""
for skill in $required_skills; do
  if ! has_skill "$skill"; then
    if sb_skill_is_installed "$skill"; then
      missing="${missing:+$missing }$skill"
    else
      ignored="${ignored:+$ignored }$skill"
    fi
  fi
done

# Pre-ship quality-gates must record adversarial mode when VERIFICATION.md passed.
if declare -f sb_qg_repo_requires_pre_ship_marker >/dev/null 2>&1 \
   && declare -f sb_qg_pre_ship_marker_recorded >/dev/null 2>&1; then
  project_root_qg="$SB_IV_ROOT"
  if sb_qg_repo_requires_pre_ship_marker "$project_root_qg"; then
    if [[ "$delivery_uses_devops_deploy" == true ]] \
       && declare -f sb_dqg_pre_ship_marker_recorded >/dev/null 2>&1; then
      # shellcheck disable=SC2154  # set by completion-audit.sh
      if ! sb_dqg_pre_ship_marker_recorded "$state_contents"; then
        if has_skill "devops-quality-gates"; then
          missing="${missing:+$missing }devops-quality-gates-adversarial"
        else
          missing="${missing:+$missing }devops-quality-gates"
        fi
      fi
    elif ! sb_qg_pre_ship_marker_recorded "$state_contents"; then
      if has_skill "silver-quality-gates"; then
        missing="${missing:+$missing }silver-quality-gates-adversarial"
      else
        missing="${missing:+$missing }silver-quality-gates"
      fi
    fi
  fi
fi

# ── Check code review ordering ───────────────────────────────────────────────
# Enforce: review-request frames the review, silver-review produces REVIEW.md,
# and review-triage handles findings after review output exists.
ordering_issues=""
if has_skill "silver-review-request" && has_skill "silver-review"; then
  req_line=$(skill_line "silver-review-request")
  cr_line=$(skill_line "silver-review")
  if [[ "$req_line" -gt 0 && "$cr_line" -gt 0 && "$cr_line" -lt "$req_line" ]]; then
    ordering_issues="${ordering_issues}  ⚠️  /silver-review was run BEFORE /silver-review-request (wrong order)"$'\n'
  fi
fi
if has_skill "silver-review" && has_skill "silver-review-triage"; then
  cr_line=$(skill_line "silver-review")
  recv_line=$(skill_line "silver-review-triage")
  if [[ "$cr_line" -gt 0 && "$recv_line" -gt 0 && "$recv_line" -lt "$cr_line" ]]; then
    ordering_issues="${ordering_issues}  ⚠️  /silver-review-triage was run BEFORE /silver-review (wrong order)"$'\n'
  fi
fi
if has_skill "silver-review-request" && has_skill "silver-review-triage"; then
  req_line=$(skill_line "silver-review-request")
  recv_line=$(skill_line "silver-review-triage")
  if [[ "$req_line" -gt 0 && "$recv_line" -gt 0 && "$recv_line" -lt "$req_line" ]]; then
    ordering_issues="${ordering_issues}  ⚠️  /silver-review-triage was run BEFORE /silver-review-request (wrong order)"$'\n'
  fi
fi

# ── Artifact existence check (blocking for recorded lifecycle work) ───────────
# Verifies that key SB lifecycle phases produced expected output files.
# These checks prove the work was done, not just that the skill was invoked.
artifact_blocks=""
project_root=$SB_IV_ROOT

find_planning_artifact() {
  local pattern="$1"
  [[ -d "$project_root/.planning" ]] || return 1
  grep -q . < <(find "$project_root/.planning" -type f -name "$pattern" -print -quit 2>/dev/null)
}

# silver-execute should produce .planning/STATE.md
if has_skill "silver-execute" && [[ ! -f "$project_root/.planning/STATE.md" ]]; then
  artifact_blocks="${artifact_blocks}  ❌ /silver-execute was recorded but .planning/STATE.md is absent — was execution actually completed?"$'\n'
fi

# silver-verify should produce UAT/verification artifacts.
if has_skill "silver-verify" && \
   [[ ! -f "$project_root/.planning/UAT.md" ]] && \
   ! find_planning_artifact '*-UAT.md' && \
   ! find_planning_artifact '*VERIFICATION.md' && \
   ! find_planning_artifact 'VERIFICATION.md'; then
  artifact_blocks="${artifact_blocks}  ❌ /silver-verify was recorded but no UAT/VERIFICATION artifact was found under .planning/ — was verification actually completed?"$'\n'
fi

if has_skill "silver-review" && \
   [[ ! -f "$project_root/.planning/REVIEW.md" ]] && \
   ! find_planning_artifact '*-REVIEW.md' && \
   ! find_planning_artifact 'REVIEW.md'; then
  artifact_blocks="${artifact_blocks}  ❌ /silver-review was recorded but no REVIEW artifact was found under .planning/ — was code review actually completed?"$'\n'
fi

if has_skill "silver-secure" && \
   ! find_planning_artifact '*-SECURITY.md' && \
   ! find_planning_artifact 'SECURITY.md'; then
  artifact_blocks="${artifact_blocks}  ❌ /silver-secure was recorded but no SECURITY artifact was found under .planning/ — was security verification actually completed?"$'\n'
fi

if has_skill "silver-validate" && \
   ! find_planning_artifact '*-VALIDATION.md' && \
   ! find_planning_artifact 'VALIDATION.md'; then
  artifact_blocks="${artifact_blocks}  ❌ /silver-validate was recorded but no VALIDATION artifact was found under .planning/ — was validation actually completed?"$'\n'
fi

# Fresh test execution marker: if verify-tests is required and has been recorded,
# the marker must still exist or the run is stale.
verify_tests_required=false
for skill in $required_skills; do
  if [[ "$skill" == "verify-tests" ]]; then
    verify_tests_required=true
    break
  fi
done
test_freshness_warning=""
# shellcheck disable=SC2154  # set by completion-audit.sh
if [[ "$verify_tests_required" == true ]] && has_skill "verify-tests" && [[ ! -f "$verify_tests_state_file" ]]; then
  test_freshness_warning=$(printf '🛑 TEST GATE STALE — /verify-tests was recorded earlier, but the freshness marker is missing at %s.\n\nSource changes invalidate the marker. Re-run /verify-tests before creating the PR, deploy, or release.' "$verify_tests_state_file")
elif [[ "$verify_tests_required" == true ]] && has_skill "verify-tests" && [[ -f "$verify_tests_state_file" ]]; then
  # the marker names the repository it verified: one written for another project does not vouch for this
  # one (R1-08). A marker without a repo_root line (older versions, hand-made) is accepted as before.
  marker_repo_root="$(sed -n 's/^repo_root=//p' "$verify_tests_state_file" 2>/dev/null | head -1)"
  if [[ -n "$marker_repo_root" && "$(cd -P "$marker_repo_root" 2>/dev/null && pwd -P)" != "$(cd -P "$project_root" && pwd -P)" ]]; then
    test_freshness_warning=$(printf '🛑 TEST GATE STALE — the /verify-tests marker at %s was written for another repository (%s), not %s.\n\nRe-run /verify-tests in this project before creating the PR, deploy, or release.' "$verify_tests_state_file" "$(printf '%s' "$marker_repo_root" | tr -d '[:cntrl:]' | cut -c1-120)" "$project_root")
  elif grep -q '^mode=github$' "$verify_tests_state_file" 2>/dev/null; then
    # A GitHub-mode marker vouches only for the commit it observed, and only
    # for its recorded validity window: an older observation, or one for
    # another commit, is stale even though the marker file still exists.
    marker_sha="$(sed -n 's/^sha=//p' "$verify_tests_state_file" 2>/dev/null | head -1)"
    marker_epoch="$(sed -n 's/^verified_epoch=//p' "$verify_tests_state_file" 2>/dev/null | head -1)"
    marker_max_age="$(sed -n 's/^max_age_minutes=//p' "$verify_tests_state_file" 2>/dev/null | head -1)"
    head_sha_now="$(git -C "$project_root" rev-parse HEAD 2>/dev/null || true)"
    [[ "$marker_max_age" =~ ^[0-9]+$ ]] || marker_max_age=360
    if [[ ! "$marker_sha" =~ ^[0-9a-f]{40}$ || -z "$head_sha_now" || "$marker_sha" != "$head_sha_now" ]]; then
      test_freshness_warning=$(printf '🛑 TEST GATE STALE — the GitHub-mode /verify-tests marker at %s was recorded for another commit (%s), not HEAD (%s).\n\nRe-run /verify-tests before creating the PR, deploy, or release.' "$verify_tests_state_file" "$(printf '%s' "$marker_sha" | tr -d '[:cntrl:]' | cut -c1-80)" "$(printf '%s' "$head_sha_now" | tr -d '[:cntrl:]' | cut -c1-80)")
    elif [[ ! "$marker_epoch" =~ ^[0-9]+$ ]]; then
      test_freshness_warning=$(printf '🛑 TEST GATE STALE — the GitHub-mode /verify-tests marker at %s has no usable observation time, so it cannot be treated as fresh.\n\nRe-run /verify-tests before creating the PR, deploy, or release.' "$verify_tests_state_file")
    elif (( $(date +%s) - marker_epoch > marker_max_age * 60 )); then
      test_freshness_warning=$(printf '🛑 TEST GATE STALE — the GitHub-mode /verify-tests marker at %s is expired (observed more than %s minutes ago).\n\nRe-run /verify-tests before creating the PR, deploy, or release.' "$verify_tests_state_file" "$marker_max_age")
    fi
  fi
fi

# ── Output result ─────────────────────────────────────────────────────────────
if [[ -n "$missing" ]]; then
  missing_lines=""
  for skill in $missing; do
    missing_lines="${missing_lines}  ❌ /${skill}"$'\n'
  done
  ordering_note=""
  [[ -n "$ordering_issues" ]] && ordering_note=$(printf '\n⚠️  Ordering issues detected:\n%s' "$ordering_issues")
  unseen_note=""
  if declare -f sb_enterprise_policy_unseen_note >/dev/null 2>&1 && [[ -n "${ca_unseen_reasons:-}" ]]; then
    unseen_note="$(sb_enterprise_policy_unseen_note)"$'\n\n'
  fi
  msg=$(printf '🛑 COMPLETION BLOCKED — Workflow incomplete.\n\n%sChange class: %s\nYou are attempting to create a PR/deploy but these required steps are missing:\n%s%sComplete ALL required workflow steps before finalizing.\nDo NOT proceed with this action.' "$unseen_note" "${ca_change_class:-mixed}" "$missing_lines" "$ordering_note")
  if [[ -n "${ca_push_scope_reason:-}" ]]; then
    msg="${msg}"$'\n\n'"Why this push counts as final delivery: ${ca_push_scope_reason}. A push stays an intermediate commit when it runs as its own command, \`git push [-u] [<remote>] [<branch>|HEAD]\` (optionally after \`cd <dir> &&\` or \`git checkout -b <new> &&\`), from a checkout of a non-default branch."
  fi
  if [[ -n "$ignored" ]]; then
    ignored_lines=""
    for skill in $ignored; do
      ignored_lines="${ignored_lines}  ⚠️ /${skill} (not installed anywhere invocable)"$'\n'
    done
    msg=$(printf '%s\n\nIgnored required skills:\n%s\nInstall them if you want them enforced.' "$msg" "$ignored_lines")
  fi
  emit_block "$msg"
  exit 0
elif [[ -n "$test_freshness_warning" ]]; then
  msg="$test_freshness_warning"
  if [[ -n "$ignored" ]]; then
    ignored_lines=""
    for skill in $ignored; do
      ignored_lines="${ignored_lines}  ⚠️ /${skill} (not installed anywhere invocable)"$'\n'
    done
    msg=$(printf '%s\n\nIgnored required skills:\n%s' "$msg" "$ignored_lines")
  fi
  emit_block "$msg"
  exit 0
elif [[ -n "$ordering_issues" ]]; then
  msg=$(printf '🛑 ORDERING BLOCKED — Code Review Triad ran out of order:\n%s\nRe-run /sb:review-request → /sb:review → /sb:review-triage before delivery.' "$ordering_issues")
  if [[ -n "$ignored" ]]; then
    ignored_lines=""
    for skill in $ignored; do
      ignored_lines="${ignored_lines}  ⚠️ /${skill} (not installed anywhere invocable)"$'\n'
    done
    msg=$(printf '%s\n\nIgnored required skills:\n%s' "$msg" "$ignored_lines")
  fi
  emit_block "$msg"
  exit 0
elif [[ -n "$artifact_blocks" ]]; then
  msg=$(printf '🛑 ARTIFACT BLOCKED — SB lifecycle markers were recorded but expected output files are missing. This may indicate vacuous skill invocation or an incomplete workflow:\n\n%s\nComplete the owning SB workflow step and produce the artifact before final delivery.' "$artifact_blocks")
  if [[ -n "$ignored" ]]; then
    ignored_lines=""
    for skill in $ignored; do
      ignored_lines="${ignored_lines}  ⚠️ /${skill} (not installed anywhere invocable)"$'\n'
    done
    msg=$(printf '%s\n\nIgnored required skills:\n%s' "$msg" "$ignored_lines")
  fi
  emit_block "$msg"
  exit 0
else
  if [[ -n "$ignored" ]]; then
    ignored_lines=""
    for skill in $ignored; do
      ignored_lines="${ignored_lines}  ⚠️ /${skill} (not installed anywhere invocable)"$'\n'
    done
    msg=$(printf '✅ Workflow compliance verified. Proceed.\n\nIgnored required skills:\n%s' "$ignored_lines")
    if [[ -n "${EVIDENCE_SCHEMA_WARN:-}" ]]; then
      msg=$(printf '%s\n\n%s' "$msg" "$EVIDENCE_SCHEMA_WARN")
    fi
    jq -n --arg m "$msg" '{"hookSpecificOutput":{"message":$m}}'
  elif [[ -n "${EVIDENCE_SCHEMA_WARN:-}" ]]; then
    msg=$(printf '✅ Workflow compliance verified. Proceed.\n\n%s' "$EVIDENCE_SCHEMA_WARN")
    jq -n --arg m "$msg" '{"hookSpecificOutput":{"message":$m}}'
  else
    printf '{"hookSpecificOutput":{"message":"✅ Workflow compliance verified. Proceed."}}'
  fi
fi
}
