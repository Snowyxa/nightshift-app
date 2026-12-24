"""Chats, messages and files, in one SQLite file and one folder."""

from __future__ import annotations

import json
import os
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any

SCHEMA = """
CREATE TABLE IF NOT EXISTS chats (
  id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', created REAL NOT NULL, updated REAL NOT NULL,
  session TEXT NOT NULL DEFAULT '', session_model TEXT NOT NULL DEFAULT '', seen INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT, chat TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
  role TEXT NOT NULL, text TEXT NOT NULL DEFAULT '', files TEXT NOT NULL DEFAULT '[]',
  engine TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'done', error TEXT NOT NULL DEFAULT '',
  created REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_chat ON messages(chat, id);
CREATE TABLE IF NOT EXISTS files (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, size INTEGER NOT NULL, created REAL NOT NULL
);
"""


class Store:
    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.files = folder / "files"
        self.files.mkdir(parents=True, exist_ok=True)
        os.chmod(folder, 0o700)
        self._db = sqlite3.connect(folder / "chats.db", check_same_thread=False, isolation_level=None)
        self._db.row_factory = sqlite3.Row
        self._lock = threading.RLock()
        self._db.executescript("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;" + SCHEMA)
        # The server stopped in the middle of these.
        self.run("UPDATE messages SET status='failed', error='The server restarted. Try again.' WHERE status='busy'")

    def run(self, sql: str, *values: Any) -> int:
        with self._lock:
            return self._db.execute(sql, values).lastrowid or 0

    def all(self, sql: str, *values: Any) -> list[dict[str, Any]]:
        with self._lock:
            return [dict(row) for row in self._db.execute(sql, values)]

    def one(self, sql: str, *values: Any) -> dict[str, Any] | None:
        return next(iter(self.all(sql, *values)), None)

    # Chats

    def chats(self, search: str = "") -> list[dict[str, Any]]:
        like = "%" + search.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        return self.all(
            "SELECT id, title, created, updated FROM chats WHERE title LIKE ?1 ESCAPE '\\' OR id IN "
            "(SELECT chat FROM messages WHERE text LIKE ?1 ESCAPE '\\') ORDER BY updated DESC LIMIT 300", like)

    def new_chat(self, chat: str = "") -> str:
        chat = chat or str(uuid.uuid4())
        self.run("INSERT OR IGNORE INTO chats (id, created, updated) VALUES (?, ?, ?)", chat, time.time(), time.time())
        return chat

    def chat(self, chat: str) -> dict[str, Any] | None:
        return self.one("SELECT * FROM chats WHERE id = ?", chat)

    def delete_chat(self, chat: str) -> None:
        names = {file["id"] for message in self.messages(chat) for file in message["files"]}
        self.run("DELETE FROM chats WHERE id = ?", chat)
        for name in names:
            self.run("DELETE FROM files WHERE id = ?", name)
            (self.files / name).unlink(missing_ok=True)

    # Messages

    def messages(self, chat: str) -> list[dict[str, Any]]:
        rows = self.all("SELECT * FROM messages WHERE chat = ? ORDER BY id", chat)
        for row in rows:
            row["files"] = [f for f in map(self.file, json.loads(row["files"])) if f]
        return rows

    def message(self, message: int) -> dict[str, Any] | None:
        row = self.one("SELECT * FROM messages WHERE id = ?", message)
        if row:
            row["files"] = [f for f in map(self.file, json.loads(row["files"])) if f]
        return row

    def add(self, chat: str, role: str, text: str = "", files: list[str] | None = None, status: str = "done") -> int:
        now = time.time()
        self.run("UPDATE chats SET updated = ? WHERE id = ?", now, chat)
        return self.run("INSERT INTO messages (chat, role, text, files, status, created) VALUES (?, ?, ?, ?, ?, ?)",
                        chat, role, text, json.dumps(files or []), status, now)

    def cut(self, chat: str, first: int) -> None:
        """Removes a message and everything after it, for "edit" and "try again"."""
        self.run("DELETE FROM messages WHERE chat = ? AND id >= ?", chat, first)
        # Claude's own copy of the chat still has them, so it starts over with the text that is left.
        self.run("UPDATE chats SET session = '', seen = 0 WHERE id = ? AND seen >= ?", chat, first)

    # Files

    def add_file(self, name: str, kind: str, data: bytes) -> dict[str, Any]:
        key = uuid.uuid4().hex
        (self.files / key).write_bytes(data)
        self.run("INSERT INTO files VALUES (?, ?, ?, ?, ?)", key, name[:200], kind, len(data), time.time())
        return self.file(key)

    def file(self, key: str) -> dict[str, Any] | None:
        return self.one("SELECT id, name, kind, size FROM files WHERE id = ?", key)

    def path(self, key: str) -> Path:
        return self.files / key

    def tidy(self) -> None:
        """Files that were picked but never sent, after a day."""
        used = {key for row in self.all("SELECT files FROM messages") for key in json.loads(row["files"])}
        for row in self.all("SELECT id FROM files WHERE created < ?", time.time() - 86400):
            if row["id"] not in used:
                self.run("DELETE FROM files WHERE id = ?", row["id"])
                (self.files / row["id"]).unlink(missing_ok=True)
