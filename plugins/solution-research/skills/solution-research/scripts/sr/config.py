"""run-config.json loading, defaults and validation.

The key names follow assets/run-config.template.json. Anything the user leaves out takes the default below;
`levels`, `weights`, `families`, `mode_gates` entries given by the user replace (not extend) the default of the same key.
"""
import copy
import json
import os

MODES = ["quick", "standard", "rigorous"]

DEFAULTS = {
    "schema_version": 1,
    "run": {"mode": "standard", "use_case": "own-business", "reference_product": "", "snapshot_date": ""},
    "levels": {"native": 3, "partial": 2, "integration": 1, "none": 0, "unverified": 0},
    "weights": {"must": 3, "should": 2, "nice": 1},
    "evidence": {"quote_max_words": 30, "page_snapshot_required": True},
    "primary_predicate": {"required_items": [], "min_level": "partial"},
    "families": {},
    "connectors": {"pairs": []},
    "engine_local_items": [],
    "combination": {"enabled": True, "max_size": 4, "member_cap_level": "integration",
                    "variants": ["strict", "lenient", "raw"], "require_primary": True,
                    "search_limit": 100000, "top": 25, "api_item": None, "api_min_level": "partial"},
    "beat_margin": 3.0,
    "tie_tolerance": 0.5,
    "maturity": {
        "min_age_months": 12, "established_age_months": 24, "release_window_months": 6,
        "min_contributors_with_commits": 3, "contributor_min_commits": 10, "top_contributor_max_share": 0.8,
        "commit_window_days": 90, "release_window_days": 180, "adoption_min_signals": 2, "adoption_stars": 500,
        "adoption_outside_authors": 20, "adoption_package_pulls": 10000, "established_min_active_contributors": 10,
        "gate_tier": "Maintained", "tier_order": ["Dormant", "Early", "Maintained", "Established"]},
    "licence": {"enabled": True, "entitlement_gated": "none",
                "enterprise_path_patterns": [r"(^|/)(ee|enterprise)(/|$)", r"\.ee\."],
                "admitted_classes": {"own-business": ["O", "P", "I"], "client-services": ["O", "P"],
                                     "resale-or-saas": ["O"]}},
    "calibration": {"reference_slug": "", "items": [], "max_disagreement_share": 0.3},
    "sensitivity": {"rater_verifier_swap": True, "weight_schemes": ["must-only", "uniform"]},
    "variants": [],
    "edition_rule": {"addon_flag": True},
    "discovery": {"angles": [], "min_angles": 4},
    "adjudication_over_confirmed": "apply",
    "estimate": {"batch_items": 30, "adjudicate_share": 0.15},
    "mode_gates": {
        "quick": ["G0", "G1", "G5", "G7", "G8"],
        "standard": ["G0", "G1", "G2", "G3", "G5", "G6", "G7", "G8"],
        "rigorous": ["G0", "G1", "G2", "G3", "G4", "G5", "G6", "G7", "G8", "G9", "G10", "G11"]},
}
_OPS = ("equals", "not_equals", "in", "not_in")
REPLACE_KEYS = ("levels", "weights", "families")


class ConfigError(Exception):
    def __init__(self, errors):
        self.errors = list(errors)
        super().__init__("; ".join(self.errors))


def defaults():
    return copy.deepcopy(DEFAULTS)


def _merge(base, over):
    for k, v in over.items():
        if isinstance(v, dict) and isinstance(base.get(k), dict) and k not in REPLACE_KEYS:
            _merge(base[k], v)
        else:
            base[k] = copy.deepcopy(v)
    return base


def merge(user):
    return _merge(defaults(), user)


def validate(cfg):
    errs = []
    mode = cfg["run"].get("mode")
    if mode not in MODES:
        errs.append(f"run.mode: {mode!r} not in {MODES}")
    levels = cfg["levels"]
    if "none" not in levels or "unverified" not in levels:
        errs.append("levels: must define 'none' and 'unverified'")
    for k, v in levels.items():
        if not isinstance(v, int) or isinstance(v, bool) or v < 0:
            errs.append(f"levels.{k}: {v!r} is not a non-negative integer")
    for k, v in cfg["weights"].items():
        if not isinstance(v, (int, float)) or isinstance(v, bool) or v < 0:
            errs.append(f"weights.{k}: {v!r} is not a non-negative number")
    pp = cfg["primary_predicate"]
    if pp.get("min_level") not in levels:
        errs.append(f"primary_predicate.min_level: {pp.get('min_level')!r} is not a level")
    for k in ("beat_margin", "tie_tolerance"):
        if not isinstance(cfg[k], (int, float)) or cfg[k] < 0:
            errs.append(f"{k}: {cfg[k]!r} is not a non-negative number")
    if cfg["combination"].get("member_cap_level") not in levels:
        errs.append(f"combination.member_cap_level: {cfg['combination'].get('member_cap_level')!r} is not a level")
    if cfg["adjudication_over_confirmed"] not in ("apply", "ignore"):
        errs.append("adjudication_over_confirmed: must be 'apply' or 'ignore'")
    tiers = cfg["maturity"]["tier_order"]
    if cfg["maturity"]["gate_tier"] not in tiers:
        errs.append(f"maturity.gate_tier: {cfg['maturity']['gate_tier']!r} not in tier_order")
    if cfg["licence"]["entitlement_gated"] not in ("none", "keep"):
        errs.append(f"licence.entitlement_gated: {cfg['licence']['entitlement_gated']!r} is not 'none' or 'keep'")
    seen = set()
    for n, v in enumerate(cfg["variants"]):
        if not v.get("name"):
            errs.append(f"variants[{n}]: name is required")
        elif v["name"] in seen:
            errs.append(f"variants[{n}].name: duplicate {v['name']!r}")
        seen.add(v.get("name"))
        if v.get("set_level", "none") not in levels:
            errs.append(f"variants[{n}].set_level: {v.get('set_level')!r} is not a level")
        for w in (v["where"] if isinstance(v.get("where"), list) else [v.get("where")]):
            if not (isinstance(w, dict) and w.get("field") and any(k in w for k in _OPS)):
                errs.append(f"variants[{n}].where: needs field and one of {', '.join(_OPS)}")
    for n, p in enumerate(cfg["connectors"]["pairs"]):
        if not (isinstance(p, list) and len(p) == 2) and not (isinstance(p, dict) and p.get("primary") and p.get("member")):
            errs.append(f"connectors.pairs[{n}]: need [primary, member] or {{primary, member}}")
    for m, gates in cfg["mode_gates"].items():
        if m not in MODES:
            errs.append(f"mode_gates.{m}: unknown mode")
    return errs


def load(run_dir):
    path = os.path.join(run_dir, "run-config.json")
    if not os.path.exists(path):
        raise ConfigError([f"run-config.json not found in {run_dir}"])
    try:
        with open(path, encoding="utf-8") as f:
            user = json.load(f)
    except ValueError as e:
        raise ConfigError([f"run-config.json is not valid JSON: {e}"]) from None
    if not isinstance(user, dict):
        raise ConfigError(["run-config.json must hold a JSON object"])
    cfg = merge(user)
    errs = validate(cfg)
    if errs:
        raise ConfigError(errs)
    return cfg

