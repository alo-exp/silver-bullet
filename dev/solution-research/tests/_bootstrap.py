"""Put the skill's scripts directory on sys.path so tests can `import sr`.

Layout: this suite lives in dev/solution-research/tests (outside the plugin root); the skill it tests ships in
plugins/solution-research/skills/solution-research. ROOT is the dev folder (build.sh, install.sh, DESIGN.md),
SKILL is the skill folder.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKILL = os.path.normpath(os.path.join(ROOT, "..", "..", "plugins", "solution-research", "skills", "solution-research"))
SCRIPTS = os.path.join(SKILL, "scripts")
if SCRIPTS not in sys.path:
    sys.path.insert(0, SCRIPTS)
