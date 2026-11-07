#!/usr/bin/env python3
"""Deterministic action queue for Kepo.

This module is intentionally secret-free. It is safe to call from the managed
Codex sandbox: it only validates an allow-listed action and writes it to the
SQLite outbox. The host worker is the only process that talks to Pumble.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import sqlite3
import sys
import time
import uuid
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo


ACTION_KINDS = {
    "call",
    "delete",
    "dm",
    "edit",
    "file",
    "fetch",
    "post",
    "react",
    "replies",
    "reply",
    "status",
    "unreact",
    "upload",
}
TERMINAL_STATUSES = {"succeeded", "failed"}
PUMBLE_ID_RE = re.compile(r"^[0-9a-f]{20,}$", re.IGNORECASE)
RELATIVE_TIME_RE = re.compile(r"^\+(\d+)([smhd])$")
MAX_TEXT_LENGTH = 40_000


def mission_path() -> Path:
    return Path(os.environ.get("MISSION", "~/kepo")).expanduser().resolve()


def database_path() -> Path:
    configured = os.environ.get("KEPO_ACTION_DB")
    return Path(configured).expanduser().resolve() if configured else mission_path() / ".state" / "actions.sqlite3"


def connect(db_path: Path | None = None) -> sqlite3.Connection:
    path = db_path or database_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=FULL")
    conn.execute("PRAGMA busy_timeout=10000")
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS actions (
            id TEXT PRIMARY KEY,
            idempotency_key TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            status TEXT NOT NULL,
            run_at INTEGER NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            max_attempts INTEGER NOT NULL DEFAULT 5,
            locked_at INTEGER,
            last_error TEXT,
            result_json TEXT,
            external_id TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS actions_due_idx
            ON actions(status, run_at, created_at);
        """
    )
    conn.commit()
    try:
        os.chmod(path, 0o600)
    except FileNotFoundError:
        pass
    return conn


def utc_now() -> int:
    return int(time.time())


def parse_run_at(value: str | None, now: int | None = None) -> tuple[int, str]:
    current = utc_now() if now is None else int(now)
    raw = (value or "now").strip()
    if raw.lower() == "now":
        return current, "now"

    relative = RELATIVE_TIME_RE.fullmatch(raw.lower())
    if relative:
        amount = int(relative.group(1))
        unit = relative.group(2)
        multiplier = {"s": 1, "m": 60, "h": 3600, "d": 86400}[unit]
        return current + amount * multiplier, raw.lower()

    if raw.isdigit():
        timestamp = int(raw)
        if timestamp > 10_000_000_000:
            timestamp //= 1000
        return timestamp, str(timestamp)

    normalized = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
    try:
        parsed = dt.datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise ValueError(
            "run-at must be now, +30s, +2m, +1h, an epoch, or ISO-8601"
        ) from exc
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo(os.environ.get("KEPO_TIMEZONE", "UTC")))
    return int(parsed.timestamp()), parsed.isoformat()


def iso_timestamp(timestamp: int) -> str:
    timezone = ZoneInfo(os.environ.get("KEPO_TIMEZONE", "UTC"))
    return dt.datetime.fromtimestamp(timestamp, tz=dt.timezone.utc).astimezone(timezone).isoformat()


def _require_pumble_id(value: Any, field: str) -> str:
    text = str(value or "").strip()
    if not PUMBLE_ID_RE.fullmatch(text):
        raise ValueError(f"{field} must be a Pumble id")
    return text


def validate_action(kind: str, payload: dict[str, Any]) -> dict[str, Any]:
    if kind not in ACTION_KINDS:
        raise ValueError(f"unsupported action kind: {kind}")

    clean: dict[str, Any] = {}
    text = str(payload.get("text") or "")
    if len(text) > MAX_TEXT_LENGTH:
        raise ValueError(f"text exceeds {MAX_TEXT_LENGTH} characters")

    if kind == "dm":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        if not text.strip():
            raise ValueError("dm text cannot be empty")
        clean["text"] = text
    elif kind == "post":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        if not text.strip():
            raise ValueError("post text cannot be empty")
        clean["text"] = text
    elif kind in {"react", "unreact"}:
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["message_id"] = _require_pumble_id(payload.get("message_id"), "message-id")
        emoji = str(payload.get("emoji") or "").strip()
        if not emoji or len(emoji) > 80:
            raise ValueError("emoji is required")
        clean["emoji"] = emoji
    elif kind == "reply":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["thread_root"] = _require_pumble_id(payload.get("thread_root"), "thread-root")
        if not text.strip():
            raise ValueError("reply text cannot be empty")
        clean["text"] = text
    elif kind == "fetch":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["message_id"] = _require_pumble_id(payload.get("message_id"), "message-id")
    elif kind == "replies":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["thread_root"] = _require_pumble_id(payload.get("thread_root"), "thread-root")
        clean["limit"] = max(1, min(int(payload.get("limit") or 100), 100))
    elif kind == "edit":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["message_id"] = _require_pumble_id(payload.get("message_id"), "message-id")
        if not text.strip():
            raise ValueError("edit text cannot be empty")
        clean["text"] = text
    elif kind == "delete":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        clean["message_id"] = _require_pumble_id(payload.get("message_id"), "message-id")
    elif kind == "file":
        clean["target"] = _require_pumble_id(payload.get("target"), "target")
        file_path = str(payload.get("file_path") or "").strip()
        if not file_path:
            raise ValueError("file-path is required")
        clean["file_path"] = file_path
        clean["text"] = text
    elif kind == "upload":
        file_path = str(payload.get("file_path") or "").strip()
        if not file_path:
            raise ValueError("file-path is required")
        clean["file_path"] = file_path
        clean["name"] = str(payload.get("name") or "").strip()
    elif kind == "status":
        clean["text"] = text
        clean["emoji"] = str(payload.get("emoji") or ":speech_balloon:").strip()
    elif kind == "call":
        pass
    return clean


def make_idempotency_key(
    kind: str,
    payload: dict[str, Any],
    run_at_token: str,
    explicit_key: str | None = None,
) -> str:
    if explicit_key:
        return explicit_key.strip()
    context = os.environ.get("KEPO_ACTION_CONTEXT", "").strip()
    if not context:
        return f"manual:{uuid.uuid4()}"
    canonical = json.dumps(
        {"context": context, "kind": kind, "payload": payload, "runAt": run_at_token},
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    )
    return "agent:" + hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def enqueue_action(
    conn: sqlite3.Connection,
    kind: str,
    payload: dict[str, Any],
    run_at_value: str = "now",
    idempotency_key: str | None = None,
    max_attempts: int = 5,
    now: int | None = None,
) -> sqlite3.Row:
    current = utc_now() if now is None else int(now)
    clean_payload = validate_action(kind, payload)
    run_at, run_at_token = parse_run_at(run_at_value, current)
    key = make_idempotency_key(kind, clean_payload, run_at_token, idempotency_key)
    action_hash = hashlib.sha256(key.encode("utf-8")).hexdigest()[:24]
    action_id = f"act_{action_hash}"
    status = "scheduled" if run_at > current else "queued"
    try:
        conn.execute(
            """
            INSERT INTO actions (
                id, idempotency_key, kind, payload_json, status, run_at,
                max_attempts, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                action_id,
                key,
                kind,
                json.dumps(clean_payload, ensure_ascii=False, sort_keys=True),
                status,
                run_at,
                max(1, min(int(max_attempts), 20)),
                current,
                current,
            ),
        )
        conn.commit()
    except sqlite3.IntegrityError:
        conn.rollback()
    row = conn.execute("SELECT * FROM actions WHERE idempotency_key = ?", (key,)).fetchone()
    if row is None:
        raise RuntimeError("action was not persisted")
    return row


def action_dict(row: sqlite3.Row, include_payload: bool = True) -> dict[str, Any]:
    data: dict[str, Any] = {
        "actionId": row["id"],
        "kind": row["kind"],
        "status": row["status"],
        "runAt": iso_timestamp(int(row["run_at"])),
        "attempts": int(row["attempts"]),
        "delivered": row["status"] == "succeeded",
        "externalId": row["external_id"],
        "error": row["last_error"],
    }
    if include_payload:
        data["payload"] = json.loads(row["payload_json"])
    if row["result_json"]:
        try:
            data["result"] = json.loads(row["result_json"])
        except json.JSONDecodeError:
            data["result"] = row["result_json"]
    return data


def wait_for_action(conn: sqlite3.Connection, action_id: str, seconds: float) -> sqlite3.Row:
    deadline = time.monotonic() + max(0, seconds)
    while True:
        row = conn.execute("SELECT * FROM actions WHERE id = ?", (action_id,)).fetchone()
        if row is None:
            raise ValueError("action not found")
        if row["status"] in TERMINAL_STATUSES or time.monotonic() >= deadline:
            return row
        time.sleep(0.1)


def _load_cache(name: str) -> list[dict[str, Any]]:
    path = mission_path() / ".state" / name
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"{name} cache unavailable") from exc
    if isinstance(data, list):
        return data
    for key in ("users", "channels", "data"):
        if isinstance(data.get(key), list):
            return data[key]
    return []


def cached_users(filter_text: str = "") -> list[dict[str, Any]]:
    needle = filter_text.lower().strip()
    users = _load_cache("users.json")
    return [
        user
        for user in users
        if not needle
        or needle in str(user.get("name") or "").lower()
        or needle in str(user.get("email") or "").lower()
    ]


def cached_channels() -> list[dict[str, Any]]:
    return [item.get("channel", item) for item in _load_cache("channels.json")]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Kepo deterministic action outbox")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("init")

    enqueue = sub.add_parser("enqueue")
    enqueue.add_argument("--kind", required=True, choices=sorted(ACTION_KINDS))
    enqueue.add_argument("--target")
    enqueue.add_argument("--message-id")
    enqueue.add_argument("--thread-root")
    enqueue.add_argument("--emoji")
    enqueue.add_argument("--file-path")
    enqueue.add_argument("--name")
    enqueue.add_argument("--limit", type=int)
    enqueue.add_argument("--run-at", default="now")
    enqueue.add_argument("--idempotency-key")
    enqueue.add_argument("--max-attempts", type=int, default=5)
    enqueue.add_argument("--wait-seconds", type=float, default=0)
    enqueue.add_argument("--read-text", action="store_true")

    status = sub.add_parser("status")
    status.add_argument("action_id")
    status.add_argument("--wait-seconds", type=float, default=0)

    listing = sub.add_parser("list")
    listing.add_argument("--status")
    listing.add_argument("--limit", type=int, default=20)

    whois = sub.add_parser("whois")
    whois.add_argument("filter", nargs="?", default="")
    sub.add_parser("channels")
    channel = sub.add_parser("channel")
    channel.add_argument("name")
    return parser


def main() -> int:
    args = build_parser().parse_args()
    if args.command == "whois":
        for user in cached_users(args.filter):
            print(
                f"{user.get('id') or ''} | {user.get('name') or ''} | "
                f"{user.get('email') or ''} | {user.get('role') or ''}"
            )
        return 0
    if args.command == "channels":
        for channel in cached_channels():
            if channel.get("isMember") is False:
                continue
            print(
                f"{channel.get('id') or ''} | {channel.get('channelType') or ''} | "
                f"{channel.get('name') or '(dm)'}"
            )
        return 0
    if args.command == "channel":
        needle = args.name.lower().strip()
        for channel in cached_channels():
            if str(channel.get("name") or "").lower() == needle:
                print(channel.get("id") or "")
                return 0
        print("")
        return 0

    conn = connect()
    try:
        if args.command == "init":
            print(json.dumps({"ok": True, "database": str(database_path())}))
            return 0
        if args.command == "enqueue":
            text = sys.stdin.read() if args.read_text else ""
            payload = {
                "target": args.target,
                "message_id": args.message_id,
                "thread_root": args.thread_root,
                "emoji": args.emoji,
                "file_path": args.file_path,
                "name": args.name,
                "limit": args.limit,
                "text": text,
            }
            row = enqueue_action(
                conn,
                args.kind,
                payload,
                args.run_at,
                args.idempotency_key,
                args.max_attempts,
            )
            if args.wait_seconds > 0 and row["status"] != "scheduled":
                row = wait_for_action(conn, row["id"], args.wait_seconds)
            print(json.dumps(action_dict(row), ensure_ascii=False))
            return 1 if row["status"] == "failed" else 0
        if args.command == "status":
            row = wait_for_action(conn, args.action_id, args.wait_seconds)
            print(json.dumps(action_dict(row), ensure_ascii=False))
            return 1 if row["status"] == "failed" else 0
        if args.command == "list":
            limit = max(1, min(args.limit, 100))
            if args.status:
                rows = conn.execute(
                    "SELECT * FROM actions WHERE status = ? ORDER BY created_at DESC LIMIT ?",
                    (args.status, limit),
                ).fetchall()
            else:
                rows = conn.execute(
                    "SELECT * FROM actions ORDER BY created_at DESC LIMIT ?", (limit,)
                ).fetchall()
            print(json.dumps([action_dict(row, include_payload=False) for row in rows], ensure_ascii=False))
            return 0
    finally:
        conn.close()
    return 2


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        raise SystemExit(1)
