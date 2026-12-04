"""Resolve one cell from original rating, independent verification and adjudication."""
POSITIVE = {"native", "partial", "integration"}


def resolve(o, v, a):
    if v is None:
        raise ValueError("cell not verified")
    if v.get("verdict") == "confirmed":
        url, quote = (v.get("url"), v.get("quote")) if v.get("url") and v.get("quote") else (o.get("url"), o.get("quote"))
        r = {"level": o["level"], "addon": bool(o.get("addon")), "url": url, "quote": quote,
             "rendered": v.get("rendered", o.get("rendered")), "source": "original+verified"}
    elif a is None:
        raise ValueError(f"disputed cell ({v.get('verdict')}) has no adjudication")
    else:
        r = {"level": a["final_level"], "addon": bool(a.get("final_addon")), "url": a.get("url"),
             "quote": a.get("quote"), "rendered": a.get("rendered"), "source": "adjudicated"}
    if r["level"] in POSITIVE and not (r["url"] and r["quote"]):
        r["level"] = "unverified"
    return r
