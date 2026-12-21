"""SQLite persistence for feeds, items and preferences."""

from __future__ import annotations

import json
import os
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Iterable

from .config import PREF_DEFAULTS

SCHEMA = """
CREATE TABLE IF NOT EXISTS feeds (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    url          TEXT NOT NULL UNIQUE,
    site         TEXT NOT NULL DEFAULT '',
    title        TEXT NOT NULL DEFAULT '',
    folder       TEXT NOT NULL DEFAULT '',
    etag         TEXT,
    last_modified TEXT,
    last_fetch   REAL NOT NULL DEFAULT 0,
    last_error   TEXT,
    icon         TEXT NOT NULL DEFAULT '',
    enabled      INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE IF NOT EXISTS items (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    feed_id      INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
    guid         TEXT NOT NULL,
    url          TEXT NOT NULL DEFAULT '',
    title        TEXT NOT NULL DEFAULT '',
    author       TEXT NOT NULL DEFAULT '',
    summary      TEXT NOT NULL DEFAULT '',
    content      TEXT NOT NULL DEFAULT '',
    published    REAL NOT NULL DEFAULT 0,
    fetched      REAL NOT NULL DEFAULT 0,
    read         INTEGER NOT NULL DEFAULT 0,
    starred      INTEGER NOT NULL DEFAULT 0,
    blocks       TEXT,
    word_count   INTEGER NOT NULL DEFAULT 0,
    image        TEXT NOT NULL DEFAULT '',
    extract_state TEXT NOT NULL DEFAULT 'none',
    progress     INTEGER NOT NULL DEFAULT 0,
    UNIQUE (feed_id, guid)
);
CREATE INDEX IF NOT EXISTS idx_items_feed_pub ON items (feed_id, published DESC);
CREATE INDEX IF NOT EXISTS idx_items_unread   ON items (read, published DESC);
CREATE INDEX IF NOT EXISTS idx_items_starred  ON items (starred, published DESC);
CREATE TABLE IF NOT EXISTS prefs (key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- Entries removed by a cleanup. A refresh skips them, or they would return as unread.
CREATE TABLE IF NOT EXISTS dropped (
    feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
    guid    TEXT NOT NULL,
    PRIMARY KEY (feed_id, guid)
) WITHOUT ROWID;
"""


class Store:
    def __init__(self, path: str | Path) -> None:
        self.path = str(path)
        self._lock = threading.RLock()
        self.db = sqlite3.connect(self.path, check_same_thread=False, timeout=15)
        self.db.row_factory = sqlite3.Row
        with self._lock:
            self.db.execute("PRAGMA journal_mode=WAL")
            self.db.execute("PRAGMA synchronous=NORMAL")
            self.db.execute("PRAGMA foreign_keys=ON")
            self.db.executescript(SCHEMA)
            self._migrate()
            self.db.commit()

    def _migrate(self) -> None:
        """Add columns introduced after a database was first created."""
        cols = {row[1] for row in self.db.execute("PRAGMA table_info(feeds)")}
        if "icon" not in cols:
            self.db.execute("ALTER TABLE feeds ADD COLUMN icon TEXT NOT NULL DEFAULT ''")
        item_cols = {row[1] for row in self.db.execute("PRAGMA table_info(items)")}
        if "progress" not in item_cols:
            self.db.execute("ALTER TABLE items ADD COLUMN progress INTEGER NOT NULL DEFAULT 0")
        # Undated items were stored as 0 before 1.11, which sorted them last and pruned them first.
        self.db.execute("UPDATE items SET published = fetched WHERE published <= 0")

    # ---------------------------------------------------------------- prefs
    def prefs(self) -> dict[str, Any]:
        out = dict(PREF_DEFAULTS)
        with self._lock:
            for row in self.db.execute("SELECT key, value FROM prefs"):
                try:
                    out[row["key"]] = json.loads(row["value"])
                except (TypeError, ValueError):
                    out[row["key"]] = row["value"]
        return out

    def set_prefs(self, values: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            for key, value in values.items():
                if key not in PREF_DEFAULTS:
                    continue
                self.db.execute(
                    "INSERT INTO prefs (key, value) VALUES (?, ?) "
                    "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    (key, json.dumps(value)),
                )
            self.db.commit()
        return self.prefs()

    # ---------------------------------------------------------------- feeds
    def feeds(self, enabled_only: bool = False) -> list[dict[str, Any]]:
        sql = "SELECT * FROM feeds"
        if enabled_only:
            sql += " WHERE enabled = 1"
        sql += " ORDER BY folder COLLATE NOCASE, title COLLATE NOCASE"
        with self._lock:
            rows = [dict(r) for r in self.db.execute(sql)]
        counts = self.unread_by_feed()
        for row in rows:
            row["unread"] = counts.get(row["id"], 0)
        return rows

    def feed(self, feed_id: int) -> dict[str, Any] | None:
        with self._lock:
            row = self.db.execute("SELECT * FROM feeds WHERE id = ?", (feed_id,)).fetchone()
        return dict(row) if row else None

    def feed_by_url(self, url: str) -> dict[str, Any] | None:
        with self._lock:
            row = self.db.execute("SELECT * FROM feeds WHERE url = ?", (url,)).fetchone()
        return dict(row) if row else None

    def add_feed(self, url: str, title: str, site: str, folder: str = "") -> int:
        with self._lock:
            self.db.execute(
                "INSERT INTO feeds (url, title, site, folder) VALUES (?, ?, ?, ?) "
                "ON CONFLICT(url) DO UPDATE SET title = CASE WHEN excluded.title <> '' "
                "THEN excluded.title ELSE feeds.title END, "
                "site = CASE WHEN excluded.site <> '' THEN excluded.site ELSE feeds.site END, "
                "folder = CASE WHEN excluded.folder <> '' THEN excluded.folder ELSE feeds.folder END",
                (url, title, site, folder),
            )
            self.db.commit()
            row = self.db.execute("SELECT id FROM feeds WHERE url = ?", (url,)).fetchone()
        return int(row["id"])

    def update_feed(self, feed_id: int, **fields: Any) -> None:
        allowed = {"url", "title", "folder", "site", "etag", "last_modified", "last_fetch",
                   "last_error", "enabled", "icon"}
        sets = {k: v for k, v in fields.items() if k in allowed}
        if not sets:
            return
        sql = "UPDATE feeds SET " + ", ".join(f"{k} = ?" for k in sets) + " WHERE id = ?"
        with self._lock:
            try:
                self.db.execute(sql, (*sets.values(), feed_id))
            except sqlite3.IntegrityError as exc:
                self.db.rollback()
                if "url" in str(exc):
                    raise ValueError("that address is already followed") from exc
                raise
            self.db.commit()

    def move_feeds(self, ids: list[int], folder: str) -> int:
        """Move several feeds into one folder in a single statement; returns rows touched."""
        wanted = [int(i) for i in ids if int(i) > 0]
        if not wanted:
            return 0
        placeholders = ", ".join("?" for _ in wanted)
        with self._lock:
            cur = self.db.execute(
                f"UPDATE feeds SET folder = ? WHERE id IN ({placeholders})",
                (str(folder or ""), *wanted),
            )
            self.db.commit()
        return int(cur.rowcount or 0)

    def delete_feed(self, feed_id: int) -> None:
        with self._lock:
            self.db.execute("DELETE FROM feeds WHERE id = ?", (feed_id,))
            self.db.commit()

    def unread_by_feed(self) -> dict[int, int]:
        with self._lock:
            rows = self.db.execute(
                "SELECT feed_id, COUNT(*) AS n FROM items WHERE read = 0 GROUP BY feed_id"
            ).fetchall()
        return {int(r["feed_id"]): int(r["n"]) for r in rows}

    # ---------------------------------------------------------------- items
    def upsert_items(self, feed_id: int, entries: list[dict[str, Any]], max_items: int) -> int:
        """Store one feed's entries in a single transaction; return how many are new.

        An entry without a date gets its arrival time, in feed order, so it sorts and prunes like
        a dated one. Later refreshes keep that first time.
        """
        now = time.time()
        rows = []
        for index, item in enumerate(entries):
            dated = float(item.get("published") or 0)
            rows.append({
                "feed_id": feed_id, "guid": item["guid"], "now": now,
                "published": dated if dated > 0 else now - index, "dated": dated > 0,
                **{key: item.get(key, "") for key in
                   ("url", "title", "author", "summary", "content", "image")},
            })
        if max_items > 0:
            # Entries past the limit would be inserted, pruned and re-inserted on every refresh.
            rows = sorted(rows, key=lambda row: -row["published"])[:max_items]
        current = [row["guid"] for row in rows]
        with self._lock:
            try:
                dropped = {r[0] for r in self.db.execute(
                    "SELECT guid FROM dropped WHERE feed_id = ?", (feed_id,))}
                if dropped:
                    rows = [row for row in rows if row["guid"] not in dropped]
                    # A guid that left the feed cannot come back; forget it.
                    self.db.execute(
                        f"DELETE FROM dropped WHERE feed_id = ? AND guid NOT IN "
                        f"({','.join('?' * len(current)) or 'NULL'})", (feed_id, *current))
                before = self._guids(feed_id)
                self.db.executemany(
                    """INSERT INTO items (feed_id, guid, url, title, author, summary, content,
                                          published, fetched, image)
                       VALUES (:feed_id, :guid, :url, :title, :author, :summary, :content,
                               :published, :now, :image)
                       ON CONFLICT(feed_id, guid) DO UPDATE SET
                           url = excluded.url,
                           title = CASE WHEN excluded.title <> '' THEN excluded.title ELSE items.title END,
                           author = CASE WHEN excluded.author <> '' THEN excluded.author ELSE items.author END,
                           summary = CASE WHEN excluded.summary <> '' THEN excluded.summary ELSE items.summary END,
                           content = CASE WHEN excluded.content <> '' THEN excluded.content ELSE items.content END,
                           image = CASE WHEN excluded.image <> '' THEN excluded.image ELSE items.image END,
                           published = CASE WHEN :dated THEN excluded.published ELSE items.published END""",
                    rows,
                )
                if max_items > 0:
                    # Starred items are exempt: the user kept them on purpose.
                    self.db.execute(
                        """DELETE FROM items WHERE feed_id = ? AND starred = 0 AND id NOT IN (
                               SELECT id FROM items WHERE feed_id = ?
                               ORDER BY published DESC, id DESC LIMIT ?)""",
                        (feed_id, feed_id, max_items),
                    )
                added = len(self._guids(feed_id) - before)
                self.db.commit()
            except Exception:
                self.db.rollback()  # for example: the feed was deleted during its refresh
                raise
        return added

    def _guids(self, feed_id: int) -> set[str]:
        return {row[0] for row in self.db.execute(
            "SELECT guid FROM items WHERE feed_id = ?", (feed_id,))}

    def image_refs(self) -> list[str]:
        """Every stored string that can name a cached image: icons, item images, article blocks."""
        with self._lock:
            return [row[0] for row in self.db.execute(
                "SELECT icon FROM feeds WHERE icon <> '' "
                "UNION ALL SELECT image FROM items WHERE image <> '' "
                "UNION ALL SELECT blocks FROM items WHERE blocks IS NOT NULL")]

    def starred_ids(self) -> list[int]:
        with self._lock:
            return [row[0] for row in self.db.execute(
                "SELECT id FROM items WHERE starred = 1 ORDER BY id")]

    def items(
        self,
        feed_id: int | None = None,
        folder: str | None = None,
        view: str = "unread",
        query: str = "",
        limit: int = 100,
        offset: int = 0,
        before: tuple[float, int] | None = None,
    ) -> tuple[list[dict[str, Any]], int]:
        """One page of items, newest first, plus the size of the whole view.

        ``before`` is the (published, id) of the last row a client holds. Unlike ``offset`` it
        stays correct when rows leave the view between two pages, which reading an item does.
        """
        where: list[str] = []
        params: list[Any] = []
        if feed_id:
            where.append("i.feed_id = ?")
            params.append(feed_id)
        if folder:
            where.append("f.folder = ?")
            params.append(folder)
        if view == "unread":
            where.append("i.read = 0")
        elif view == "starred":
            where.append("i.starred = 1")
        if query:
            where.append("(i.title LIKE ? OR i.summary LIKE ? OR i.author LIKE ?)")
            like = f"%{query}%"
            params.extend([like, like, like])
        clause = ("WHERE " + " AND ".join(where)) if where else ""
        base = (
            "FROM items i JOIN feeds f ON f.id = i.feed_id "
            f"{clause} "
        )
        with self._lock:
            total = int(self.db.execute("SELECT COUNT(*) " + base, params).fetchone()[0])
            if before:
                base += (("AND " if where else "WHERE ")
                         + "(i.published < ? OR (i.published = ? AND i.id < ?)) ")
                params.extend([before[0], before[0], before[1]])
            rows = self.db.execute(
                "SELECT i.id, i.feed_id, i.url, i.title, i.author, i.summary, i.published, "
                "i.read, i.starred, i.image, i.progress, f.title AS feed_title, f.folder AS folder "
                + base
                + "ORDER BY i.published DESC, i.id DESC LIMIT ? OFFSET ?",
                (*params, limit, offset),
            ).fetchall()
        return [dict(r) for r in rows], total

    def item(self, item_id: int) -> dict[str, Any] | None:
        with self._lock:
            row = self.db.execute(
                "SELECT i.*, f.title AS feed_title, f.site AS feed_site, f.folder AS folder "
                "FROM items i JOIN feeds f ON f.id = i.feed_id WHERE i.id = ?",
                (item_id,),
            ).fetchone()
        return dict(row) if row else None

    def set_item_flags(self, item_id: int, read: bool | None = None, starred: bool | None = None,
                       progress: int | None = None) -> None:
        sets: list[str] = []
        params: list[Any] = []
        if progress is not None:
            sets.append("progress = ?")
            params.append(max(0, min(100, int(progress))))
        if read is not None:
            sets.append("read = ?")
            params.append(1 if read else 0)
        if starred is not None:
            sets.append("starred = ?")
            params.append(1 if starred else 0)
        if not sets:
            return
        with self._lock:
            self.db.execute(f"UPDATE items SET {', '.join(sets)} WHERE id = ?", (*params, item_id))
            self.db.commit()

    def set_blocks(self, item_id: int, blocks: list[dict[str, Any]], word_count: int,
                   image: str, state: str) -> None:
        with self._lock:
            self.db.execute(
                "UPDATE items SET blocks = ?, word_count = ?, image = ?, extract_state = ? WHERE id = ?",
                (json.dumps(blocks, ensure_ascii=False), word_count, image, state, item_id),
            )
            self.db.commit()

    def mark_all_read(self, feed_id: int | None = None, folder: str | None = None,
                      query: str = "") -> list[int]:
        """Mark the unread items of a scope read; return their ids so a client can undo it."""
        sql = "SELECT id FROM items WHERE read = 0"
        params: list[Any] = []
        if feed_id:
            sql += " AND feed_id = ?"
            params.append(feed_id)
        elif folder:
            sql += " AND feed_id IN (SELECT id FROM feeds WHERE folder = ?)"
            params.append(folder)
        if query:
            sql += " AND (title LIKE ? OR summary LIKE ? OR author LIKE ?)"
            params.extend([f"%{query}%"] * 3)
        with self._lock:
            ids = [int(row[0]) for row in self.db.execute(sql, params)]
            self.db.executemany("UPDATE items SET read = 1 WHERE id = ?", [(i,) for i in ids])
            self.db.commit()
        return ids

    def mark_unread(self, feed_id: int | None = None, folder: str | None = None,
                    ids: list[int] | None = None) -> int:
        """Undo a mark-all sweep.

        Scope precedence: explicit item ids, then one feed, then one folder, then everything.
        An empty id list touches nothing.
        """
        if ids is not None:
            with self._lock:
                cur = self.db.executemany(
                    "UPDATE items SET read = 0 WHERE read = 1 AND id = ?",
                    [(int(i),) for i in ids])
                self.db.commit()
                return max(0, cur.rowcount)
        sql = "UPDATE items SET read = 0 WHERE read = 1"
        params: list[Any] = []
        if feed_id:
            sql += " AND feed_id = ?"
            params.append(feed_id)
        elif folder:
            sql += " AND feed_id IN (SELECT id FROM feeds WHERE folder = ?)"
            params.append(folder)
        with self._lock:
            cur = self.db.execute(sql, params)
            self.db.commit()
            return cur.rowcount

    def counts(self) -> dict[str, int]:
        with self._lock:
            unread = int(self.db.execute("SELECT COUNT(*) FROM items WHERE read = 0").fetchone()[0])
            starred = int(self.db.execute("SELECT COUNT(*) FROM items WHERE starred = 1").fetchone()[0])
            total = int(self.db.execute("SELECT COUNT(*) FROM items").fetchone()[0])
            feeds = int(self.db.execute("SELECT COUNT(*) FROM feeds").fetchone()[0])
        return {"unread": unread, "starred": starred, "all": total, "feeds": feeds}

    def clean(self, older_than_days: float = 30) -> int:
        """Delete read, unstarred items older than the cutoff, then compact the file.

        Their guids go to ``dropped`` so the next refresh does not add them again as unread.
        """
        cutoff = time.time() - max(0.0, float(older_than_days)) * 86400
        where = "read = 1 AND starred = 0 AND published < ?"
        with self._lock:
            self.db.execute(
                f"INSERT OR IGNORE INTO dropped (feed_id, guid) SELECT feed_id, guid FROM items WHERE {where}",
                (cutoff,))
            removed = int(self.db.execute(f"DELETE FROM items WHERE {where}", (cutoff,)).rowcount or 0)
            self.db.commit()
            self.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            self.db.execute("VACUUM")
        return removed

    def delete_all_feeds(self) -> int:
        """Remove every feed with its items, then compact the file. Prefs stay."""
        with self._lock:
            removed = int(self.db.execute("DELETE FROM feeds").rowcount or 0)
            self.db.commit()
            self.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            self.db.execute("VACUUM")
        return removed

    def storage(self) -> dict[str, int]:
        """Size of the database files and how many items a cleanup could remove."""
        size = 0
        for suffix in ("", "-wal", "-shm"):
            try:
                size += os.path.getsize(self.path + suffix)
            except OSError:
                pass
        with self._lock:
            read = int(self.db.execute(
                "SELECT COUNT(*) FROM items WHERE read = 1 AND starred = 0").fetchone()[0])
        return {"db_bytes": size, "read_items": read}

    def folders(self) -> list[str]:
        with self._lock:
            rows = self.db.execute(
                "SELECT DISTINCT folder FROM feeds WHERE folder <> '' ORDER BY folder COLLATE NOCASE"
            ).fetchall()
        return [str(r["folder"]) for r in rows]

    def iter_feed_items(self, feed_id: int) -> Iterable[sqlite3.Row]:
        with self._lock:
            return self.db.execute("SELECT * FROM items WHERE feed_id = ?", (feed_id,)).fetchall()
