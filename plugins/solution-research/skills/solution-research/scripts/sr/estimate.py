"""Cost estimate: items x products x passes, and subagent runs, by mode."""
import json
import math
import os


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def estimate(run_dir, cfg, products=None):
    """Counts of cells, cell passes and subagent runs. Products come from the ledger unless given."""
    mode = cfg["run"]["mode"]
    cpath = os.path.join(run_dir, "checklist.json")
    items = len(_read(cpath)) if os.path.exists(cpath) else 0
    lpath = os.path.join(run_dir, "ledger.json")
    rated = screened = 0
    if products is not None:
        rated = products
    elif os.path.exists(lpath):
        rows = _read(lpath)["rows"]
        rated = sum(1 for r in rows if r.get("disposition") == "rated")
        screened = sum(1 for r in rows if r.get("disposition") == "screened")
    batch = cfg["estimate"]["batch_items"]
    ranges = math.ceil(items / batch) if items else 0
    cells = items * rated
    verify = mode != "quick"
    adj_cells = math.ceil(cells * cfg["estimate"]["adjudicate_share"]) if verify else 0
    passes = {"rate": cells, "screen": items * screened, "verify": cells if verify else 0, "adjudicate": adj_cells}
    runs = {"discovery": max(len(cfg["discovery"].get("angles", [])), cfg["discovery"].get("min_angles", 4)),
            "checklist-source": 2 if mode == "quick" else 3,
            "inventory": rated if verify else 0,
            "rate": rated * ranges, "screen": screened * ranges,
            "verify": rated * ranges if verify else 0,
            "adjudicate": math.ceil(adj_cells / batch) if adj_cells else 0,
            "consistency": 1 if mode == "rigorous" else 0,
            "calibration": 1 if mode == "rigorous" else 0}
    return {"mode": mode, "items": items, "products_rated": rated, "products_screened": screened, "cells": cells,
            "ranges_per_product": ranges, "cell_passes": passes, "total_cell_passes": sum(passes.values()),
            "subagent_runs": runs, "subagent_runs_total": sum(runs.values())}
