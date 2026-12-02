#!/usr/bin/env python3
"""Entry point: `python3 scripts/sr.py <command> [args] --run <run folder>`. See sr/cli.py."""
import os
import sys

sys.dont_write_bytecode = True      # keep the skill folder free of caches
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from sr.cli import main  # noqa: E402  (a package directory wins over this same-named file)

if __name__ == "__main__":
    sys.exit(main())
