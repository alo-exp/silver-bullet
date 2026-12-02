"""Quote matching and page fetching: does a quote really appear on the page it cites (used by sr.quotes)."""
import html
import re
import urllib.request
from html.parser import HTMLParser

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36"

def normalise(s):
    s = html.unescape(s or "")
    s = re.sub(r"[\u200b-\u200d\ufeff]", "", s)
    s = s.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"')
    s = re.sub(r"[‐-―−]", "-", s)
    s = re.sub(r"[*_`#>|\[\]]", "", s)          # markdown noise
    s = re.sub(r"[-_\s]+", " ", s).strip().lower()
    s = re.sub(r" ([.,;:!?)])", r"\1", s)
    s = re.sub(r"\( ", "(", s)
    return s

def _squash(s):
    return re.sub(r"[\s\u200b-\u200d\ufeff]+", "", s)

def quote_match(quote, text):
    """'exact' (after normalisation), 'loose' (ignoring all whitespace, for tag-boundary spacing), or None."""
    q = normalise(quote)
    if not q:
        return None
    t = normalise(text)
    if q in t:
        return "exact"
    return "loose" if _squash(q) in _squash(t) else None

def quote_in_text(quote, text):
    return quote_match(quote, text) is not None

class _T(HTMLParser):
    def __init__(self):
        super().__init__(); self.out = []; self.skip = 0
    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "noscript"): self.skip += 1
        if tag in ("br", "p", "li", "tr", "div", "h1", "h2", "h3", "h4"): self.out.append(" ")
    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript") and self.skip: self.skip -= 1
    def handle_data(self, d):
        if not self.skip: self.out.append(d)

def html_to_text(h):
    p = _T(); p.feed(h); return "".join(p.out)

def decode_body(raw, encoding):
    """Undo gzip transfer compression; anything else is returned unchanged."""
    if (encoding or "").lower() == "gzip":
        import gzip
        return gzip.decompress(raw)
    return raw

def fetch_url(url):
    m = re.match(r"https://github\.com/([^/]+)/([^/]+)/blob/(.+)", url)
    return f"https://raw.githubusercontent.com/{m.group(1)}/{m.group(2)}/{m.group(3)}" if m else url

_cache = {}
def get_text(url):
    if url in _cache: return _cache[url]
    u = fetch_url(url)
    res = (None, "no attempt")
    for ua in (UA, "curl/8.7.1"):  # some hosts block browser agents, others block curl
        try:
            req = urllib.request.Request(u, headers={"User-Agent": ua, "Accept": "text/html,text/plain,*/*", "Accept-Encoding": "gzip"})
            with urllib.request.urlopen(req, timeout=30) as r:
                body = decode_body(r.read(12_000_000), r.headers.get("content-encoding", ""))
                raw = body.decode(r.headers.get_content_charset() or "utf-8", "replace")
                ctype = r.headers.get("content-type", "")
            txt = html_to_text(raw) if "html" in ctype and "<" in raw[:2000] else raw
            res = (txt + " " + raw, None)
            break
        except Exception as e:
            res = (None, f"{type(e).__name__}: {str(e)[:80]}")
    _cache[url] = res
    return res
