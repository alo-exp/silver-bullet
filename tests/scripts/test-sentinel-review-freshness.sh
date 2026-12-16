#!/usr/bin/env bash
# Freshness contract for the SENTINEL and adversarial review evidence validators
# (H6): exact skill-set equality, hash + report provenance, audit policy version,
# current adversarial scope, two clean DISCOVERY rounds, installed-plugin use,
# and a --report-only mode that keeps the live-repo check green while the
# shipped evidence is stale (strict mode stays the release gate).
#
# All scenarios run in temp projects; the live repo manifests are only read
# through --report-only. `gh`, `claude` and `codex` are never called.
set -euo pipefail
umask 022
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

S="$TL_REPO_ROOT/scripts"
V="$S/validate-sentinel-skills-manifest.sh"
G="$S/generate-sentinel-skills-manifest.sh"
L="$S/validate-launch-review.sh"
POLICY_FIXTURE="$TL_REPO_ROOT/tests/fixtures/sentinel/policy.json"
CUR_POLICY="$(jq -r .audit_policy_version "$POLICY_FIXTURE")"
CUR_SENTINEL="$(jq -r .sentinel_version "$POLICY_FIXTURE")"
OLD_POLICY="1900-01"

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# --- fixture builders -------------------------------------------------------
# make_project DIR: skills alpha+beta with deterministic content, a valid
# clean report for alpha (current policy), a report for beta left to caller.
make_project() {
  local p="$1"
  mkdir -p "$p/skills/alpha" "$p/skills/beta" "$p/docs/audits/sentinel-skills" "$p/scripts"
  printf '# Alpha skill\nDo alpha things.\n' >"$p/skills/alpha/SKILL.md"
  printf '# Beta skill\nDo beta things.\n' >"$p/skills/beta/SKILL.md"
  cp "$POLICY_FIXTURE" "$p/scripts/sentinel-audit-policy.json"
  write_report "$p" alpha "$CUR_POLICY" "$CUR_SENTINEL" clean
  manifest_row "$p" alpha clean
  manifest_row "$p" beta pending
}

write_report() { # DIR SKILL POLICY SENTINEL STATUS
  local p="$1" name="$2" pol="$3" sen="$4" st="$5" h
  h="$(sha256_of "$p/skills/$name/SKILL.md")"
  {
    printf '# SENTINEL Audit — %s\n\n' "$name"
    printf '**Skill:** `skills/%s/SKILL.md`\n' "$name"
    printf '**Content-SHA256:** `%s`\n' "$h"
    printf '**SENTINEL version:** %s\n' "$sen"
    printf '**Audit policy version:** %s\n' "$pol"
    printf '**Verdict:** %s\n\n' "$st"
    printf 'No CRITICAL, HIGH, or MEDIUM findings after self-challenge (Step 8).\n'
  } >"$p/docs/audits/sentinel-skills/SENTINEL-audit-$name.md"
}

manifest_row() { # DIR SKILL STATUS — appends/replaces via python-free jq merge in caller files
  local p="$1" name="$2" st="$3" h
  h="$(sha256_of "$p/skills/$name/SKILL.md")"
  local mf="$p/docs/audits/sentinel-skills/manifest.json"
  [[ -f "$mf" ]] || printf '[]\n' >"$mf"
  jq --arg skill "$name" --arg st "$st" --arg h "$h" \
    --arg sen "$CUR_SENTINEL" --arg pol "$CUR_POLICY" '
    map(select(.skill != $skill)) + [{
      skill: $skill,
      path: ("skills/" + $skill + "/SKILL.md"),
      sentinel_version: $sen,
      audit_policy_version: $pol,
      audit_report: ("docs/audits/sentinel-skills/SENTINEL-audit-" + $skill + ".md"),
      status: $st,
      verdict: "Deploy with monitoring",
      audited_at: "2026-01-01",
      release_tag: "v-test",
      findings_open: 0,
      agent_bundles_parity: "verified",
      content_sha256: $h,
      evidence_note: "fixture"
    }] | sort_by(.skill)' "$mf" >"$mf.tmp" && mv "$mf.tmp" "$mf"
}

set_row_field() { # DIR SKILL FIELD JSONVALUE
  local mf="$1/docs/audits/sentinel-skills/manifest.json"
  jq --arg s "$2" --arg f "$3" --argjson v "$4" 'map(if .skill == $s then .[$f] = $v else . end)' "$mf" >"$mf.tmp" && mv "$mf.tmp" "$mf"
}

proj() { printf '%s' "$TL_TMP/$1"; }

# === sentinel validator: exact-set + provenance =================================

P="$(proj fresh)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: valid exact set passes" 0 "$TL_STATUS"
assert_contains "sentinel: valid exact set OK line" "$TL_OUT" "2/2 clean"

# unchanged skill + valid referenced prior report passes (no re-audit needed):
# rewrite alpha skill file identically, keep manifest+report, still passes.
cp "$P/skills/alpha/SKILL.md" "$TL_TMP/alpha.bak"
printf '# Alpha skill\nDo alpha things.\n' >"$P/skills/alpha/SKILL.md"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: unchanged skill with valid prior report passes" 0 "$TL_STATUS"

# missing skill row
P="$(proj missing)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
jq 'map(select(.skill != "beta"))' "$P/docs/audits/sentinel-skills/manifest.json" >"$TL_TMP/m.json" && mv "$TL_TMP/m.json" "$P/docs/audits/sentinel-skills/manifest.json"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: missing row fails" 1 "$TL_STATUS"
assert_contains "sentinel: missing row named" "$TL_ERR" "missing"

# duplicated skill row
P="$(proj dup)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
jq '. + [.[0]]' "$P/docs/audits/sentinel-skills/manifest.json" >"$TL_TMP/m.json" && mv "$TL_TMP/m.json" "$P/docs/audits/sentinel-skills/manifest.json"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: duplicated row fails" 1 "$TL_STATUS"
assert_contains "sentinel: duplicated row named" "$TL_ERR" "duplicated"

# extra / renamed skill row (manifest names ghost, real skill present)
P="$(proj extra)"; mkdir -p "$P"; make_project "$P"
jq 'map(if .skill == "beta" then .skill = "beta-old" else . end)' "$P/docs/audits/sentinel-skills/manifest.json" >"$TL_TMP/m.json" && mv "$TL_TMP/m.json" "$P/docs/audits/sentinel-skills/manifest.json"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: renamed/extra row fails" 1 "$TL_STATUS"
assert_contains "sentinel: extra row named" "$TL_ERR" "beta-old"

# newly added skill without a row
P="$(proj newskill)"; mkdir -p "$P"; make_project "$P"
mkdir -p "$P/skills/gamma"; printf '# Gamma\n' >"$P/skills/gamma/SKILL.md"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: newly added skill fails" 1 "$TL_STATUS"
assert_contains "sentinel: newly added skill named" "$TL_ERR" "gamma"

# hash matches but report missing
P="$(proj noreport)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
rm "$P/docs/audits/sentinel-skills/SENTINEL-audit-beta.md"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: hash-match but missing report fails" 1 "$TL_STATUS"
assert_contains "sentinel: missing report named" "$TL_ERR" "missing report"

# hash matches but report is about another skill
P="$(proj wrongreport)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
cp "$P/docs/audits/sentinel-skills/SENTINEL-audit-alpha.md" "$P/docs/audits/sentinel-skills/SENTINEL-audit-beta.md"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: report about another skill fails" 1 "$TL_STATUS"
assert_contains "sentinel: wrong-skill report named" "$TL_ERR" "names skill"

# skill content changed after audit (hash drift)
P="$(proj drift)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
printf 'tampered\n' >>"$P/skills/alpha/SKILL.md"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: changed skill content fails" 1 "$TL_STATUS"
assert_contains "sentinel: hash mismatch named" "$TL_ERR" "content_sha256 mismatch"

# report under an older audit policy version (cached proof invalidated)
P="$(proj oldpolicy)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
write_report "$P" alpha "$OLD_POLICY" "$CUR_SENTINEL" clean
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: old policy report fails" 1 "$TL_STATUS"
assert_contains "sentinel: policy version named" "$TL_ERR" "audit_policy_version"

# report made under an older SENTINEL tool version
P="$(proj oldsentinel)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
write_report "$P" alpha "$CUR_POLICY" "0.0.1" clean
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: old sentinel version fails" 1 "$TL_STATUS"
assert_contains "sentinel: sentinel version named" "$TL_ERR" "sentinel_version"

# report verdict not clean
P="$(proj notclean)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" Block
manifest_row "$P" beta clean
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: non-clean report fails" 1 "$TL_STATUS"
assert_contains "sentinel: non-clean report named" "$TL_ERR" "not clean"

# manifest row status not clean (pending beta, no report)
P="$(proj pending)"; mkdir -p "$P"; make_project "$P"
tl_run bash "$V" --project-root "$P"
assert_eq "sentinel: pending row fails" 1 "$TL_STATUS"
assert_contains "sentinel: pending row named" "$TL_ERR" "beta"

# --expected-count backwards compatibility: still enforced when given
P="$(proj expct)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
tl_run bash "$V" --project-root "$P" --expected-count 3
assert_eq "sentinel: --expected-count mismatch fails" 1 "$TL_STATUS"
assert_contains "sentinel: --expected-count message" "$TL_ERR" "expected 3 rows"

# === generator: only valid reports become clean rows; --list-stale =============

P="$(proj gen)"; mkdir -p "$P"; make_project "$P"
# beta has no report: generator must keep it pending even though a stale
# pre-existing manifest claims clean.
manifest_row "$P" beta clean
tl_run bash "$G" --project-root "$P" --out-dir "$P/docs/audits/sentinel-skills"
assert_eq "generator: runs" 0 "$TL_STATUS"
assert_eq "generator: no clean row without valid report" "pending" \
  "$(jq -r '.[] | select(.skill=="beta") | .status' "$P/docs/audits/sentinel-skills/manifest.json")"
assert_eq "generator: valid report yields clean row" "clean" \
  "$(jq -r '.[] | select(.skill=="alpha") | .status' "$P/docs/audits/sentinel-skills/manifest.json")"

tl_run bash "$G" --project-root "$P" --list-stale
assert_eq "generator: --list-stale exits 0" 0 "$TL_STATUS"
assert_contains "generator: --list-stale names stale beta" "$TL_OUT" "beta"
assert_not_contains "generator: --list-stale omits fresh alpha" "$TL_OUT" "alpha"

# --list-stale writes nothing
before="$(jq -c . "$P/docs/audits/sentinel-skills/manifest.json")"
tl_run bash "$G" --project-root "$P" --list-stale >/dev/null 2>&1
after="$(jq -c . "$P/docs/audits/sentinel-skills/manifest.json")"
assert_eq "generator: --list-stale does not rewrite manifest" "$before" "$after"

# a tampered skill makes its row stale and forces pending on regenerate
printf 'x\n' >>"$P/skills/alpha/SKILL.md"
tl_run bash "$G" --project-root "$P" --list-stale
assert_contains "generator: --list-stale names drifted alpha" "$TL_OUT" "alpha"
tl_run bash "$G" --project-root "$P" --out-dir "$P/docs/audits/sentinel-skills"
assert_eq "generator: drifted skill reset to pending" "pending" \
  "$(jq -r '.[] | select(.skill=="alpha") | .status' "$P/docs/audits/sentinel-skills/manifest.json")"

# === launch-review validator: scope + hash + two clean rounds ==================

LR_DIR=".planning/phases/launch-readiness-adversarial-review"

make_launch_project() { # DIR — git repo with one in-scope file committed
  local p="$1"
  mkdir -p "$p/$LR_DIR" "$p/src"
  printf 'hello world\n' >"$p/src/app.txt"
  git -C "$p" init -q -b main
  git -C "$p" config user.email "test@example.com"
  git -C "$p" config user.name "Test"
  git -C "$p" config commit.gpgsign false
  git -C "$p" add src/app.txt
  git -C "$p" commit -q -m init
}

write_launch() { # DIR HASHMODE — HASHMODE: valid | stale
  local p="$1" mode="$2" h sha
  h="$(sha256_of "$p/src/app.txt")"
  [[ "$mode" == "stale" ]] && h="0000000000000000000000000000000000000000000000000000000000000000"
  sha="$(git -C "$p" rev-parse HEAD)"
  cat >"$p/$LR_DIR/LAUNCH-REVIEW.md" <<EOF
---
status: clean
discovery_clean_streak: 2
manifest_completion: "1/1"
git_clean: true
reviewed_commit_sha: $sha
reviewed_inputs:
  - path: src/app.txt
    sha256: $h
rounds:
  - type: DISCOVERY
    result: clean
  - type: DISCOVERY
    result: clean
---
# Launch review (fixture)
EOF
}

LP="$(proj launch-good)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
tl_run bash "$L" --project-root "$LP"
assert_eq "launch: valid scope+hash+2 clean rounds passes" 0 "$TL_STATUS"
assert_contains "launch: OK line" "$TL_OUT" "status=clean"

# replaced input: file changed after the review recorded its hash
printf 'replaced\n' >>"$LP/src/app.txt"
tl_run bash "$L" --project-root "$LP"
assert_eq "launch: replaced input fails" 1 "$TL_STATUS"
assert_contains "launch: replaced input named" "$TL_ERR" "src/app.txt"

# commit SHA mismatch: review recorded another commit
LP="$(proj launch-sha)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
printf 'x\n' >>"$LP/src/other.txt"; git -C "$LP" add src/other.txt; git -C "$LP" commit -q -m second
tl_run bash "$L" --project-root "$LP"
assert_eq "launch: sha mismatch fails" 1 "$TL_STATUS"
assert_contains "launch: sha mismatch named" "$TL_ERR" "reviewed_commit_sha"

# missing reviewed input set
LP="$(proj launch-noscope)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
python3 - "$LP/$LR_DIR/LAUNCH-REVIEW.md" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
t = "\n".join(l for l in t.splitlines() if not l.startswith(("reviewed_commit_sha", "reviewed_inputs", "  - path", "    sha256"))) + "\n"
open(p, "w").write(t)
PY
tl_run bash "$L" --project-root "$LP"
assert_eq "launch: missing input set fails" 1 "$TL_STATUS"
assert_contains "launch: missing input set named" "$TL_ERR" "reviewed_inputs"

# only one clean DISCOVERY round (the second round was REGRESSION)
LP="$(proj launch-oneround)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
python3 - "$LP/$LR_DIR/LAUNCH-REVIEW.md" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read().replace("type: DISCOVERY\n    result: clean\n---", "type: REGRESSION\n    result: clean\n---", 1)
open(p, "w").write(t)
PY
tl_run bash "$L" --project-root "$LP"
assert_eq "launch: one DISCOVERY round fails" 1 "$TL_STATUS"
assert_contains "launch: DISCOVERY rounds named" "$TL_ERR" "DISCOVERY"

# === live repo: strict fails, --report-only stays green ========================

tl_run bash "$V" --project-root "$TL_REPO_ROOT"
assert_eq "live: strict sentinel validator fails on stale evidence" 1 "$TL_STATUS"
tl_run bash "$V" --project-root "$TL_REPO_ROOT" --report-only
assert_eq "live: sentinel --report-only exits 0" 0 "$TL_STATUS"
assert_contains "live: sentinel --report-only says stale" "$TL_OUT" "stale evidence (expected until the next release audit)"

tl_run bash "$L" --project-root "$TL_REPO_ROOT"
assert_eq "live: strict launch validator fails on stale evidence" 1 "$TL_STATUS"
tl_run bash "$L" --project-root "$TL_REPO_ROOT" --report-only
assert_eq "live: launch --report-only exits 0" 0 "$TL_STATUS"
assert_contains "live: launch --report-only says stale" "$TL_OUT" "stale evidence (expected until the next release audit)"

# === installed-plugin copies (script dir != project dir) =========================

INST="$(proj installed)"; mkdir -p "$INST/plugin/scripts" "$INST/plugin/scripts/lib"
for f in validate-sentinel-skills-manifest.sh generate-sentinel-skills-manifest.sh validate-launch-review.sh sentinel-audit-policy.json; do
  assert_file_exists "installed: plugin ships $f" "$S/$f"
  cp "$S/$f" "$INST/plugin/scripts/$f" 2>/dev/null || true
done
P="$(proj instproj)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
tl_run bash "$INST/plugin/scripts/validate-sentinel-skills-manifest.sh" --project-root "$P"
assert_eq "installed: sentinel validator passes from plugin copy" 0 "$TL_STATUS"
tl_run bash "$INST/plugin/scripts/generate-sentinel-skills-manifest.sh" --project-root "$P" --out-dir "$P/docs/audits/sentinel-skills"
assert_eq "installed: generator runs from plugin copy" 0 "$TL_STATUS"
LP="$(proj instlaunch)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
tl_run bash "$INST/plugin/scripts/validate-launch-review.sh" --project-root "$LP"
assert_eq "installed: launch validator passes from plugin copy" 0 "$TL_STATUS"

# unknown arguments still exit 2 (existing contract)
tl_run bash "$V" --bogus
assert_eq "sentinel: unknown arg exits 2" 2 "$TL_STATUS"
tl_run bash "$L" --bogus
assert_eq "launch: unknown arg exits 2" 2 "$TL_STATUS"
tl_run bash "$G" --bogus
assert_eq "generator: unknown arg exits 2" 2 "$TL_STATUS"


# === coverage: early-exit and fallback branches ===============================
# Missing-value arguments exit 2 with a named message.
for spec in "validate-sentinel-skills-manifest.sh --manifest" "validate-sentinel-skills-manifest.sh --project-root" "validate-sentinel-skills-manifest.sh --expected-count" "validate-sentinel-skills-manifest.sh --release-tag" "validate-launch-review.sh --file" "validate-launch-review.sh --project-root" "generate-sentinel-skills-manifest.sh --out-dir" "generate-sentinel-skills-manifest.sh --project-root" "generate-sentinel-skills-manifest.sh --release-tag"; do
  # word-split is intentional: script name + flag, no spaces inside either
  tl_run bash $S/$spec
  assert_eq "coverage: $spec without value exits 2" 2 "$TL_STATUS"
  assert_contains "coverage: $spec without value message" "$TL_ERR" "requires a value"
done

# --report-only on fresh evidence reports OK (evidence is current).
P="$(proj rofresh)"; mkdir -p "$P"; make_project "$P"
write_report "$P" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$P" beta clean
tl_run bash "$V" --project-root "$P" --report-only
assert_eq "coverage: sentinel report-only fresh exits 0" 0 "$TL_STATUS"
assert_contains "coverage: sentinel report-only fresh message" "$TL_OUT" "evidence is current"

# Installed-copy derivation: run the plugin validator from a different cwd
# against a project manifest (no --project-root): the project derives from
# the manifest path.
tl_run bash "$INST/plugin/scripts/validate-sentinel-skills-manifest.sh" --manifest "$P/docs/audits/sentinel-skills/manifest.json"
assert_eq "coverage: sentinel manifest-derived project passes" 0 "$TL_STATUS"

# Generator policy fallback: a script-dir copy without its policy sibling
# falls back to the project policy file.
GENONLY="$(proj genonly)"; mkdir -p "$GENONLY/plugin/scripts" "$GENONLY/proj/skills/alpha" "$GENONLY/proj/scripts"
cp "$G" "$GENONLY/plugin/scripts/generate-sentinel-skills-manifest.sh"
printf '# Alpha\n' >"$GENONLY/proj/skills/alpha/SKILL.md"
cp "$POLICY_FIXTURE" "$GENONLY/proj/scripts/sentinel-audit-policy.json"
tl_run bash "$GENONLY/plugin/scripts/generate-sentinel-skills-manifest.sh" --project-root "$GENONLY/proj" --out-dir "$GENONLY/proj/docs/audits/sentinel-skills"
assert_eq "coverage: generator project-policy fallback runs" 0 "$TL_STATUS"

# Generator missing policy everywhere fails with a named message.
GENNOP="$(proj gennop)"; mkdir -p "$GENNOP/plugin/scripts" "$GENNOP/proj/skills/alpha"
cp "$G" "$GENNOP/plugin/scripts/generate-sentinel-skills-manifest.sh"
printf '# Alpha\n' >"$GENNOP/proj/skills/alpha/SKILL.md"
tl_run bash "$GENNOP/plugin/scripts/generate-sentinel-skills-manifest.sh" --project-root "$GENNOP/proj"
assert_eq "coverage: generator missing policy exits 1" 1 "$TL_STATUS"
assert_contains "coverage: generator missing policy message" "$TL_ERR" "missing audit policy file"

# Validator missing policy everywhere fails with a named message.
VALNOP="$(proj valnop)"; mkdir -p "$VALNOP/plugin/scripts" "$VALNOP/proj/skills/alpha" "$VALNOP/proj/docs/audits/sentinel-skills"
cp "$V" "$VALNOP/plugin/scripts/validate-sentinel-skills-manifest.sh"
printf '# Alpha\n' >"$VALNOP/proj/skills/alpha/SKILL.md"
printf '[]\n' >"$VALNOP/proj/docs/audits/sentinel-skills/manifest.json"
tl_run bash "$VALNOP/plugin/scripts/validate-sentinel-skills-manifest.sh" --project-root "$VALNOP/proj"
assert_eq "coverage: validator missing policy exits 1" 1 "$TL_STATUS"
assert_contains "coverage: validator missing policy message" "$TL_ERR" "missing audit policy file"

# Launch --report-only on fresh evidence reports OK.
LP="$(proj launch-ro)"; mkdir -p "$LP"; make_launch_project "$LP"; write_launch "$LP" valid
tl_run bash "$L" --project-root "$LP" --report-only
assert_eq "coverage: launch report-only fresh exits 0" 0 "$TL_STATUS"
assert_contains "coverage: launch report-only fresh message" "$TL_OUT" "evidence is current"

# === coverage: missing tools, invalid JSON, cwd-derived project root =========
# Sentinel: jq missing, python3 missing, invalid manifest JSON, invalid
# policy JSON (covered via the temp project below).
NOPY2="$(tl_path_without python3)"
tl_run env PATH="$(tl_path_without jq)" bash "$V" --project-root "$P"
assert_eq "coverage: sentinel without jq exits 1" 1 "$TL_STATUS"
assert_contains "coverage: sentinel jq message" "$TL_ERR" "jq required"
tl_run env PATH="$NOPY2" bash "$V" --project-root "$P"
assert_eq "coverage: sentinel without python3 exits 1" 1 "$TL_STATUS"
assert_contains "coverage: sentinel python3 message" "$TL_ERR" "python3 required"

BADJSON="$(proj badjson)"; mkdir -p "$BADJSON"
printf '{broken\n' >"$BADJSON/manifest.json"
tl_run bash "$V" --manifest "$BADJSON/manifest.json"
assert_eq "coverage: sentinel invalid manifest JSON exits 1" 1 "$TL_STATUS"
assert_contains "coverage: sentinel invalid manifest message" "$TL_ERR" "invalid JSON in $BADJSON/manifest.json"

BADPOL="$(proj badpol)"; mkdir -p "$BADPOL/plugin/scripts" "$BADPOL/proj/skills/alpha" "$BADPOL/proj/docs/audits/sentinel-skills"
cp "$V" "$BADPOL/plugin/scripts/validate-sentinel-skills-manifest.sh"
printf '# Alpha\n' >"$BADPOL/proj/skills/alpha/SKILL.md"
printf '[]\n' >"$BADPOL/proj/docs/audits/sentinel-skills/manifest.json"
printf '{broken\n' >"$BADPOL/plugin/scripts/sentinel-audit-policy.json"
tl_run bash "$BADPOL/plugin/scripts/validate-sentinel-skills-manifest.sh" --project-root "$BADPOL/proj"
assert_eq "coverage: sentinel invalid policy JSON exits 1" 1 "$TL_STATUS"
assert_contains "coverage: sentinel invalid policy message" "$TL_ERR" "invalid JSON in $BADPOL/plugin/scripts/sentinel-audit-policy.json"

# Generator: python3 missing.
tl_run env PATH="$NOPY2" bash "$G" --project-root "$P" --out-dir "$TL_TMP/gen-nopy-out"
assert_eq "coverage: generator without python3 exits 1" 1 "$TL_STATUS"
assert_contains "coverage: generator python3 message" "$TL_ERR" "python3 required"

# cwd-derived project root: run each script from inside a project directory
# (no --project-root); the scripts must take the cwd as the project.
CWDPROJ="$(proj cwdproj)"; mkdir -p "$CWDPROJ"; make_project "$CWDPROJ"
write_report "$CWDPROJ" beta "$CUR_POLICY" "$CUR_SENTINEL" clean
manifest_row "$CWDPROJ" beta clean
tl_run bash -c "cd '$CWDPROJ' && bash '$V'"
assert_eq "coverage: sentinel cwd-derived root passes" 0 "$TL_STATUS"
tl_run bash -c "cd '$CWDPROJ' && bash '$G' --list-stale"
assert_eq "coverage: generator cwd-derived root runs" 0 "$TL_STATUS"
assert_contains "coverage: generator cwd-derived all fresh" "$TL_OUT" "all skills fresh"

# === coverage: help, report-only arg, missing manifest, cwd fallback ========
tl_run bash "$V" -h
assert_eq "coverage: sentinel help exits 0" 0 "$TL_STATUS"
assert_contains "coverage: sentinel help prints header" "$TL_OUT" "#!/usr/bin/env bash"
tl_run bash "$V" --project-root "$P" --report-only
assert_eq "coverage: sentinel report-only arg exits 0" 0 "$TL_STATUS"

MISSINGPROJ="$(proj missingproj)"; mkdir -p "$MISSINGPROJ"
tl_run bash "$V" --project-root "$MISSINGPROJ"
assert_eq "coverage: sentinel missing manifest exits 1" 1 "$TL_STATUS"
assert_contains "coverage: sentinel missing manifest message" "$TL_ERR" "missing $MISSINGPROJ/docs/audits/sentinel-skills/manifest.json"

# Script-parent fallback: run from an unrelated cwd without --project-root;
# the validator must derive the project from its own location (the repo),
# where the strict check fails on the stale shipped evidence.
tl_run bash -c "cd '$TL_TMP' && bash '$V'"
assert_eq "coverage: sentinel script-parent fallback fails strict on live repo" 1 "$TL_STATUS"
tl_run bash -c "cd '$TL_TMP' && bash '$V' --release-tag v0.45.0 --expected-count 95"
assert_eq "coverage: sentinel release-tag + expected-count args consumed" 1 "$TL_STATUS"
tl_run bash -c "cd '$TL_TMP' && bash '$G' --list-stale"
assert_eq "coverage: generator script-parent fallback runs" 0 "$TL_STATUS"
tl_run bash -c "cd '$TL_TMP' && bash '$L'"
assert_eq "coverage: launch script-parent fallback fails strict on live repo" 1 "$TL_STATUS"
# Launch help / missing file / missing python3 (coverage of early exits).
tl_run bash "$L" -h
assert_eq "coverage: launch help exits 0" 0 "$TL_STATUS"
assert_contains "coverage: launch help prints header" "$TL_OUT" "#!/usr/bin/env bash"
tl_run bash "$L" --project-root "$LP" --file "$TL_TMP/nope-launch.md"
assert_eq "coverage: launch missing file exits 1" 1 "$TL_STATUS"
assert_contains "coverage: launch missing file message" "$TL_ERR" "missing $TL_TMP/nope-launch.md"
tl_run env PATH="$NOPY2" bash "$L" --project-root "$LP"
assert_eq "coverage: launch without python3 exits 1" 1 "$TL_STATUS"
assert_contains "coverage: launch python3 message" "$TL_ERR" "validate-launch-review: python3 required"

tl_results
