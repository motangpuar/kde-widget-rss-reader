"""HTTP JSON API on 127.0.0.1 for the Plasma widget."""

from __future__ import annotations

import json
import mimetypes
import os
import queue
import socket
import socketserver
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable
from urllib.parse import parse_qs, urlparse

from . import config
from . import fetch as fetchmod
from . import feeds as feedmod
from .config import DEFAULT_IDLE_EXIT, DEFAULT_PORT, VERSION
from .db import Store

CLIENT_HEADER = "x-knews-client"
ACCESS_LOG = os.environ.get("KNEWS_ACCESS_LOG") == "1"
ALLOWED_HOSTS = {"127.0.0.1", "localhost", "[::1]"}


def save_opml(store: Store, raw_path: str) -> dict[str, Any]:
    """Write an OPML export, falling back to the data dir when the target is read-only.

    The daemon runs under systemd with ``ProtectHome=read-only``, so a save dialog can
    legitimately point at a path the unit may not write. The export still lands somewhere
    the user can find, and the reply says which path was actually used.
    """
    raw = str(raw_path or "").strip()
    if not raw:
        raise ValueError("path required")
    target = Path(os.path.expanduser(raw))
    if not target.is_absolute():
        raise ValueError("absolute path required")
    if target.suffix.lower() not in (".opml", ".xml"):
        target = target.with_suffix(".opml")

    feeds = store.feeds()
    payload = feedmod.build_opml(feeds).encode()
    fallback = False
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        scratch = target.with_name(target.name + ".tmp")
        scratch.write_bytes(payload)
        scratch.replace(target)
    except OSError:
        fallback = True
        exports = config.data_dir() / "exports"
        exports.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y%m%d-%H%M%S")
        target = exports / f"news-curator-{stamp}.opml"
        target.write_bytes(payload)

    return {"ok": True, "path": str(target), "requested": raw, "fallback": fallback,
            "bytes": len(payload), "feeds": len(feeds)}


class RefreshManager:
    """Runs one refresh at a time, several feeds in parallel, with progress for UI polling."""

    WORKERS = 6

    def __init__(self, store: Store) -> None:
        self.store = store
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self.state: dict[str, Any] = {"running": False, "done": 0, "total": 0,
                                      "new": 0, "errors": [], "finished": 0}

    def start(self, feed_id: int | None = None,
              feeds: list[dict[str, Any]] | None = None) -> bool:
        if feeds is None:
            feeds = self.store.feeds(enabled_only=True) if feed_id is None else [self.store.feed(feed_id)]
        feeds = [f for f in feeds if f]
        if not feeds:
            return False
        with self._lock:
            if self.state["running"]:
                return False
            self.state = {"running": True, "done": 0, "total": len(feeds), "new": 0,
                          "errors": [], "finished": 0}
        self._thread = threading.Thread(target=self._run, args=(feeds,), daemon=True)
        self._thread.start()
        return True

    def _run(self, feeds: list[dict[str, Any]]) -> None:
        try:
            max_items = int(self.store.prefs().get("max_items_per_feed", 300))
            jobs: queue.SimpleQueue[dict[str, Any]] = queue.SimpleQueue()
            for feed in feeds:
                jobs.put(feed)
            # Plain daemon threads: the interpreter joins ThreadPoolExecutor workers at exit, so a
            # slow site would hold up the daemon's shutdown.
            workers = [threading.Thread(target=self._work, args=(jobs, max_items), daemon=True)
                       for _ in range(min(self.WORKERS, len(feeds)))]
            for worker in workers:
                worker.start()
            for worker in workers:
                worker.join()
        finally:
            # A flag left True blocks every later refresh until the daemon restarts.
            self.state["finished"] = time.time()
            self.state["running"] = False

    def _work(self, jobs: queue.SimpleQueue[dict[str, Any]], max_items: int) -> None:
        while True:
            try:
                feed = jobs.get_nowait()
            except queue.Empty:
                return
            result = self._refresh_one(feed, max_items)
            with self._lock:
                self.state["done"] += 1
                self.state["new"] += int(result.get("new") or 0)
                if not result.get("ok"):
                    self.state["errors"].append(f"{result['feed']}: {result.get('error')}")

    def _refresh_one(self, feed: dict[str, Any], max_items: int) -> dict[str, Any]:
        """Refresh one feed; an unexpected error is that feed's result, not the run's end."""
        name = feed["title"] or feed["url"]
        try:
            return fetchmod.refresh_feed(self.store, feed, max_items)
        except Exception as exc:  # noqa: BLE001 - one bad feed must not stop the others
            if self.store.feed(feed["id"]) is None:
                return {"feed": name, "ok": True, "new": 0}  # deleted during the refresh
            error = f"{type(exc).__name__}: {exc}"
            # Stamp last_fetch too, or the feed stays due and is retried every 30 s.
            self.store.update_feed(feed["id"], last_fetch=time.time(), last_error=error[:300])
            return {"feed": name, "ok": False, "error": error}


class IconRepair:
    """Re-discover feed icons in the background, one feed at a time.

    The stored favicon can be wrong: it may come from ``/favicon.ico`` while the site declares a
    proper logo, or it may predate ICO support. Repair re-runs the full browser-order discovery
    (declared icons first) and replaces the file URI.
    """

    def __init__(self, store: Store) -> None:
        self.store = store
        self._thread: threading.Thread | None = None
        self.state: dict[str, Any] = {"running": False, "done": 0, "total": 0, "updated": 0,
                                      "finished": 0}

    def start(self) -> bool:
        if self.state["running"]:
            return False
        feeds = self.store.feeds()
        if not feeds:
            return False
        self.state = {"running": True, "done": 0, "total": len(feeds), "updated": 0,
                      "finished": 0}
        self._thread = threading.Thread(target=self._run, args=(feeds,), daemon=True,
                                        name="knewsd-icons")
        self._thread.start()
        return True

    def _run(self, feeds: list[dict[str, Any]]) -> None:
        for feed in feeds:
            try:
                before = feed.get("icon") or ""
                declared, fallbacks = fetchmod.icon_attempts(feed, deep=True)
                # Never downgrade: a site that declares icons gets those, and when it declares
                # none (unreachable, rate limited) an existing icon is kept instead of being
                # replaced by a /favicon.ico guess. Only a feed with no icon tries the guesses.
                targets = declared if declared else ([] if before else fallbacks)
                after = fetchmod.try_icon_sources(self.store, feed["id"], targets)
                if after and after != before:
                    self.state["updated"] += 1
            except Exception:  # noqa: BLE001 - one bad site must not stop the repair
                pass
            self.state["done"] += 1
        self.state["running"] = False
        self.state["finished"] = time.time()


class Api:
    def __init__(self, store: Store) -> None:
        self.store = store
        self.refresh = RefreshManager(store)
        self.icons = IconRepair(store)

    # ------------------------------------------------------------ serialisers
    def storage(self) -> dict[str, int]:
        images = 0
        folder = fetchmod.cache_dir() / "images"
        try:
            for path in folder.iterdir():
                try:
                    images += path.stat().st_size
                except OSError:
                    continue
        except OSError:
            pass
        return {**self.store.storage(), "images_bytes": images}

    def state(self) -> dict[str, Any]:
        feeds = self.store.feeds()
        return {
            "feeds": feeds,
            "folders": self.store.folders(),
            "counts": self.store.counts(),
            # Starred ids, so a client that only polls state can keep its star buttons honest
            # without reloading the whole list after another instance toggles a star.
            "stars": self.store.starred_ids(),
            "prefs": self.store.prefs(),
            "refresh": self.refresh.state,
            "icons": self.icons.state,
            "export_dir": str(Path.home() / "Downloads"),
            "version": VERSION,
        }

    def discover(self, query: dict[str, list[str]]) -> dict[str, Any]:
        """Resolve an address typed by the user into candidate feeds."""
        address = (query.get("url") or [""])[0]
        known = {feed["url"]: feed["title"] for feed in self.store.feeds()}
        try:
            result = fetchmod.discover(address)
        except fetchmod.FetchError as exc:
            return {"ok": False, "url": address, "candidates": [], "message": str(exc)}
        for candidate in result["candidates"]:
            candidate["existing"] = candidate["url"] in known
            if candidate["existing"]:
                candidate["title"] = candidate["title"] or known[candidate["url"]]
        result["ok"] = True
        return result

    def probe_urls(self, urls: list[Any], limit: int = 50) -> list[dict[str, Any]]:
        """Validate a list of addresses in parallel; never raises for bad input."""
        cleaned: list[str] = []
        for raw in urls or []:
            text = str(raw or "").strip()
            if text and text not in cleaned:
                cleaned.append(text)
        cleaned = cleaned[:limit]
        if not cleaned:
            return []
        known = {feed["url"]: feed["title"] for feed in self.store.feeds()}
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(fetchmod.probe, cleaned))
        for item in results:
            item["existing"] = item["url"] in known
            if item["existing"]:
                item["title"] = item["title"] or known[item["url"]]
        return results

    def add_feeds(self, entries: list[dict[str, str]]) -> list[dict[str, Any]]:
        """Follow several addresses in parallel; one result per entry, in order."""
        def add(entry: dict[str, str]) -> dict[str, Any]:
            try:
                return fetchmod.add_feed(self.store, entry["url"], entry.get("folder", ""),
                                         entry.get("title", ""))
            except Exception as exc:  # noqa: BLE001 - report per address
                return {"url": entry["url"], "error": str(exc)}

        with ThreadPoolExecutor(max_workers=6) as pool:
            return list(pool.map(add, entries))

    def item_list(self, query: dict[str, list[str]]) -> dict[str, Any]:
        def one(name: str, default: str = "") -> str:
            return (query.get(name) or [default])[0]

        feed_id = one("feed")
        view = one("view", "unread")
        limit = min(max(int(one("limit", "120") or 120), 1), 400)
        offset = max(int(one("offset", "0") or 0), 0)
        published, _, last_id = one("before").partition(",")
        rows, total = self.store.items(
            feed_id=int(feed_id) if feed_id else None,
            folder=one("folder") or None,
            view=view,
            query=one("q"),
            limit=limit + 1,  # one extra row tells whether another page exists
            offset=offset,
            before=(float(published), int(last_id)) if published else None,
        )
        more = len(rows) > limit
        rows = rows[:limit]
        for row in rows:
            row["thumb"] = bool(row.pop("image", ""))
        return {"items": rows, "total": total, "offset": offset, "more": more}

    def item_detail(self, query: dict[str, list[str]]) -> dict[str, Any]:
        item_id = int((query.get("id") or ["0"])[0])
        item = self.store.item(item_id)
        if not item:
            raise KeyError("item not found")
        mark_read = (query.get("read") or ["0"])[0] == "1"
        if mark_read and not item["read"]:
            self.store.set_item_flags(item_id, read=True)
            item["read"] = 1
        needs_extract = not item.get("blocks") or (query.get("force") or ["0"])[0] == "1"
        if needs_extract:
            item = fetchmod.extract_item(self.store, item, force=(query.get("force") or ["0"])[0] == "1")
        blocks = item.get("blocks")
        item["blocks"] = json.loads(blocks) if isinstance(blocks, str) else (blocks or [])
        item["feed_link"] = item.get("feed_site") or ""
        item.pop("content", None)
        item["unread_total"] = self.store.counts()["unread"]
        return item

    def thumb_bytes(self, query: dict[str, list[str]]) -> tuple[bytes, str] | None:
        item_id = int((query.get("id") or ["0"])[0])
        item = self.store.item(item_id)
        if not item:
            return None
        source = item.get("image") or ""
        if not source:
            return None
        local = fetchmod.cache_image(source)
        if not local:
            return None
        path = Path(urlparse(local).path)
        try:
            blob = path.read_bytes()
        except OSError:
            return None
        ctype = mimetypes.guess_type(path.name)[0] or "image/jpeg"
        return blob, ctype


class Runtime:
    """Process-wide state shared by every listener: request clock, endpoint, shutdown.

    One daemon may serve the same API over several transports at once (loopback TCP for the
    widget, a unix socket for tooling). They share this object, so idleness and shutdown are
    properties of the process, not of one socket.
    """

    def __init__(self, idle_exit: int = DEFAULT_IDLE_EXIT,
                 clock: Callable[[], float] = time.monotonic) -> None:
        # ``started`` is wall clock (a human reads it in /api/health); idleness is measured on
        # ``clock``, which defaults to CLOCK_MONOTONIC. CLOCK_REALTIME keeps advancing while the
        # machine is suspended and jumps on NTP steps, so a laptop that slept for three hours
        # looked idle for three hours and the reaper killed a daemon whose client was on screen.
        self.started = time.time()
        self.clock = clock
        self.last_request = self.clock()
        self.idle_exit = max(0, int(idle_exit))
        self.transport = "port"
        self.port = 0
        self.socket = ""
        self.servers: list[ThreadingHTTPServer] = []
        # One Api for every listener, so refresh and icon jobs have a single progress state.
        self.api: Api | None = None
        self.stopped = threading.Event()

    def touch(self) -> None:
        self.last_request = self.clock()

    def idle_for(self) -> float:
        """Seconds of *running* time without a request; suspend time does not count."""
        return max(0.0, self.clock() - self.last_request)

    def endpoint(self) -> dict[str, Any]:
        return {
            "ok": True,
            "version": VERSION,
            "pid": os.getpid(),
            "transport": self.transport,
            "port": self.port,
            "socket": self.socket,
            "url": f"http://127.0.0.1:{self.port}" if self.port else "",
            "idle_exit": self.idle_exit,
            "started": int(self.started),
        }

    def published_identity(self) -> bool:
        """True while ``endpoint.json`` still describes this process."""
        try:
            data = json.loads(config.endpoint_path().read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return False
        try:
            return int(data.get("pid") or -1) == os.getpid()
        except (TypeError, ValueError):
            return False

    def publish(self) -> None:
        """Publish the endpoint so clients (and the widget) can find this process."""
        target = config.endpoint_path()
        tmp = target.with_name(target.name + ".tmp")
        try:
            tmp.write_text(json.dumps(self.endpoint(), indent=1) + "\n")
            tmp.replace(target)
        except OSError:
            pass

    def unpublish(self) -> None:
        try:
            current = json.loads(config.endpoint_path().read_text())
        except (OSError, ValueError):
            return
        if current.get("pid") == os.getpid():
            try:
                config.endpoint_path().unlink()
            except OSError:
                pass

    def stop(self) -> None:
        """Ask every listener to leave serve_forever; safe to call more than once."""
        if self.stopped.is_set():
            return
        self.stopped.set()
        for server in list(self.servers):
            threading.Thread(target=server.shutdown, daemon=True).start()


class IdleWatchdog(threading.Thread):
    """Exit when nobody has talked to us for ``idle_exit`` seconds.

    This is the invariant that makes an orphaned backend impossible: however the client died
    (crash, kill -9, widget removed, package uninstalled) the process reaps itself.
    """

    def __init__(self, runtime: Runtime) -> None:
        super().__init__(daemon=True, name="knewsd-idle")
        self.runtime = runtime

    def run(self) -> None:
        interval = 2.0 if self.runtime.idle_exit <= 30 else 5.0
        while not self.runtime.stopped.wait(interval):
            if not self.runtime.published_identity():
                # The runtime directory was removed under us (session teardown, logind cleanup):
                # our listener is unreachable and no client can ever find us again. Exit instead
                # of lingering as an orphan that still refreshes the database.
                print("knewsd: published endpoint disappeared, exiting", flush=True)
                self.runtime.stop()
                return
            idle = self.runtime.idle_for()
            if idle >= self.runtime.idle_exit:
                print(f"knewsd: idle for {idle:.0f}s (limit {self.runtime.idle_exit}s), exiting",
                      flush=True)
                self.runtime.stop()
                return


class UnixHTTPServer(ThreadingHTTPServer):
    """HTTP over AF_UNIX with the same handler as the TCP listener."""

    address_family = socket.AF_UNIX
    daemon_threads = True

    def server_bind(self) -> None:
        # HTTPServer.server_bind assumes a (host, port) tuple; a unix address is a path.
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = 0


class Handler(BaseHTTPRequestHandler):
    server_version = f"knewsd/{VERSION}"
    protocol_version = "HTTP/1.1"
    api: Api  # type: ignore[assignment]
    runtime: Runtime  # type: ignore[assignment]

    # -------------------------------------------------------------- plumbing
    def address_string(self) -> str:
        """Peer label for the access log.

        ``BaseHTTPRequestHandler.address_string`` reads ``client_address[0]``, which raises
        IndexError for an AF_UNIX peer (the address is empty). An exception in logging must never
        break a request, so this returns a stable label instead.
        """
        if getattr(self.connection, "family", None) == socket.AF_UNIX:
            return "unix"
        address = getattr(self, "client_address", "")
        if isinstance(address, str):
            return address or "unknown"
        try:
            return str(address[0])
        except (IndexError, TypeError):
            return "unknown"

    def log_message(self, fmt: str, *args: Any) -> None:  # quieter logs
        if not ACCESS_LOG:
            return
        try:
            sys.stderr.write("request %s - %s\n" % (self.address_string(), fmt % args))
            sys.stderr.flush()
        except Exception:  # noqa: BLE001 - logging must never take a request down
            pass

    def _host_ok(self) -> bool:
        host = (self.headers.get("Host") or "").split(":")[0]
        if not host:
            # A TCP peer always sends Host; a unix-socket peer may omit it.
            return getattr(self.connection, "family", None) == socket.AF_UNIX
        return host in ALLOWED_HOSTS

    def _send(self, status: int, payload: Any, ctype: str = "application/json",
              extra: dict[str, str] | None = None) -> None:
        body = payload if isinstance(payload, bytes) else json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _error(self, status: int, message: str) -> None:
        self._send(status, {"error": message})

    def _guard(self, mutating: bool) -> bool:
        if not self._host_ok():
            self._error(403, "bad host")
            return False
        if self.headers.get("Origin"):
            self._error(403, "browser origins are not allowed")
            return False
        if mutating and (self.headers.get(CLIENT_HEADER) or "") != "plasma":
            self._error(403, "missing client header")
            return False
        return True

    def _body(self) -> dict[str, Any]:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            return {}
        if length <= 0:
            return {}
        raw = self.rfile.read(min(length, 4 << 20))
        try:
            data = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return {}
        return data if isinstance(data, dict) else {}

    # ----------------------------------------------------------------- verbs
    def do_GET(self) -> None:  # noqa: N802
        self.runtime.touch()
        if not self._guard(False):
            return
        parsed = urlparse(self.path)
        query = parse_qs(parsed.query)
        route = parsed.path
        try:
            if route == "/api/health":
                self._send(200, {**self.runtime.endpoint(), **self.api.store.counts()})
            elif route == "/api/state":
                self._send(200, self.api.state())
            elif route == "/api/items":
                self._send(200, self.api.item_list(query))
            elif route == "/api/item":
                self._send(200, self.api.item_detail(query))
            elif route == "/api/thumb":
                result = self.api.thumb_bytes(query)
                if not result:
                    self._error(404, "no thumbnail")
                else:
                    self._send(200, result[0], result[1])
            elif route == "/api/discover":
                self._send(200, self.api.discover(query))
            elif route == "/api/validate":
                results = self.api.probe_urls([(query.get("url") or [""])[0]])
                self._send(200, results[0] if results
                           else {"url": "", "ok": False, "error": "no url given"})
            elif route == "/api/storage":
                self._send(200, self.api.storage())
            elif route == "/api/refresh/status":
                self._send(200, self.api.refresh.state)
            elif route == "/api/opml":
                feeds = self.api.store.feeds()
                body = feedmod.build_opml(feeds).encode()
                self._send(200, body, "text/xml; charset=utf-8",
                           {"Content-Disposition": 'attachment; filename="news-curator.opml"'})
            else:
                self._error(404, "unknown route")
        except KeyError as exc:
            self._error(404, str(exc))
        except (ValueError, TypeError) as exc:
            self._error(400, str(exc))
        except Exception as exc:  # noqa: BLE001
            self._error(500, f"{type(exc).__name__}: {exc}")

    def do_POST(self) -> None:  # noqa: N802
        self.runtime.touch()
        if not self._guard(True):
            return
        parsed = urlparse(self.path)
        query = parse_qs(parsed.query)
        body = self._body()
        route = parsed.path
        store = self.api.store
        try:
            if route == "/api/feeds":
                url = str(body.get("url") or "").strip()
                result = fetchmod.add_feed(store, url, str(body.get("folder") or ""),
                                           str(body.get("title") or ""))
                self._send(200, {"ok": True, "feed": result, "state": self.api.state()})
            elif route == "/api/validate":
                urls = body.get("urls")
                if urls is None:
                    urls = [body.get("url") or ""]
                if isinstance(urls, str):
                    urls = [urls]
                self._send(200, {"results": self.api.probe_urls(list(urls))})
            elif route == "/api/feeds/bulk":
                folder = str(body.get("folder") or "")
                urls = body.get("urls")
                if isinstance(urls, str):
                    urls = [urls]
                wanted = [url for raw in list(urls or [])[:50] if (url := str(raw or "").strip())]
                added = self.api.add_feeds([{"url": url, "folder": folder} for url in wanted])
                results = [{"url": url, "ok": False, "error": feed["error"]} if "error" in feed
                           else {"url": url, "ok": True, "feed": feed}
                           for url, feed in zip(wanted, added)]
                self._send(200, {"ok": True,
                                 "added": len([r for r in results if r["ok"]]),
                                 "results": results,
                                 "state": self.api.state()})
            elif route == "/api/feeds/move":
                ids = body.get("ids")
                if not isinstance(ids, list):
                    self._send(400, {"error": "ids must be a list"})
                    return
                folder = str(body.get("folder") or "").strip()
                cleaned = []
                for raw in ids:
                    try:
                        cleaned.append(int(raw))
                    except (TypeError, ValueError):
                        self._send(400, {"error": "ids must be integers"})
                        return
                known = {f["id"] for f in store.feeds()}
                missing = [i for i in cleaned if i not in known]
                if missing:
                    self._send(404, {"error": f"no such feed: {missing[0]}"})
                    return
                moved = store.move_feeds(cleaned, folder)
                self._send(200, {"ok": True, "moved": moved, "folder": folder,
                                 "state": self.api.state()})
            elif route == "/api/feeds/delete-all":
                # Explicit consent in the body: a stray request must not empty the database.
                if body.get("confirm") is not True:
                    self._send(400, {"error": "send {\"confirm\": true} to delete every feed"})
                    return
                before = store.storage()["db_bytes"]
                removed = store.delete_all_feeds()
                images = 0
                if store.path == str(config.data_dir() / "curator.db"):
                    try:
                        images = fetchmod.sweep_images(store, max_age=0)
                    except OSError:
                        images = 0
                self._send(200, {"ok": True, "removed": removed, "images": images,
                                 "before": before, "storage": self.api.storage(),
                                 "state": self.api.state()})
            elif route == "/api/feeds/delete":
                store.delete_feed(int(body.get("id") or 0))
                self._send(200, self.api.state())
            elif route == "/api/feeds/update":
                feed_id = int(body.get("id") or 0)
                feed = store.feed(feed_id)
                if feed is None:
                    self._send(404, {"error": "no such feed"})
                    return
                new_url = str(body.get("url") or "").strip()
                folder = body.get("folder")
                folder = None if folder is None else str(folder).strip()
                title = str(body.get("title") or "").strip()
                if new_url and new_url != feed["url"]:
                    try:
                        changed = fetchmod.change_url(store, feed_id, new_url, title, folder)
                    except fetchmod.FetchError as exc:
                        self._send(400, {"error": str(exc)})
                        return
                    self.api.refresh.start(feeds=[store.feed(feed_id)])
                    self._send(200, {**self.api.state(), "feed": changed["feed"],
                                     "entries": changed["entries"]})
                    return
                allowed: dict[str, Any] = {}
                if title:
                    allowed["title"] = title
                if folder is not None:
                    allowed["folder"] = folder
                if "enabled" in body:
                    allowed["enabled"] = 1 if body["enabled"] else 0
                if not allowed:
                    self._send(400, {"error": "nothing to change"})
                    return
                try:
                    store.update_feed(feed_id, **allowed)
                except ValueError as exc:
                    self._send(400, {"error": str(exc)})
                    return
                self._send(200, {**self.api.state(), "feed": store.feed(feed_id)})
            elif route == "/api/item":
                item_id = int(body.get("id") or 0)
                read = body.get("read")
                starred = body.get("starred")
                progress = body.get("progress")
                if progress is not None and not isinstance(progress, (int, float)):
                    self._send(400, {"error": "progress must be a number"})
                    return
                store.set_item_flags(item_id, None if read is None else bool(read),
                                     None if starred is None else bool(starred),
                                     None if progress is None else int(progress))
                self._send(200, {"ok": True, "counts": store.counts()})
            elif route == "/api/clean":
                days = body.get("days", 30)
                if not isinstance(days, (int, float)) or days < 0:
                    self._send(400, {"error": "days must be a number of days, 0 or more"})
                    return
                before = store.storage()["db_bytes"]
                removed = store.clean(days)
                images = 0
                if store.path == str(config.data_dir() / "curator.db"):
                    # Only the user's own database knows which cached images are still in use.
                    try:
                        images = fetchmod.sweep_images(store, max_age=0)
                    except OSError:
                        images = 0
                self._send(200, {"ok": True, "removed": removed, "images": images,
                                 "before": before, "storage": self.api.storage(),
                                 "state": self.api.state()})
            elif route == "/api/mark-all":
                feed_id = body.get("feed")
                folder = body.get("folder")
                ids = store.mark_all_read(int(feed_id) if feed_id else None, folder or None,
                                          str(body.get("q") or ""))
                self._send(200, {"ok": True, "changed": len(ids), "ids": ids,
                                 "state": self.api.state()})
            elif route == "/api/mark-unread":
                feed_id = body.get("feed")
                folder = body.get("folder")
                ids = body.get("ids")
                if ids is not None and not isinstance(ids, list):
                    self._send(400, {"error": "ids must be a list"})
                    return
                changed = store.mark_unread(int(feed_id) if feed_id else None,
                                            folder or None,
                                            None if ids is None else [int(i) for i in ids])
                self._send(200, {"ok": True, "changed": changed, "state": self.api.state()})
            elif route == "/api/icons/refresh":
                started = self.api.icons.start()
                self._send(200, {"started": started, "status": self.api.icons.state})
            elif route == "/api/refresh":
                feed_id = body.get("feed")
                started = self.api.refresh.start(int(feed_id) if feed_id else None)
                self._send(200, {"started": started, "status": self.api.refresh.state})
            elif route == "/api/prefs":
                prefs = body.get("prefs") or {}
                self._send(200, {"prefs": store.set_prefs(dict(prefs)) if isinstance(prefs, dict) else store.prefs()})
            elif route == "/api/shutdown":
                # Answer first, then leave; the client needs the reply to prove a clean stop.
                self._send(200, {"ok": True, "stopping": True, "pid": os.getpid()})
                self.wfile.flush()
                threading.Timer(0.2, self.runtime.stop).start()
            elif route == "/api/opml":
                text = str(body.get("opml") or "")
                added = self.api.add_feeds(feedmod.parse_opml(text))
                self._send(200, {"ok": True, "imported": added, "state": self.api.state()})
            elif route == "/api/opml/save":
                self._send(200, save_opml(store, str(body.get("path") or "")))
            elif route == "/api/extract":
                item_id = int(body.get("id") or 0)
                item = store.item(item_id)
                if not item:
                    raise KeyError("item not found")
                item = fetchmod.extract_item(store, item, force=True)
                blocks = item.get("blocks")
                item["blocks"] = json.loads(blocks) if isinstance(blocks, str) else (blocks or [])
                item.pop("content", None)
                self._send(200, item)
            else:
                self._error(404, "unknown route")
        except KeyError as exc:
            self._error(404, str(exc))
        except fetchmod.FetchError as exc:
            self._error(400, str(exc))
        except (ValueError, TypeError) as exc:
            self._error(400, str(exc))
        except Exception as exc:  # noqa: BLE001
            self._error(500, f"{type(exc).__name__}: {exc}")


class AutoRefresher(threading.Thread):
    """Background refresh on the configured interval.

    ``feeds.last_fetch`` is wall clock, which moves without time passing: suspend, resume, NTP
    steps. The loop reads it once, to age a feed it has not seen before. From then on it ages the
    feed on the monotonic clock and restarts at zero whenever ``last_fetch`` changes, so only
    elapsed *running* time counts and a clock jump neither triggers nor delays a refresh.
    """

    def __init__(self, store: Store, manager: RefreshManager,
                 clock: Callable[[], float] = time.monotonic,
                 wall: Callable[[], float] = time.time,
                 stop: threading.Event | None = None) -> None:
        super().__init__(daemon=True, name="knewsd-refresh")
        self.store = store
        self.manager = manager
        self.clock = clock
        self.wall = wall
        self._stop = stop or threading.Event()
        # feed id -> (last_fetch, monotonic time at which the feed's age was zero)
        self._seen: dict[int, tuple[float, float]] = {}

    def due(self, feeds: list[dict[str, Any]], minutes: int) -> list[dict[str, Any]]:
        mono, wall = self.clock(), self.wall()
        seen: dict[int, tuple[float, float]] = {}
        for feed in feeds:
            fetched = float(feed["last_fetch"] or 0)
            known = self._seen.get(feed["id"])
            if known is None:
                known = (fetched, mono - max(0.0, wall - fetched))
            elif known[0] != fetched:
                known = (fetched, mono)
            seen[feed["id"]] = known
        self._seen = seen
        return [f for f in feeds if mono - seen[f["id"]][1] >= minutes * 60]

    def poll(self) -> None:
        minutes = int(self.store.prefs().get("refresh_minutes", 30) or 0)
        if minutes <= 0 or self.manager.state["running"]:
            return
        due = self.due(self.store.feeds(enabled_only=True), minutes)
        if due:
            self.manager.start(feeds=due)

    def run(self) -> None:
        while True:
            try:
                self.poll()
            except Exception:  # noqa: BLE001 - never let the loop die
                pass
            if self._stop.wait(30.0):
                return


def build_server(store: Store, host: str = "127.0.0.1", port: int = DEFAULT_PORT,
                 runtime: Runtime | None = None) -> ThreadingHTTPServer:
    runtime = runtime or Runtime()
    api = runtime.api = runtime.api or Api(store)
    handler = type("BoundHandler", (Handler,), {"api": api, "runtime": runtime})
    server = ThreadingHTTPServer((host, port), handler)
    server.daemon_threads = True
    server.api = api  # type: ignore[attr-defined]
    server.runtime = runtime  # type: ignore[attr-defined]
    runtime.port = server.server_address[1]
    runtime.servers.append(server)
    return server

def build_unix_server(store: Store, path: str, runtime: Runtime) -> ThreadingHTTPServer:
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists() or target.is_symlink():
        # A stale socket from a dead process is normal, and the file lock already proved
        # nobody else owns this path, so unlinking it is safe.
        try:
            target.unlink()
        except OSError:
            pass
    api = runtime.api = runtime.api or Api(store)
    handler = type("BoundHandler", (Handler,), {"api": api, "runtime": runtime})
    server = UnixHTTPServer(str(target), handler)
    server.daemon_threads = True
    server.api = api  # type: ignore[attr-defined]
    server.runtime = runtime  # type: ignore[attr-defined]
    try:
        os.chmod(target, 0o600)
    except OSError:
        pass
    runtime.socket = str(target)
    runtime.servers.append(server)
    return server


def serve(store: Store, host: str = "127.0.0.1", port: int = DEFAULT_PORT,
          socket_path: str | None = None, idle_exit: int = DEFAULT_IDLE_EXIT) -> Runtime:
    """Serve the API until shutdown; ``port=0`` binds an ephemeral loopback port.

    ``socket_path`` adds a unix listener next to the loopback one. QML cannot open unix
    sockets, so a socket-mode daemon still needs a loopback channel; its ephemeral port is
    published in ``endpoint.json``. Socket mode is therefore ``port=0 --socket PATH``.
    """
    runtime = Runtime(idle_exit)
    runtime.transport = "socket" if socket_path else "port"
    primary = build_server(store, host, port, runtime)
    if socket_path:
        build_unix_server(store, socket_path, runtime)
    runtime.publish()
    AutoRefresher(store, primary.api.refresh, stop=runtime.stopped).start()  # type: ignore[attr-defined]
    if store.path == str(config.data_dir() / "curator.db"):
        # Only the user's own database knows which cached images are still in use.
        threading.Thread(target=fetchmod.sweep_images, args=(store,), daemon=True,
                         name="knewsd-sweep").start()
    if runtime.idle_exit:
        IdleWatchdog(runtime).start()
    for server in runtime.servers[1:]:
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.5},
                         daemon=True).start()
    try:
        primary.serve_forever(poll_interval=0.5)
    finally:
        for server in runtime.servers:
            server.server_close()
        runtime.unpublish()
        if socket_path:
            try:
                Path(socket_path).unlink()
            except OSError:
                pass
    return runtime


class Client:
    """Tiny blocking client for the daemon's own transports (used by probes and shutdown).

    Deliberately httplib-free so a unix socket path and a loopback port behave identically,
    and so bootstrap.sh needs no curl, no socat and no extra dependency on the host.
    """

    def __init__(self, port: int = 0, socket_path: str = "", timeout: float = 3.0) -> None:
        self.port = int(port or 0)
        self.socket_path = str(socket_path or "")
        self.timeout = timeout

    def _connect(self) -> tuple[socket.socket, str]:
        if self.socket_path:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(self.timeout)
            try:
                sock.connect(self.socket_path)
            except OSError:
                sock.close()
                raise
            return sock, "localhost"
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.settimeout(self.timeout)
        try:
            sock.connect(("127.0.0.1", self.port))
        except OSError:
            sock.close()
            raise
        return sock, f"127.0.0.1:{self.port}"

    def request(self, method: str, route: str, body: dict[str, Any] | None = None,
                client: bool = False) -> dict[str, Any] | None:
        payload = b""
        headers = [f"{method} {route} HTTP/1.1", "Connection: close", "Accept: application/json"]
        if body is not None:
            payload = json.dumps(body).encode()
            headers.append("Content-Type: application/json")
            headers.append(f"Content-Length: {len(payload)}")
        if client:
            headers.append(f"{CLIENT_HEADER}: plasma")
        try:
            sock, host = self._connect()
        except OSError:
            return None
        headers.append(f"Host: {host}")
        blob = ("\r\n".join(headers) + "\r\n\r\n").encode() + payload
        try:
            sock.sendall(blob)
            chunks = []
            while True:
                part = sock.recv(65536)
                if not part:
                    break
                chunks.append(part)
        except OSError:
            return None
        finally:
            sock.close()
        raw = b"".join(chunks)
        head, _, data = raw.partition(b"\r\n\r\n")
        status_line = head.split(b"\r\n", 1)[0]
        try:
            status = int(status_line.split()[1])
        except (IndexError, ValueError):
            return None
        if b"transfer-encoding: chunked" in head.lower():
            out, rest = b"", data
            while rest:
                line, _, rest = rest.partition(b"\r\n")
                try:
                    size = int(line.strip() or b"0", 16)
                except ValueError:
                    return None
                if size == 0:
                    break
                out += rest[:size]
                rest = rest[size + 2:]
            data = out
        try:
            parsed = json.loads(data)
        except ValueError:
            parsed = None
        if isinstance(parsed, dict):
            parsed.setdefault("status", status)
            return parsed
        return {"status": status}

    def health(self) -> dict[str, Any] | None:
        reply = self.request("GET", "/api/health")
        if not reply or reply.get("status") != 200 or not reply.get("ok"):
            return None
        return reply

    def shutdown(self) -> bool:
        reply = self.request("POST", "/api/shutdown", {}, client=True)
        return bool(reply and reply.get("status") == 200 and reply.get("stopping"))

def read_endpoint() -> dict[str, Any]:
    """Return the endpoint this session's daemon published, if any."""
    try:
        data = json.loads(config.endpoint_path().read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}
