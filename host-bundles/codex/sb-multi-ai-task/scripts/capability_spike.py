#!/usr/bin/env python3
"""Blocking capability spike contract for multi-ai-task-v2 backends."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from multi_ai_core import SPINE, utc_now_iso

SKILL_ROOT = Path(__file__).resolve().parents[1]
REGISTRY = SKILL_ROOT / "reference" / "model-family-registry-v1.json"

_BACKENDS = ("cursor", "codex", "claude")


def _entry(adapter_id: str, status: str, live: bool) -> dict[str, Any]:
    return {
        "status": status,
        "adapter_id": adapter_id,
        "adapter_version": "1.0.0",
        "evidence": {
            "usage_metered": False,
            "hard_ceiling_enforced": False,
            "cancellation_proven": False,
            "model_identity_hash": None,
            "config_hash": None,
        },
        "disable_reason": None if live else "live spike not run — stub spike only",
    }


def build_capabilities_stub(*, live: bool = False) -> dict[str, Any]:
    """Return backend-capabilities-v1 snapshot (stub unless --live)."""
    status = "disabled" if live else "stub"
    return {
        "schema_id": "backend-capabilities-v1",
        "version": "1.0.0",
        "spine": SPINE,
        "probed_at": utc_now_iso(),
        "backends": {
            "cursor": {**_entry("cursor-host-adapter-v1", status, live),
                       "disable_reason": None if live else "adapter not live — stub spike only"},
            "codex": _entry("agent-codex-multi-ai-worker-v1", status, live),
            "claude": _entry("agent-claude-multi-ai-worker-v1", status, live),
        },
    }


def validate_profile(profile_id: str, pool: str = "default") -> None:
    """Validate a logical model id against the registry cursor pool."""
    if pool != "default":
        raise ValueError(f"profile {profile_id!r} not in allowlisted {pool} registry pool")
    reg = json.loads(REGISTRY.read_text(encoding="utf-8"))
    if profile_id not in reg.get("cursor_default_pool", []):
        raise ValueError(f"profile {profile_id!r} not in allowlisted {pool} registry pool")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Backend capability spike (contract)")
    parser.add_argument("--output", required=True, help="Write backend-capabilities-v1.json here")
    parser.add_argument("--live", action="store_true", help="Attempt live probes (still fail-closed in scaffold)")
    parser.add_argument("--validate-profile", help="Validate logical model id against the cursor pool")
    args = parser.parse_args(argv)

    if args.validate_profile:
        validate_profile(args.validate_profile)

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    payload = build_capabilities_stub(live=args.live)
    out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"ok": True, "output": str(out_path), "live": args.live}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
