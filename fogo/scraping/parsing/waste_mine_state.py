"""Persistent state for completed mining work."""

import json
import sqlite3
from hashlib import sha256
from pathlib import Path
from stat import S_ISREG
from typing import Self


def fingerprint(value: object) -> str:
    """Hash compact, sorted-key UTF-8 JSON (use string keys for objects)."""
    encoded = json.dumps(value, ensure_ascii=False, sort_keys=True,
                         separators=(",", ":"), allow_nan=False).encode("utf-8")
    return sha256(encoded).hexdigest()


def _profile_signature(path: Path) -> str | None:
    info = path.lstat()
    if not S_ISREG(info.st_mode):
        return None
    return json.dumps([info.st_dev, info.st_ino, info.st_size,
                       info.st_mtime_ns, info.st_ctime_ns])


class MineState:
    """Open parsed/mining.sqlite3 for the lifetime of a with block.

    Each successful write commits independently. Call put only after processing
    succeeds; a later report failure does not discard earlier completed work.
    """

    def __init__(self, parsed: Path):
        self._path = parsed / "mining.sqlite3"
        self._db: sqlite3.Connection | None = None

    def __enter__(self) -> Self:
        if self._db is not None:
            raise RuntimeError("MineState is already open")
        self._path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self._path, autocommit=True)
        try:
            db.execute("""
                CREATE TABLE IF NOT EXISTS reports (
                    key TEXT PRIMARY KEY NOT NULL,
                    payload TEXT NOT NULL
                )
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS profiles (
                    path TEXT PRIMARY KEY NOT NULL,
                    key TEXT NOT NULL,
                    signature TEXT NOT NULL
                )
            """)
        except BaseException:
            db.close()
            raise
        self._db = db
        return self

    def __exit__(self, exc_type, exc_value, traceback) -> None:
        self._connection.close()
        self._db = None

    @property
    def _connection(self) -> sqlite3.Connection:
        if self._db is None:
            raise RuntimeError("Use MineState inside a with block")
        return self._db

    def get(self, key: str) -> dict | None:
        """Return a fresh copy of the stored payload, or None for a miss."""
        row = self._connection.execute(
            "SELECT payload FROM reports WHERE key = ?", (key,)
        ).fetchone()
        return None if row is None else json.loads(row[0])

    def put(self, key: str, payload: dict) -> None:
        """Atomically store or replace a completed report's JSON payload."""
        if not isinstance(payload, dict):
            raise TypeError("Mining payload must be a dict")
        self._connection.execute("""
            INSERT INTO reports (key, payload) VALUES (?, ?)
            ON CONFLICT (key) DO UPDATE SET payload = excluded.payload
        """, (key, json.dumps(payload, ensure_ascii=False, allow_nan=False)))

    def profile_current(self, path: Path, key: str) -> bool:
        """Check whether the requested key and file metadata are unchanged."""
        path = path.absolute()
        row = self._connection.execute(
            "SELECT signature FROM profiles WHERE path = ? AND key = ?", (str(path), key)
        ).fetchone()
        if row is None:
            return False
        try:
            return _profile_signature(path) == row[0]
        except (FileNotFoundError, NotADirectoryError):
            return False

    def record_profile(self, path: Path, key: str) -> None:
        """Record metadata after successfully publishing a regular file.

        The caller must serialize publishing and recording for the same path.
        Neither profile method reads or validates file contents.
        """
        path = path.absolute()
        signature = _profile_signature(path)
        if signature is None:
            raise ValueError(f"Profile is not a regular file: {path}")
        self._connection.execute("""
            INSERT INTO profiles (path, key, signature) VALUES (?, ?, ?)
            ON CONFLICT (path) DO UPDATE SET key = excluded.key, signature = excluded.signature
        """, (str(path), key, signature))
