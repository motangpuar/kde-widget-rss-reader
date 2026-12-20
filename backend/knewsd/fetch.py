"""HTTP client, feed refresh, article extraction and image caching (stdlib only)."""

from __future__ import annotations

import gzip
import hashlib
import http.client
import json
import re
import threading
import time
import urllib.error
import urllib.request
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any
from urllib.parse import urljoin, urlparse

from . import feeds as feedmod
from . import readability
from .config import USER_AGENT, cache_dir
from .db import Store

MAX_FEED_BYTES = 8 << 20
MAX_PAGE_BYTES = 6 << 20
MAX_IMAGE_BYTES = 8 << 20
IMAGE_BUDGET_PER_ARTICLE = 16
EXTRACT_MIN_WORDS = 120


class FetchError(Exception):
    pass


def _decode_body(raw: bytes, encoding: str) -> bytes:
    encoding = (encoding or "").lower()
    try:
        if "gzip" in encoding:
            return gzip.decompress(raw)
        if "deflate" in encoding:
            try:
                return zlib.decompress(raw)
            except zlib.error:
                return zlib.decompress(raw, -zlib.MAX_WBITS)
        if "br" in encoding:  # no brotli in stdlib; ask for identity instead
            return raw
    except (OSError, EOFError, zlib.error):  # corrupt or truncated body
        return raw
    return raw


def http_get(
    url: str,
    etag: str | None = None,
    last_modified: str | None = None,
    timeout: float = 20.0,
    max_bytes: int = MAX_FEED_BYTES,
) -> dict[str, Any]:
    headers = {
        "User-Agent": USER_AGENT,
        "Accept": "application/rss+xml, application/atom+xml, application/feed+json, "
                  "application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5",
        "Accept-Language": "en-US,en;q=0.7",
        "Accept-Encoding": "gzip, deflate",
    }
    if etag:
        headers["If-None-Match"] = etag
    if last_modified:
        headers["If-Modified-Since"] = last_modified
    try:
        request = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read(max_bytes + 1)
            body = _decode_body(raw[:max_bytes], response.headers.get("Content-Encoding", ""))
            return {
                "status": response.status,
                "body": body,
                "headers": {k.lower(): v for k, v in response.headers.items()},
                "url": response.geturl(),
            }
    except urllib.error.HTTPError as exc:
        if exc.code == 304:
            return {"status": 304, "body": b"", "headers": {}, "url": url}
        raise FetchError(f"HTTP {exc.code} for {url}") from exc
    except (urllib.error.URLError, OSError, http.client.HTTPException, ValueError) as exc:
        raise FetchError(f"{exc}") from exc


# --------------------------------------------------------------------- images
_EXT_BY_TYPE = {
    "image/jpeg": ".jpg", "image/jpg": ".jpg", "image/png": ".png", "image/gif": ".gif",
    "image/webp": ".webp", "image/avif": ".avif", "image/svg+xml": ".svg",
    # /favicon.ico is the most common icon on the web and Qt renders it, so it must be accepted.
    "image/x-icon": ".ico", "image/vnd.microsoft.icon": ".ico", "image/ico": ".ico",
}

_CACHE_EXTS = (*dict.fromkeys(_EXT_BY_TYPE.values()), ".cur")

# Small payloads a browser would sniff even when the server lies about the type.
_SNIFF_MAX_BYTES = 512 * 1024


def _sniff_ext(blob: bytes, content_type: str) -> str:
    ext = _EXT_BY_TYPE.get(content_type.split(";")[0].strip().lower(), "")
    if ext:
        return ext
    if blob[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if blob[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if blob[:4] == b"GIF8":
        return ".gif"
    if blob[8:12] == b"WEBP":
        return ".webp"
    if blob[4:12] in (b"ftypavif", b"ftypavis"):
        return ".avif"
    if blob[:4] == b"\x00\x00\x01\x00":
        return ".ico"
    if blob[4:8] == b"\x00\x00\x02\x00":
        return ".cur"
    head = blob[:200].lstrip()
    if head[:5].lower() == b"<svg " or (head[:5].lower() == b"<?xml" and b"<svg" in blob[:600].lower()):
        return ".svg"
    return ""


def normalize_svg(blob: bytes) -> bytes:
    """Rewrite the SVG constructs QtSvg rejects but browsers accept.

    QtSvg resolves paint servers only as ``url(#id)``; ``url('#id')`` and ``url("#id")`` are parsed
    as an empty property and the fill is dropped, with a ``Could not resolve property:`` line on
    stderr. Rewriting the quotes keeps the icon intact and the log quiet.
    """
    if b"url(" not in blob:
        return blob
    try:
        text = blob.decode("utf-8")
    except UnicodeDecodeError:
        return blob
    pattern = re.compile(r"""url\(\s*(['"]?)#([^)'"\s]+)\1\s*\)""")
    fixed = pattern.sub(r"url(#\2)", text)
    return fixed.encode("utf-8") if fixed != text else blob


def _image_key(url: str) -> str:
    return hashlib.sha1(url.encode("utf-8")).hexdigest()[:20]


def cache_image(url: str, timeout: float = 15.0) -> str:
    """Download an image into the cache; return a file:// URI ("" on failure)."""
    if not url or url.startswith("file:"):
        return url if url.startswith("file:") else ""
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        return ""
    images = cache_dir() / "images"
    key = _image_key(url)
    for ext in _CACHE_EXTS:
        existing = images / f"{key}{ext}"
        if existing.exists():
            return existing.as_uri()
    try:
        request = urllib.request.Request(
            url, headers={"User-Agent": USER_AGENT, "Accept": "image/*,*/*;q=0.5",
                          "Accept-Encoding": "gzip, deflate"}
        )
        with urllib.request.urlopen(request, timeout=timeout) as response:
            ctype = response.headers.get("Content-Type", "")
            declared = ctype.lower().startswith("image/")
            # A browser sniffs the bytes; servers routinely serve icons as text/plain or
            # application/octet-stream. Accept a *small* body that sniffs as an image, and keep
            # the strict type check for anything large.
            limit = MAX_IMAGE_BYTES if declared else min(MAX_IMAGE_BYTES, _SNIFF_MAX_BYTES)
            blob = response.read(limit + 1)
            if len(blob) > limit:
                return ""
            blob = _decode_body(blob[:limit], response.headers.get("Content-Encoding", ""))
    except (urllib.error.URLError, OSError, ValueError):
        return ""
    ext = _sniff_ext(blob, ctype)
    if not ext or len(blob) < 16:
        return ""
    if ext == ".svg":
        blob = normalize_svg(blob)
    if not declared and not ext:
        return ""
    target = images / f"{key}{ext}"
    # Rename into place: another thread must never read a half-written file.
    scratch = images / f".part-{key}-{threading.get_ident()}"
    try:
        scratch.write_bytes(blob)
        scratch.replace(target)
    except OSError:
        return ""
    return target.as_uri()


def sweep_images(store: Store, max_age: float = 7 * 86400) -> int:
    """Delete cached images that no feed, item or extracted article refers to any more."""
    keep: set[str] = set()
    for ref in store.image_refs():
        keep.update(re.findall(r"[0-9a-f]{20}", ref))
        if ref.startswith("http"):
            keep.add(_image_key(ref))
    cutoff = time.time() - max_age
    removed = 0
    for path in (cache_dir() / "images").iterdir():
        try:
            if path.name.split(".")[0] not in keep and path.stat().st_mtime < cutoff:
                path.unlink()
                removed += 1
        except OSError:
            continue
    return removed


# ------------------------------------------------------------------ discovery
def _normalize_address(address: str) -> str:
    address = (address or "").strip()
    if not address:
        raise FetchError("empty address")
    if "://" not in address:
        address = "https://" + address
    parsed = urlparse(address)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise FetchError(f"not a web address: {address}")
    return address


def discover(address: str, limit: int = 6, timeout: float = 10.0) -> dict[str, Any]:
    """Resolve an arbitrary address (site, feed, or YouTube style URL) to feeds.

    Returns {"url", "candidates": [{"url", "title", "icon"}], "direct": bool, "message"}.
    """
    url = _normalize_address(address)
    direct_error = ""
    try:
        page = http_get(url, timeout=timeout)
    except Exception as exc:  # noqa: BLE001 - every failure becomes one readable message
        raise FetchError(f"could not reach {url}: {exc}") from exc
    try:
        parsed = feedmod.parse_feed(page["body"], page["url"] or url)
        resolved = page["url"] or url
        return {
            "url": resolved,
            "direct": True,
            "message": "",
            "candidates": [{"url": resolved, "title": parsed["title"] or urlparse(resolved).netloc,
                            "icon": parsed.get("icon") or ""}],
        }
    except Exception as exc:  # noqa: BLE001 - fall through to HTML discovery
        direct_error = str(exc)

    final = page["url"] or url
    html_text = page["body"].decode("utf-8", "replace")
    candidates: list[dict[str, str]] = []
    seen: set[str] = set()

    def load(candidate: str) -> tuple[str, dict[str, Any]] | None:
        try:
            probe = http_get(candidate, timeout=timeout)
            return (probe["url"] or candidate,
                    feedmod.parse_feed(probe["body"], probe["url"] or candidate))
        except Exception:  # noqa: BLE001 - a guess that is not a feed is normal
            return None

    with ThreadPoolExecutor(max_workers=6) as pool:
        loaded = list(pool.map(load, feedmod.discover_feed_urls(html_text, final)))
    for result in loaded:
        if result is None or result[0] in seen or len(candidates) >= limit:
            continue
        resolved, parsed = result
        seen.add(resolved)
        candidates.append({
            "url": resolved,
            "title": parsed["title"] or urlparse(resolved).netloc,
            "icon": parsed.get("icon") or "",
            "entries": len(parsed["entries"]),
        })
    message = "" if candidates else f"no feeds found on {final} ({direct_error or 'no candidate parsed'})"
    return {"url": final, "direct": False, "candidates": candidates, "message": message}


def _icon_links(html_text: str, page_url: str) -> list[str]:
    """Declared icons of a page, best candidate first.

    Mirrors what a browser does: honour ``<base href>``, accept unquoted attributes (minified
    HTML), cover icon / shortcut icon / apple-touch-icon / mask-icon, and prefer SVG and the
    largest declared size. ``/favicon.ico`` is *not* part of this list: it is the fallback, and a
    declared icon that disagrees with it is usually the real logo.
    """
    base = page_url
    base_match = re.search(r"<base\b[^>]*href\s*=\s*[\"']?([^\"'\s>]+)", html_text, re.I)
    if base_match:
        base = urljoin(page_url, base_match.group(1))

    found: list[tuple[int, int, str]] = []
    for match in re.finditer(r"<link\b[^>]*>", html_text, re.I):
        tag = match.group(0)
        rel_match = re.search(r"rel\s*=\s*[\"']?([^\"'>]+)", tag, re.I)
        if not rel_match:
            continue
        rel = rel_match.group(1).lower()
        if not any(word in rel for word in ("icon", "apple-touch-icon", "mask-icon")):
            continue
        href_match = re.search(r"href\s*=\s*(?:[\"']([^\"']+)[\"']|([^\"'\s>]+))", tag, re.I)
        if not href_match:
            continue
        href = href_match.group(1) or href_match.group(2) or ""
        href = href.strip()
        if not href or href.startswith("data:"):
            continue
        # Raster first: an icon renders at 16 to 22 px, and Qt's SVG parser drops constructs that
        # browsers accept (quoted url('#id'), CSS variables, masks). A site that offers a PNG gets
        # the PNG; SVG is the fallback and only when nothing else is declared.
        rank = 1 if "svg" in rel or href.lower().endswith(".svg") else 0
        size = 0
        sizes_match = re.search(r"sizes\s*=\s*[\"']?([0-9]+)x", tag, re.I)
        if sizes_match:
            size = int(sizes_match.group(1))
        if "apple-touch-icon" in rel:
            size = max(size, 180)
        found.append((rank, -size, urljoin(base, href)))

    found.sort()
    ordered: list[str] = []
    for _, _, url in found:
        if url not in ordered:
            ordered.append(url)
    return ordered


def icon_attempts(feed: dict[str, Any], hint: str = "",
                  deep: bool = False) -> tuple[list[str], list[str]]:
    """Icon URLs in browser order: ``(declared, fallbacks)``.

    ``declared`` are icons the feed or the site explicitly points at (Atom/RSS image, JSON Feed,
    ``<link rel="icon">``); ``fallbacks`` are the ``/favicon.ico`` guesses. Keeping them apart lets
    the repair pass upgrade to a declared icon without ever downgrading a good one to a guess.
    """
    site = feed.get("site") or ""
    feed_url = feed.get("url") or ""
    origin = "{0.scheme}://{0.netloc}".format(urlparse(site or feed_url))
    page_url = site or (origin + "/")

    declared: list[str] = []
    if hint:
        declared.append(hint)
    if deep:
        # The stored "site" is often the feed document itself (…/feed/, /feed.xml), which carries
        # no <link> tags. A browser reads the site's HTML page, so ask the home page as well and
        # keep the first result that declares icons.
        pages: list[str] = []
        for candidate in (page_url, origin + "/" if origin else ""):
            if candidate and candidate not in pages:
                pages.append(candidate)
        for candidate in pages:
            try:
                page = http_get(candidate, timeout=8)
            except Exception:  # noqa: BLE001 - try the next candidate, fallbacks still apply
                continue
            found = _icon_links(page["body"].decode("utf-8", "replace"),
                                page["url"] or candidate)
            if found:
                declared.extend(found)
                break

    # Well-known locations, in the order browsers used to probe them. Plenty of sites serve
    # their icon only at one of these while /favicon.ico is missing or empty.
    fallbacks: list[str] = []
    for base in (feed_url, origin):
        if not base:
            continue
        for name in ("/favicon.ico", "/favicon.png", "/apple-touch-icon.png"):
            candidate = urljoin(base, name)
            if candidate not in fallbacks:
                fallbacks.append(candidate)

    deduped: list[str] = []
    for url in declared:
        if url and url not in deduped:
            deduped.append(url)
    declared = deduped
    fallbacks = [url for url in fallbacks if url not in declared]
    return declared, fallbacks


def try_icon_sources(store: Store, feed_id: int, urls: list[str],
                     timeout: float = 6.0) -> str:
    """Download the first icon that works and persist it; "" when none does."""
    for candidate in urls:
        try:
            uri = cache_image(candidate, timeout=timeout)
        except Exception:  # noqa: BLE001
            uri = ""
        if uri:
            store.update_feed(feed_id, icon=uri)
            return uri
    return ""


def store_feed_icon(store: Store, feed: dict[str, Any], hint: str = "",
                    deep: bool = False, force: bool = False) -> str:
    """Cache a favicon for the feed and persist the file URI on the row.

    Order follows the browser: an icon the feed itself declares (Atom/RSS image, JSON Feed icon),
    then the icons the site's home page declares, then ``/favicon.ico``. ``deep=False`` keeps the
    add-feed path cheap (hint + /favicon.ico); ``deep=True`` fetches the home page.
    ``force=True`` re-discovers even when a file URI is already stored, which is what the icon
    repair pass uses.
    """
    if feed.get("icon") and not force:
        return feed["icon"]
    declared, fallbacks = icon_attempts(feed, hint, deep)
    uri = try_icon_sources(store, feed["id"], declared + fallbacks)
    if not uri and force:
        store.update_feed(feed["id"], icon="")
    return uri

# ---------------------------------------------------------------------- feeds
def refresh_feed(store: Store, feed: dict[str, Any], max_items: int,
                 response: dict[str, Any] | None = None) -> dict[str, Any]:
    """Fetch a feed and store its entries; ``response`` reuses a body the caller just fetched."""
    url = feed["url"]
    try:
        response = response or http_get(url, feed.get("etag"), feed.get("last_modified"))
    except FetchError as exc:
        store.update_feed(feed["id"], last_fetch=time.time(), last_error=str(exc)[:300])
        return {"feed": feed["title"] or url, "ok": False, "error": str(exc)}
    if not feed.get("icon"):
        try:
            store_feed_icon(store, feed, deep=True)
        except Exception:  # noqa: BLE001 - icons are cosmetic
            pass
    if response["status"] == 304:
        store.update_feed(feed["id"], last_fetch=time.time(), last_error=None)
        return {"feed": feed["title"] or url, "ok": True, "new": 0, "not_modified": True}
    try:
        parsed = feedmod.parse_feed(response["body"], response["url"] or url)
    except Exception as exc:  # noqa: BLE001 - malformed feeds must not kill refresh
        store.update_feed(feed["id"], last_fetch=time.time(), last_error=f"parse: {exc}"[:300])
        return {"feed": feed["title"] or url, "ok": False, "error": f"parse: {exc}"}

    new = store.upsert_items(feed["id"], parsed["entries"], max_items)
    store.update_feed(
        feed["id"],
        title=feed["title"] or parsed["title"] or urlparse(url).netloc,
        site=feed["site"] or parsed["site"],
        etag=response["headers"].get("etag"),
        last_modified=response["headers"].get("last-modified"),
        last_fetch=time.time(),
        last_error=None,
    )
    return {"feed": feed["title"] or parsed["title"] or url, "ok": True, "new": new,
            "items": len(parsed["entries"])}


def probe(address: str, timeout: float = 15.0) -> dict[str, Any]:
    """Check that a single address is a usable feed, without touching the store.

    Strict by design: no HTML discovery, no redirect guessing. Returns
    {"url", "ok", "title", "entries", "empty", "icon", "error"}.
    """
    try:
        url = _normalize_address(address)
    except FetchError as exc:
        return {"url": str(address or "").strip(), "ok": False, "error": str(exc)}

    try:
        response = http_get(url, timeout=timeout)
        parsed = feedmod.parse_feed(response["body"], response["url"] or url)
    except Exception as exc:  # noqa: BLE001 - report instead of raising
        return {"url": url, "ok": False, "error": str(exc)}

    resolved = response["url"] or url
    entries = len(parsed["entries"])
    result: dict[str, Any] = {
        "url": resolved,
        "ok": True,
        "title": parsed["title"] or urlparse(resolved).netloc,
        "site": parsed["site"] or resolved,
        "icon": parsed.get("icon") or "",
        "entries": entries,
        "empty": entries == 0,
        "newest": (parsed["entries"][0].get("published") or 0) if entries else 0,
        "error": "" if entries else "feed is valid but currently empty",
    }
    return result


def change_url(store: Store, feed_id: int, address: str, title: str = "",
               folder: str | None = None) -> dict[str, Any]:
    """Point an existing subscription at a different address.

    The address must resolve to a feed right now, and must not already belong to another
    subscription, so a typo can never blank out a working feed.
    """
    feed = store.feed(feed_id)
    if feed is None:
        raise FetchError("no such feed")
    result = probe(address)
    if not result["ok"]:
        raise FetchError(result["error"] or "that address is not a feed")

    new_url = result["url"]
    for other in store.feeds():
        if other["id"] != feed_id and other["url"] == new_url:
            raise FetchError("that address is already followed")

    if new_url == feed["url"] and (folder is None or folder == feed["folder"]) \
            and (not title or title == feed["title"]):
        raise FetchError("nothing to change")

    fields: dict[str, Any] = {"url": new_url, "etag": None, "last_modified": None,
                              "last_error": None}
    if title:
        fields["title"] = title
    elif not feed["title"]:
        fields["title"] = result["title"]
    if folder is not None:
        fields["folder"] = folder
    if not feed.get("icon") and result.get("icon"):
        fields["icon"] = result["icon"]
    try:
        store.update_feed(feed_id, **fields)
    except ValueError as exc:
        raise FetchError(str(exc)) from exc
    return {"ok": True, "feed": store.feed(feed_id), "entries": result["entries"]}


def add_feed(store: Store, url: str, folder: str = "", title: str = "") -> dict[str, Any]:
    """Add a feed URL, following HTML pages to discover the feed."""
    url = url.strip()
    if not url:
        raise FetchError("empty url")
    if not url.startswith(("http://", "https://")):
        url = "https://" + url
    response = http_get(url)
    resolved = response["url"] or url
    try:
        parsed = feedmod.parse_feed(response["body"], resolved)
    except Exception as exc:  # noqa: BLE001 - an HTML page: look for the feeds it names
        parsed = None
        html_text = response["body"].decode("utf-8", "replace")
        for candidate in feedmod.discover_feed_urls(html_text, resolved):
            try:
                response = http_get(candidate, timeout=12)
                parsed = feedmod.parse_feed(response["body"], response["url"] or candidate)
                resolved = response["url"] or candidate
                break
            except Exception:  # noqa: BLE001 - try the next candidate
                continue
        if parsed is None:
            raise FetchError(f"not a feed and discovery failed: {exc}") from exc

    feed_id = store.add_feed(
        resolved,
        title or parsed["title"] or urlparse(resolved).netloc,
        parsed["site"] or resolved,
        folder.strip(),
    )
    feed = store.feed(feed_id)
    assert feed is not None
    try:
        store_feed_icon(store, feed, parsed.get("icon") or "")
    except Exception:  # noqa: BLE001 - icons are cosmetic
        pass
    result = refresh_feed(store, feed, int(store.prefs().get("max_items_per_feed", 300)),
                          response)
    return {"id": feed_id, "url": resolved, "title": feed["title"], "refresh": result}


# ------------------------------------------------------------------ extraction
def _article_from_html(html_text: str, base_url: str, budget: list[int]) -> dict[str, Any]:
    def hook(url: str) -> str:
        if budget[0] <= 0:
            return ""
        local = cache_image(url)
        if local:
            budget[0] -= 1
            return local
        return ""

    return readability.extract(html_text, base_url, image_hook=hook)


def extract_item(store: Store, item: dict[str, Any], force: bool = False) -> dict[str, Any]:
    """Populate item blocks from the article page, falling back to feed content."""
    if item.get("blocks") and not force and item.get("extract_state") == "ok":
        return item

    budget = [IMAGE_BUDGET_PER_ARTICLE]
    best: dict[str, Any] | None = None
    state = "failed"
    if item.get("url"):
        try:
            page = http_get(item["url"], timeout=18, max_bytes=MAX_PAGE_BYTES)
            ctype = page["headers"].get("content-type", "").lower()
            if "html" in ctype or ctype == "":
                candidate = _article_from_html(page["body"].decode("utf-8", "replace"), item["url"], budget)
                best = candidate
                state = "ok" if candidate["word_count"] >= EXTRACT_MIN_WORDS else "partial"
        except FetchError:
            pass

    if best is None or best["word_count"] < EXTRACT_MIN_WORDS:
        # Fall back to whatever the feed shipped (content:encoded is often full text).
        feed_html = item.get("content") or ""
        if feed_html:
            fed = _article_from_html(feed_html, item.get("url") or "", budget)
            if best is None or fed["word_count"] > best["word_count"]:
                best, state = fed, "feed"
    if best is None:
        blocks = [{"type": "paragraph", "runs": [{"text": item.get("summary") or "No content available.",
                                                  "b": False, "i": False, "href": "", "mono": False}]}]
        store.set_blocks(item["id"], blocks, 0, item.get("image", ""), "failed")
        return {**item, "blocks": json.dumps(blocks), "word_count": 0, "extract_state": "failed"}

    words = best["word_count"]
    store.set_blocks(item["id"], best["blocks"], words, best.get("hero") or item.get("image", ""), state)
    refreshed = store.item(item["id"])
    return refreshed or item
