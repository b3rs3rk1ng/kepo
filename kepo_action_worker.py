#!/usr/bin/env python3
"""Host-side executor for Kepo's deterministic action queue."""

from __future__ import annotations

import argparse
import json
import os
import signal
import sqlite3
import subprocess
import tempfile
import time
from pathlib import Path
from typing import Any

import kepo_actions


STALE_LOCK_SECONDS = 300
MAX_BACKOFF_SECONDS = 300


class PermanentActionError(RuntimeError):
    pass


def load_env_file(mission: Path) -> None:
    env_path = mission / "vigia.env"
    with env_path.open("r", encoding="utf-8") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            os.environ.setdefault(key, value)


def write_json_atomic(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=path.name + ".", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, ensure_ascii=False)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def log_event(mission: Path, event: str, **fields: Any) -> None:
    record = {"time": int(time.time()), "event": event, **fields}
    log_path = mission / ".state" / "actions.log"
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(record, ensure_ascii=False) + "\n")


def api_call(mission: Path, command: str, args: list[str], text: str = "") -> Any:
    api = mission / "pumble-app-api.py"
    completed = subprocess.run(
        [str(api), command, *args],
        input=text,
        text=True,
        capture_output=True,
        cwd=mission,
        env=os.environ.copy(),
        timeout=90,
        check=False,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or f"exit {completed.returncode}").strip()
        raise RuntimeError(detail[-2000:])
    output = completed.stdout.strip()
    if not output:
        return None
    try:
        return json.loads(output)
    except json.JSONDecodeError:
        return output


def refresh_caches(mission: Path) -> None:
    users = api_call(mission, "listUsers", [])
    channels = api_call(mission, "listChannels", [])
    write_json_atomic(mission / ".state" / "users.json", users)
    write_json_atomic(mission / ".state" / "channels.json", channels)
    log_event(mission, "cache-refreshed")


def allowed_dm_ids() -> set[str]:
    from kepo_policy import allowed_dm_ids as configured_dm_ids

    return configured_dm_ids()


def member_channel_ids(mission: Path) -> set[str]:
    try:
        items = json.loads((mission / ".state" / "channels.json").read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        return set()
    if not isinstance(items, list):
        items = items.get("channels", items.get("data", []))
    result = set()
    for item in items:
        channel = item.get("channel", item)
        if channel.get("isMember") is not False and channel.get("id"):
            result.add(str(channel["id"]))
    return result


def validate_policy(mission: Path, kind: str, payload: dict[str, Any]) -> None:
    if kind == "dm" and payload["target"] not in allowed_dm_ids():
        raise PermanentActionError("DM target is not allowed by Kepo policy")
    if kind in {
        "post",
        "react",
        "unreact",
        "reply",
        "fetch",
        "replies",
        "edit",
        "delete",
        "file",
    }:
        if payload["target"] not in member_channel_ids(mission):
            raise PermanentActionError("channel target is not a current Kepo membership")
    if kind in {"file", "upload"}:
        path = Path(payload["file_path"]).expanduser().resolve()
        try:
            path.relative_to(mission)
        except ValueError as exc:
            raise PermanentActionError("file must live inside the Kepo mission directory") from exc
        if not path.is_file():
            raise PermanentActionError("file does not exist")


def execute_action(mission: Path, action_id: str, kind: str, payload: dict[str, Any]) -> Any:
    validate_policy(mission, kind, payload)
    if kind == "dm":
        return api_call(mission, "dmUser", [payload["target"], action_id], payload["text"])
    if kind == "post":
        return api_call(mission, "sendMessage", [payload["target"], action_id], payload["text"])
    if kind in {"react", "unreact"}:
        return api_call(
            mission,
            kind,
            [payload["target"], payload["message_id"], payload["emoji"]],
        )
    if kind == "reply":
        return api_call(
            mission,
            "reply",
            [payload["target"], payload["thread_root"], action_id],
            payload["text"],
        )
    if kind == "fetch":
        return api_call(
            mission,
            "fetchMessage",
            [payload["target"], payload["message_id"]],
        )
    if kind == "replies":
        return api_call(
            mission,
            "threadReplies",
            [payload["target"], payload["thread_root"], str(payload["limit"])],
        )
    if kind == "edit":
        return api_call(
            mission,
            "editMessage",
            [payload["target"], payload["message_id"]],
            payload["text"],
        )
    if kind == "delete":
        return api_call(mission, "deleteMessage", [payload["target"], payload["message_id"]])
    if kind == "file":
        return api_call(
            mission,
            "sendFile",
            [payload["target"], payload["file_path"], action_id],
            payload["text"],
        )
    if kind == "upload":
        args = [payload["file_path"]]
        if payload.get("name"):
            args.append(payload["name"])
        return api_call(mission, "uploadFile", args)
    if kind == "status":
        return api_call(mission, "updateStatus", [payload["text"], payload["emoji"]])
    if kind == "call":
        return api_call(mission, "createCall", [])
    raise PermanentActionError(f"unsupported action kind: {kind}")


def external_id(result: Any) -> str | None:
    if isinstance(result, dict):
        for key in ("messageId", "id"):
            value = result.get(key)
            if isinstance(value, str) and value:
                return value
        for key in ("message", "result", "data"):
            found = external_id(result.get(key))
            if found:
                return found
    return None


def recover_stale(conn: sqlite3.Connection, now: int) -> int:
    cursor = conn.execute(
        """
        UPDATE actions
        SET status = 'retry', run_at = ?, locked_at = NULL,
            last_error = 'worker interrupted while action was running', updated_at = ?
        WHERE status = 'running' AND locked_at < ?
        """,
        (now, now, now - STALE_LOCK_SECONDS),
    )
    conn.commit()
    return cursor.rowcount


def claim_due(conn: sqlite3.Connection, now: int) -> sqlite3.Row | None:
    conn.execute("BEGIN IMMEDIATE")
    row = conn.execute(
        """
        SELECT * FROM actions
        WHERE status IN ('queued', 'scheduled', 'retry') AND run_at <= ?
        ORDER BY run_at, created_at
        LIMIT 1
        """,
        (now,),
    ).fetchone()
    if row is None:
        conn.commit()
        return None
    updated = conn.execute(
        """
        UPDATE actions
        SET status = 'running', attempts = attempts + 1,
            locked_at = ?, updated_at = ?
        WHERE id = ? AND status IN ('queued', 'scheduled', 'retry')
        """,
        (now, now, row["id"]),
    )
    conn.commit()
    if updated.rowcount != 1:
        return None
    return conn.execute("SELECT * FROM actions WHERE id = ?", (row["id"],)).fetchone()


def complete_action(conn: sqlite3.Connection, action_id: str, result: Any, now: int) -> None:
    conn.execute(
        """
        UPDATE actions
        SET status = 'succeeded', result_json = ?, external_id = ?,
            last_error = NULL, locked_at = NULL, updated_at = ?
        WHERE id = ?
        """,
        (json.dumps(result, ensure_ascii=False), external_id(result), now, action_id),
    )
    conn.commit()


def fail_action(
    conn: sqlite3.Connection,
    row: sqlite3.Row,
    error: Exception,
    now: int,
) -> str:
    attempts = int(row["attempts"])
    permanent = isinstance(error, PermanentActionError)
    final = permanent or attempts >= int(row["max_attempts"])
    status = "failed" if final else "retry"
    next_attempt = now if final else now + min(2**attempts, MAX_BACKOFF_SECONDS)
    conn.execute(
        """
        UPDATE actions
        SET status = ?, run_at = ?, last_error = ?, locked_at = NULL, updated_at = ?
        WHERE id = ?
        """,
        (status, next_attempt, str(error)[-2000:], now, row["id"]),
    )
    conn.commit()
    return status


def run_once(
    mission: Path | None = None,
    conn: sqlite3.Connection | None = None,
    now: int | None = None,
) -> bool:
    active_mission = mission or kepo_actions.mission_path()
    owns_connection = conn is None
    active_conn = conn or kepo_actions.connect()
    current = int(time.time()) if now is None else int(now)
    try:
        recover_stale(active_conn, current)
        row = claim_due(active_conn, current)
        if row is None:
            return False
        payload = json.loads(row["payload_json"])
        try:
            result = execute_action(active_mission, row["id"], row["kind"], payload)
            complete_action(active_conn, row["id"], result, current)
            log_event(
                active_mission,
                "action-succeeded",
                actionId=row["id"],
                kind=row["kind"],
                externalId=external_id(result),
            )
        except Exception as exc:  # keep the worker alive; state records the exact failure
            status = fail_action(active_conn, row, exc, current)
            log_event(
                active_mission,
                "action-failed",
                actionId=row["id"],
                kind=row["kind"],
                status=status,
                error=str(exc)[-1000:],
            )
        return True
    finally:
        if owns_connection:
            active_conn.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Kepo host action worker")
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--poll-seconds", type=float, default=0.5)
    parser.add_argument("--cache-seconds", type=int, default=300)
    args = parser.parse_args()

    mission = kepo_actions.mission_path()
    load_env_file(mission)
    conn = kepo_actions.connect()
    stopping = False

    def stop(_signum: int, _frame: Any) -> None:
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    last_cache_refresh = 0
    try:
        while not stopping:
            now = int(time.time())
            if now - last_cache_refresh >= max(30, args.cache_seconds):
                try:
                    refresh_caches(mission)
                    last_cache_refresh = now
                except Exception as exc:
                    log_event(mission, "cache-refresh-failed", error=str(exc)[-1000:])
            processed = run_once(mission=mission, conn=conn, now=now)
            if args.once:
                return 0
            if not processed:
                time.sleep(max(0.1, args.poll_seconds))
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
