"""manifest.json: hashes of config and preregistration, amendments, G0."""
import datetime
import hashlib
import json
import os

from sr import config


class ManifestError(Exception):
    pass


def sha256_file(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def _now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _paths(run_dir):
    return (os.path.join(run_dir, "run-config.json"), os.path.join(run_dir, "preregistration.md"),
            os.path.join(run_dir, "manifest.json"))


def read(run_dir):
    path = _paths(run_dir)[2]
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _write(run_dir, m):
    with open(_paths(run_dir)[2], "w", encoding="utf-8") as f:
        json.dump(m, f, indent=1)


def _hashes(run_dir):
    cfg, pre, _ = _paths(run_dir)
    if not os.path.exists(pre):
        raise ManifestError("preregistration.md not found")
    try:
        loaded = config.load(run_dir)
    except config.ConfigError as e:
        raise ManifestError("run-config.json invalid: " + "; ".join(e.errors)) from None
    return loaded, sha256_file(cfg), sha256_file(pre)


def init(run_dir, approved_by=None):
    """Validate run-config.json, hash it and preregistration.md, write manifest.json. Returns the manifest."""
    loaded, h_cfg, h_pre = _hashes(run_dir)
    existing = read(run_dir)
    if existing and existing.get("approved_by"):
        raise ManifestError(f"manifest.json already approved by {existing['approved_by']}: use amend to change the rules")
    m = {"schema_version": 1, "created_at": _now(), "mode": loaded["run"]["mode"], "config_sha256": h_cfg,
         "preregistration_sha256": h_pre, "approved_by": approved_by or None, "stage": "02", "gates": {}}
    _write(run_dir, m)
    return m


def amend(run_dir, reason, approved_by):
    """Append to amendments.jsonl, re-hash, return the entry (with the ledger rows that need re-triage)."""
    m = read(run_dir)
    if m is None:
        raise ManifestError("manifest.json not found: run init first")
    if not (reason or "").strip() or not (approved_by or "").strip():
        raise ManifestError("an amendment needs a reason and an approver")
    loaded, h_cfg, h_pre = _hashes(run_dir)
    retriage = []
    ledger = os.path.join(run_dir, "ledger.json")
    if os.path.exists(ledger):
        with open(ledger, encoding="utf-8") as f:
            retriage = [r["slug"] for r in json.load(f)["rows"]
                        if str(r.get("disposition", "")).startswith("excluded:licen")]
    entry = {"at": _now(), "reason": reason, "approved_by": approved_by,
             "config_sha256_before": m["config_sha256"], "config_sha256_after": h_cfg,
             "preregistration_sha256_before": m["preregistration_sha256"], "preregistration_sha256_after": h_pre,
             "retriage": retriage}
    with open(os.path.join(run_dir, "amendments.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps(entry) + "\n")
    m.update(config_sha256=h_cfg, preregistration_sha256=h_pre, mode=loaded["run"]["mode"])
    _write(run_dir, m)
    return entry


def check_g0(run_dir):
    """G0 errors: manifest present, approved, and the hashes still match the files."""
    m = read(run_dir)
    if m is None:
        return ["manifest.json not found: run init"]
    errs = []
    if not m.get("approved_by"):
        errs.append("preregistration not approved (init --approved-by <name>)")
    cfg, pre, _ = _paths(run_dir)
    for name, path, key in (("run-config.json", cfg, "config_sha256"), ("preregistration.md", pre, "preregistration_sha256")):
        if not os.path.exists(path) or sha256_file(path) != m.get(key):
            errs.append(f"{name} changed since init: record it with amend")
    return errs


def record_gates(run_dir, results, stage=None, passed=False):
    """Store gate statuses ({gate: status}) in manifest.json; advance the stage when its gates all passed."""
    m = read(run_dir)
    if m is None:
        return None
    for g, status in results.items():
        m.setdefault("gates", {})[g] = {"status": status, "at": _now()}
    if passed and stage and stage > (m.get("stage") or ""):
        m["stage"] = stage
    _write(run_dir, m)
    return m
