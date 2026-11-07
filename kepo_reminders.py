#!/usr/bin/env python3
"""Structured reminders stored inside Kepo's canonical memory.md.

The surrounding memory stays human-curated Markdown. Only the marked JSON
section is machine-owned so heartbeats can compare timestamps without asking a
model to reinterpret prose.
"""

from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
import re
import tempfile
import unicodedata
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo


START_MARKER = "<!-- KEPO_REMINDERS_START -->"
END_MARKER = "<!-- KEPO_REMINDERS_END -->"
KINDS = {"reunion", "entrega", "tarea", "seguimiento"}
ACTIVE_STATUS = "pendiente"
TERMINAL_STATUS = {"cumplido", "cancelado"}
DEFAULT_TIMEZONE = "UTC"


def memory_path() -> Path:
    configured = os.environ.get("KEPO_MEMORY_FILE")
    if configured:
        return Path(configured).expanduser().resolve()
    mission = Path(os.environ.get("MISSION", "~/kepo")).expanduser().resolve()
    return mission / "memory.md"


def lock_path(path: Path) -> Path:
    configured = os.environ.get("KEPO_REMINDER_LOCK")
    if configured:
        return Path(configured).expanduser().resolve()
    state = os.environ.get("STATE")
    if state:
        return Path(state).expanduser().resolve() / "reminders.lock"
    mission = os.environ.get("MISSION")
    if mission:
        return Path(mission).expanduser().resolve() / ".state" / "reminders.lock"
    return path.parent / ".state" / "reminders.lock"


def now_local(value: str | None = None) -> dt.datetime:
    timezone = ZoneInfo(os.environ.get("KEPO_TIMEZONE", DEFAULT_TIMEZONE))
    if not value:
        return dt.datetime.now(timezone)
    normalized = value[:-1] + "+00:00" if value.endswith("Z") else value
    parsed = dt.datetime.fromisoformat(normalized)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone)
    return parsed.astimezone(timezone)


def iso_local(value: str, *, field: str) -> str:
    try:
        return now_local(value).isoformat(timespec="seconds")
    except (ValueError, TypeError) as exc:
        raise ValueError(f"{field} must be an ISO-8601 timestamp") from exc


def _section_payload(document: str) -> str | None:
    start = document.find(START_MARKER)
    end = document.find(END_MARKER)
    if start < 0 and end < 0:
        return None
    if start < 0 or end < 0 or end <= start:
        raise ValueError("memory.md has an incomplete Kepo reminders section")
    payload = document[start + len(START_MARKER) : end].strip()
    if payload.startswith("```json") and payload.endswith("```"):
        payload = payload[len("```json") : -len("```")].strip()
    return payload


def load(path: Path | None = None) -> tuple[str, list[dict[str, Any]]]:
    target = path or memory_path()
    document = target.read_text(encoding="utf-8") if target.exists() else "# memory.md — memoria viva de Kepo\n"
    payload = _section_payload(document)
    if payload is None or not payload:
        return document, []
    data = json.loads(payload)
    if not isinstance(data, list):
        raise ValueError("Kepo reminders section must contain a JSON array")
    reminders = [item for item in data if isinstance(item, dict)]
    return document, reminders


def _render_section(reminders: list[dict[str, Any]]) -> str:
    payload = json.dumps(reminders, ensure_ascii=False, indent=2, sort_keys=True)
    return f"{START_MARKER}\n```json\n{payload}\n```\n{END_MARKER}"


def save(document: str, reminders: list[dict[str, Any]], path: Path | None = None) -> None:
    target = path or memory_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    section = _render_section(reminders)
    start = document.find(START_MARKER)
    end = document.find(END_MARKER)
    if start >= 0 and end > start:
        updated = document[:start] + section + document[end + len(END_MARKER) :]
    else:
        separator = "\n" if document.endswith("\n") else "\n\n"
        updated = document + separator + "## Agenda de compromisos\n\n" + section + "\n"
    fd, temporary = tempfile.mkstemp(prefix=target.name + ".", dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(updated)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, target)
        os.chmod(target, 0o600)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def _normalized(value: str) -> str:
    folded = unicodedata.normalize("NFKD", value.lower())
    plain = "".join(char for char in folded if not unicodedata.combining(char))
    return re.sub(r"\s+", " ", plain).strip()


def reminder_id(kind: str, title: str, owner_name: str, owner_id: str = "") -> str:
    identity = owner_id.strip() or _normalized(owner_name)
    canonical = "|".join((kind, _normalized(title), identity))
    return "rem_" + hashlib.sha256(canonical.encode("utf-8")).hexdigest()[:12]


def add_or_update(
    reminders: list[dict[str, Any]],
    *,
    kind: str,
    title: str,
    owner_name: str,
    due_at: str,
    owner_id: str = "",
    evidence: str = "",
    remind_at: str | None = None,
    notify_user_id: str = "",
    explicit_id: str = "",
    current: dt.datetime | None = None,
) -> dict[str, Any]:
    if kind not in KINDS:
        raise ValueError("kind must be reunion, entrega, tarea, or seguimiento")
    if not title.strip() or not owner_name.strip():
        raise ValueError("title and owner-name are required")
    current_time = current or now_local()
    due = iso_local(due_at, field="due-at")
    remind = iso_local(remind_at or due, field="remind-at")
    item_id = explicit_id.strip() or reminder_id(kind, title, owner_name, owner_id)
    existing = next((item for item in reminders if item.get("id") == item_id), None)
    created_at = existing.get("created_at") if existing else current_time.isoformat(timespec="seconds")
    item = {
        "id": item_id,
        "kind": kind,
        "title": title.strip(),
        "owner_name": owner_name.strip(),
        "owner_id": owner_id.strip(),
        "due_at": due,
        "remind_at": remind,
        "notify_user_id": (notify_user_id or os.environ.get("ADMIN_USER_ID", "")).strip(),
        "status": ACTIVE_STATUS,
        "evidence": evidence.strip(),
        "created_at": created_at,
        "updated_at": current_time.isoformat(timespec="seconds"),
        "last_notified_at": None,
        "completed_at": None,
    }
    if existing is None:
        reminders.append(item)
    else:
        existing.clear()
        existing.update(item)
        item = existing
    reminders.sort(key=lambda entry: (entry.get("due_at") or "", entry.get("id") or ""))
    return item


def update_reminder(
    reminders: list[dict[str, Any]],
    item_id: str,
    *,
    due_at: str | None = None,
    remind_at: str | None = None,
    evidence: str | None = None,
    current: dt.datetime | None = None,
) -> dict[str, Any]:
    item = require(reminders, item_id)
    if due_at:
        item["due_at"] = iso_local(due_at, field="due-at")
    if remind_at:
        item["remind_at"] = iso_local(remind_at, field="remind-at")
    elif due_at:
        item["remind_at"] = item["due_at"]
    if evidence is not None:
        item["evidence"] = evidence.strip()
    item["status"] = ACTIVE_STATUS
    item["last_notified_at"] = None
    item["completed_at"] = None
    item["updated_at"] = (current or now_local()).isoformat(timespec="seconds")
    reminders.sort(key=lambda entry: (entry.get("due_at") or "", entry.get("id") or ""))
    return item


def require(reminders: list[dict[str, Any]], item_id: str) -> dict[str, Any]:
    item = next((entry for entry in reminders if entry.get("id") == item_id), None)
    if item is None:
        raise ValueError(f"unknown reminder id: {item_id}")
    return item


def set_status(
    reminders: list[dict[str, Any]],
    item_id: str,
    status: str,
    current: dt.datetime | None = None,
) -> dict[str, Any]:
    if status not in TERMINAL_STATUS:
        raise ValueError("status must be cumplido or cancelado")
    item = require(reminders, item_id)
    timestamp = (current or now_local()).isoformat(timespec="seconds")
    item["status"] = status
    item["completed_at"] = timestamp
    item["updated_at"] = timestamp
    return item


def mark_notified(
    reminders: list[dict[str, Any]], item_id: str, current: dt.datetime | None = None
) -> dict[str, Any]:
    item = require(reminders, item_id)
    timestamp = (current or now_local()).isoformat(timespec="seconds")
    item["last_notified_at"] = timestamp
    item["updated_at"] = timestamp
    return item


def active(reminders: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [item for item in reminders if item.get("status") == ACTIVE_STATUS]


def due(reminders: list[dict[str, Any]], current: dt.datetime | None = None) -> list[dict[str, Any]]:
    current_time = current or now_local()
    result = []
    for item in active(reminders):
        if item.get("last_notified_at"):
            continue
        try:
            remind_time = now_local(str(item.get("remind_at") or item.get("due_at") or ""))
        except (ValueError, TypeError):
            continue
        if remind_time <= current_time:
            result.append(item)
    return sorted(result, key=lambda entry: (entry.get("remind_at") or "", entry.get("id") or ""))


def reminder_text(item: dict[str, Any]) -> str:
    kind = str(item.get("kind") or "tarea")
    owner = str(item.get("owner_name") or "Alguien")
    title = str(item.get("title") or "compromiso pendiente")
    due_at = now_local(str(item.get("due_at")))
    due_label = due_at.strftime("%d/%m/%Y %H:%M Lima")
    if kind == "reunion":
        return f"Recordatorio de reunión: {title}. Responsable: {owner}. Fecha: {due_label}."
    labels = {
        "entrega": "entrega pendiente",
        "tarea": "tarea pendiente",
        "seguimiento": "seguimiento pendiente",
    }
    return f"Recordatorio: {owner} tiene una {labels.get(kind, 'tarea pendiente')}: {title}. Vence: {due_label}."


def _emit(value: Any) -> None:
    print(json.dumps(value, ensure_ascii=False, sort_keys=True))


def execute(args: argparse.Namespace, path: Path) -> None:
    document, reminders = load(path)

    if args.command == "add":
        item = add_or_update(
            reminders,
            kind=args.kind,
            title=args.title,
            owner_name=args.owner_name,
            owner_id=args.owner_id,
            due_at=args.due_at,
            remind_at=args.remind_at,
            notify_user_id=args.notify_user_id,
            evidence=args.evidence,
            explicit_id=args.id,
        )
        save(document, reminders, path)
        _emit(item)
    elif args.command == "update":
        item = update_reminder(
            reminders,
            args.id,
            due_at=args.due_at,
            remind_at=args.remind_at,
            evidence=args.evidence,
        )
        save(document, reminders, path)
        _emit(item)
    elif args.command in {"done", "cancel"}:
        status = "cumplido" if args.command == "done" else "cancelado"
        item = set_status(reminders, args.id, status, now_local(args.now))
        save(document, reminders, path)
        _emit(item)
    elif args.command == "notified":
        item = mark_notified(reminders, args.id, now_local(args.now))
        save(document, reminders, path)
        _emit(item)
    elif args.command == "due":
        _emit(due(reminders, now_local(args.now)))
    else:
        _emit(reminders if args.all else active(reminders))


def main() -> None:
    parser = argparse.ArgumentParser(description="Agenda estructurada de Kepo dentro de memory.md")
    subparsers = parser.add_subparsers(dest="command", required=True)

    add = subparsers.add_parser("add")
    add.add_argument("--kind", required=True, choices=sorted(KINDS))
    add.add_argument("--title", required=True)
    add.add_argument("--owner-name", required=True)
    add.add_argument("--owner-id", default="")
    add.add_argument("--due-at", required=True)
    add.add_argument("--remind-at")
    add.add_argument("--notify-user-id", default="")
    add.add_argument("--evidence", default="")
    add.add_argument("--id", default="")

    update = subparsers.add_parser("update")
    update.add_argument("id")
    update.add_argument("--due-at")
    update.add_argument("--remind-at")
    update.add_argument("--evidence")

    for command in ("done", "cancel", "notified"):
        action = subparsers.add_parser(command)
        action.add_argument("id")
        action.add_argument("--now")

    listing = subparsers.add_parser("list")
    listing.add_argument("--all", action="store_true")

    due_parser = subparsers.add_parser("due")
    due_parser.add_argument("--now")

    args = parser.parse_args()
    path = memory_path()
    lock = lock_path(path)
    lock.parent.mkdir(parents=True, exist_ok=True)
    with lock.open("a+", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        execute(args, path)
        fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, json.JSONDecodeError) as error:
        raise SystemExit(str(error)) from error
