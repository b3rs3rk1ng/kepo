"""Pure routing rules for Kepo's Pumble runtime.

The shell poller owns I/O. This module only decides which messages belong to the
current turn so the behavior can be exercised without Pumble or model calls.
"""

from __future__ import annotations

import re
from typing import Any


MENTION_RE = re.compile(r"<<@([0-9a-fA-F]+)>>")
ATTACHMENT_CUE_RE = re.compile(
    r"\b(archivo|adjunt[oa]|documento|docx|pdf|esto|este|esta|revisa|modifica|corrige|firma|mira|opinas)\b",
    re.IGNORECASE,
)
DIRECTED_VERB_RE = re.compile(
    r"^(puedes|podr[ií]as|porfa|por\s+favor|revisa|mira|haz|dime|ayuda|necesito|te\s+|"
    r"qu[eé]\s+opinas|confirma|corrige|modifica|firma)\b",
    re.IGNORECASE,
)


def _timestamp(message: dict[str, Any]) -> int:
    try:
        return int(message.get("timestampMilli") or 0)
    except (TypeError, ValueError):
        return 0


def _user_message(message: dict[str, Any], kepo_id: str) -> bool:
    if message.get("deleted") or message.get("subtype") or message.get("authorAppId"):
        return False
    return not (kepo_id and message.get("author") == kepo_id)


def _kepo_message(message: dict[str, Any], kepo_id: str, kepo_app_id: str) -> bool:
    if kepo_id and message.get("author") == kepo_id:
        return True
    return bool(kepo_app_id and message.get("authorAppId") == kepo_app_id)


def _alias_in_text(text: str, aliases: list[str]) -> bool:
    for alias in aliases:
        alias = alias.strip()
        if alias and re.search(rf"(?<!\w){re.escape(alias)}(?!\w)", text, re.IGNORECASE):
            return True
    return False


def is_addressed_to_kepo(text: str, kepo_id: str, aliases: list[str]) -> bool:
    mentions = set(MENTION_RE.findall(text))
    if kepo_id and kepo_id in mentions:
        return True
    if _alias_in_text(text, aliases):
        return True
    low = text.lower()
    return "cómo vamos" in low or "como vamos" in low


def _name_variants(name: str) -> set[str]:
    clean = re.sub(r"\s+", " ", name.strip())
    if not clean or clean == "?":
        return set()
    variants = {clean}
    first = clean.split(" ", 1)[0]
    if len(first) >= 3:
        variants.add(first)
    return variants


def _starts_with_other_name(text: str, kepo_id: str, users: dict[str, str]) -> bool:
    stripped = text.strip()
    for user_id, name in users.items():
        if user_id == kepo_id:
            continue
        for variant in _name_variants(name):
            match = re.match(rf"^@?{re.escape(variant)}(?P<rest>.*)$", stripped, re.IGNORECASE)
            if not match:
                continue
            rest = match.group("rest")
            if re.match(r"^\s*[,;:!?]", rest):
                return True
            if DIRECTED_VERB_RE.match(rest.lstrip()):
                return True
    return False


def is_directed_to_someone_else(
    texts: list[str],
    kepo_id: str,
    aliases: list[str],
    users: dict[str, str],
) -> bool:
    raw = "\n".join(texts)
    if is_addressed_to_kepo(raw, kepo_id, aliases):
        return False
    mentions = set(MENTION_RE.findall(raw))
    if mentions and (not kepo_id or kepo_id not in mentions):
        return True
    return any(_starts_with_other_name(text, kepo_id, users) for text in texts if text.strip())


def _continuation_from_kepo(
    messages: list[dict[str, Any]],
    first_fresh_ts: int,
    kepo_id: str,
    kepo_app_id: str,
    conversation_window_ms: int,
) -> bool:
    previous = [
        message
        for message in messages
        if not message.get("deleted")
        and not message.get("subtype")
        and 0 < _timestamp(message) < first_fresh_ts
    ]
    if not previous:
        return False
    last_message = max(previous, key=_timestamp)
    age = first_fresh_ts - _timestamp(last_message)
    return age <= conversation_window_ms and _kepo_message(last_message, kepo_id, kepo_app_id)


def recent_context_messages(
    messages: list[dict[str, Any]],
    *,
    trigger_timestamp: int,
    trigger_message_id: str,
    kepo_id: str,
    kepo_app_id: str,
    context_window_ms: int = 1_800_000,
    limit: int = 12,
) -> list[dict[str, Any]]:
    """Return bounded conversation context strictly before one live event.

    Socket Mode routes only the triggering event so the cursor cannot swallow
    messages that arrive while a model turn is running. For references such as
    "recuérdame el deadline", the model still needs the immediately preceding
    human exchange. This selector keeps that context separate from the fresh
    event used by the routing and DM-policy decisions.
    """

    if trigger_timestamp <= 0 or limit <= 0:
        return []
    earliest = max(0, trigger_timestamp - max(0, context_window_ms))
    selected = []
    for message in messages:
        timestamp = _timestamp(message)
        if not (earliest <= timestamp < trigger_timestamp):
            continue
        if trigger_message_id and str(message.get("id") or "") == trigger_message_id:
            continue
        if message.get("deleted") or message.get("subtype"):
            continue
        if not ((message.get("text") or "").strip() or (message.get("files") or [])):
            continue
        if not (
            _user_message(message, kepo_id)
            or _kepo_message(message, kepo_id, kepo_app_id)
        ):
            continue
        selected.append(message)
    return sorted(selected, key=_timestamp)[-limit:]


def analyze_messages(
    messages: list[dict[str, Any]],
    *,
    last_ts: int,
    kepo_id: str,
    kepo_app_id: str,
    aliases: list[str],
    users: dict[str, str],
    conversation_window_ms: int = 1_800_000,
    attachment_window_ms: int = 300_000,
) -> dict[str, Any]:
    """Select the current turn and classify who it is for.

    A Pumble upload and its instruction are separate messages. If a fresh text
    clearly refers to a recent file from the same author, the file-only message
    is added back even when its timestamp is already behind ``last_ts``.
    """

    ordered = sorted(messages, key=_timestamp)
    fresh = [
        message
        for message in ordered
        if _timestamp(message) > last_ts
        and _user_message(message, kepo_id)
        and ((message.get("text") or "").strip() or (message.get("files") or []))
    ]
    if not fresh:
        return {
            "messages": [],
            "addressed": False,
            "directed_elsewhere": False,
            "continuing": False,
        }

    fresh_texts = [(message.get("text") or "").strip() for message in fresh]
    raw = "\n".join(text for text in fresh_texts if text)
    addressed = is_addressed_to_kepo(raw, kepo_id, aliases)
    directed_elsewhere = is_directed_to_someone_else(fresh_texts, kepo_id, aliases, users)
    first_fresh_ts = min(_timestamp(message) for message in fresh)
    continuing = _continuation_from_kepo(
        ordered,
        first_fresh_ts,
        kepo_id,
        kepo_app_id,
        conversation_window_ms,
    )

    selected_by_id = {
        str(message.get("id") or _timestamp(message)): message for message in fresh
    }
    should_pair_attachment = bool(raw) and not directed_elsewhere and (
        addressed or continuing or bool(ATTACHMENT_CUE_RE.search(raw))
    )
    if should_pair_attachment:
        for text_message in fresh:
            text = (text_message.get("text") or "").strip()
            if not text:
                continue
            text_ts = _timestamp(text_message)
            author = text_message.get("author")
            for candidate in ordered:
                candidate_ts = _timestamp(candidate)
                if not _user_message(candidate, kepo_id):
                    continue
                if candidate.get("author") != author:
                    continue
                if (candidate.get("text") or "").strip() or not (candidate.get("files") or []):
                    continue
                if not (0 < text_ts - candidate_ts <= attachment_window_ms):
                    continue
                key = str(candidate.get("id") or candidate_ts)
                selected_by_id[key] = candidate

    selected = sorted(selected_by_id.values(), key=_timestamp)
    return {
        "messages": selected,
        "addressed": addressed,
        "directed_elsewhere": directed_elsewhere,
        "continuing": continuing,
    }
