"""Helpers that lay out small run folders for tests."""
import json
import os
import tempfile


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=1)
    return path


def write_text(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return path


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def tmp_run():
    return tempfile.mkdtemp(prefix="sr-run-")


def item(i, level, url="https://x.test/p", quote="quote text", **extra):
    d = {"id": i, "level": level, "url": url if level in ("native", "partial", "integration") else None,
         "quote": quote if level in ("native", "partial", "integration") else None, "rendered": False}
    d.update(extra)
    return d
