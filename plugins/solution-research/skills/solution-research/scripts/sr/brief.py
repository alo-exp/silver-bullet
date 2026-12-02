"""Render a subagent brief from assets/briefs/<name>.md."""
import os
import re


class BriefError(Exception):
    pass


_PLACEHOLDER = re.compile(r"\{\{\s*([\w.-]+)\s*\}\}")
_HOME_DIRS = "Users|home"       # the folders that hold personal home directories (unix, macOS, Windows)
_HOME = re.compile(rf"/(?:{_HOME_DIRS})/[^\s`'\")]+|[A-Za-z]:\\(?:{_HOME_DIRS})\\[^\s`'\")]*")


def render_text(template, values):
    """Fill {{name}} placeholders; raise BriefError on an unfilled placeholder or an absolute home path."""
    home = _HOME.search(template)
    if home:
        raise BriefError(f"absolute home path in brief template: {home.group(0)}")
    missing = []

    def fill(m):
        v = values.get(m.group(1))
        if v is None:
            if m.group(0) not in missing:
                missing.append(m.group(0))
            return m.group(0)
        return str(v)

    out = _PLACEHOLDER.sub(fill, template)
    if missing:
        raise BriefError("unfilled placeholder(s): " + ", ".join(missing))
    return out


def render(briefs_dir, name, values):
    """Read briefs_dir/<name>.md and render it."""
    path = os.path.join(briefs_dir, f"{name}.md")
    if not os.path.exists(path):
        raise BriefError(f"brief {name!r} not found in {briefs_dir}")
    with open(path, encoding="utf-8") as f:
        return render_text(f.read(), values)
