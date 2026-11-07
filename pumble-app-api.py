#!/usr/bin/env python3
import json
import mimetypes
import os
import secrets
import sys
import time
import urllib.parse
import urllib.request

BASE = os.environ.get("PUMBLE_API_URL", "https://api-ga.pumble.com")
FILE_BASE = os.environ.get("PUMBLE_FILEUPLOAD_URL", "https://files.pumble.com")
ACTION_MARKER_BOUNDARY = "\u2063\u2063"


def load_env_file():
    mission = os.environ.get("MISSION") or os.path.expanduser("~/kepo")
    env_path = os.path.join(os.path.expanduser(mission), "vigia.env")
    if not os.path.exists(env_path):
        return
    with open(env_path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            os.environ.setdefault(k, v)


load_env_file()
APP_KEY = os.environ["PUMBLE_APP_KEY"]
TOKEN = os.environ.get("PUMBLE_BOT_TOKEN") or os.environ["PUMBLE_USER_TOKEN"]


def request(path, method="GET", data=None, base=BASE, headers=None, raw_body=None):
    body = raw_body if raw_body is not None else (None if data is None else json.dumps(data).encode("utf-8"))
    req_headers = {
        "token": TOKEN,
        "x-app-token": APP_KEY,
        "accept": "application/json",
    }
    if raw_body is None:
        req_headers["content-type"] = "application/json"
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(base + path, method=method, data=body, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            raw = res.read().decode("utf-8")
            if not raw:
                return None
            return json.loads(raw)
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        raise RuntimeError(f"HTTP {e.code} {method} {path}: {detail}") from e


def multipart_file(field, path, name=None, mime_type=None):
    filename = name or os.path.basename(path)
    mime_type = mime_type or mimetypes.guess_type(filename)[0] or "application/octet-stream"
    boundary = "----kepo" + secrets.token_hex(16)
    with open(path, "rb") as f:
        content = f.read()
    parts = [
        (f"--{boundary}\r\n").encode(),
        (f'Content-Disposition: form-data; name="{field}"; filename="{filename}"\r\n').encode(),
        (f"Content-Type: {mime_type}\r\n\r\n").encode(),
        content,
        (f"\r\n--{boundary}--\r\n").encode(),
    ]
    return b"".join(parts), f"multipart/form-data; boundary={boundary}", filename


def upload_file(path, name=None):
    if not os.path.exists(path):
        raise SystemExit(f"file not found: {path}")
    filename = name or os.path.basename(path)
    length = os.path.getsize(path)
    token = request("/v1/files/upload/token", "POST", {"filename": filename, "length": length})
    body, content_type, filename = multipart_file("file", path, filename)
    upload_headers = {"content-type": content_type, "authtoken": token.get("token", "")}
    if token.get("remoteProductToken"):
        upload_headers["Remote-Product-Token"] = token.get("remoteProductToken")
    uploaded = request(
        "/upload/files",
        "POST",
        base=FILE_BASE,
        raw_body=body,
        headers=upload_headers,
    )
    return request("/v1/files/upload/complete", "POST", uploaded)


def emit(data):
    print(json.dumps(data, ensure_ascii=False))


def reaction_code(value):
    v = (value or "").strip()
    aliases = {
        "like": ":+1:",
        "thumbsup": ":+1:",
        "thumbs_up": ":+1:",
        "+1": ":+1:",
        "👍": ":+1:",
        "fire": ":fire:",
        "flame": ":fire:",
        "🔥": ":fire:",
        "eyes": ":eyes:",
        "seen": ":eyes:",
        "👀": ":eyes:",
        "check": ":white_check_mark:",
        "done": ":white_check_mark:",
        "ok": ":white_check_mark:",
        "✅": ":white_check_mark:",
        "heart": ":heart:",
        "❤️": ":heart:",
        "❤": ":heart:",
    }
    low = v.lower()
    if low in aliases:
        return aliases[low]
    if v.startswith(":") and v.endswith(":") and len(v) >= 3:
        return v
    return f":{v.strip(':')}:"


def message_items(data):
    if isinstance(data, list):
        return data
    if isinstance(data, dict):
        for key in ("messages", "data"):
            if isinstance(data.get(key), list):
                return data[key]
    return []


def action_marker(local_id):
    if not local_id:
        return ""
    bits = "".join(f"{byte:08b}" for byte in local_id.encode("utf-8"))
    encoded = "".join("\u200b" if bit == "0" else "\u200c" for bit in bits)
    return ACTION_MARKER_BOUNDARY + encoded + "\u2063"


def marked_text(text, local_id):
    marker = action_marker(local_id)
    if not marker or marker in text:
        return text
    return text + marker


def find_by_local_id(channel_id, local_id, thread_root=""):
    if not local_id:
        return None
    qs = urllib.parse.urlencode({"limit": "100"})
    if thread_root:
        path = (
            f"/v1/channels/{urllib.parse.quote(channel_id)}/messages/"
            f"{urllib.parse.quote(thread_root)}/replies?{qs}"
        )
    else:
        path = f"/v1/channels/{urllib.parse.quote(channel_id)}/messages?{qs}"
    data = request(path)
    marker = action_marker(local_id)
    for message in message_items(data):
        if message.get("localId") == local_id or marker in str(message.get("text") or ""):
            return message
    return None


def send_message(channel_id, text, local_id="", files=None, thread_root=""):
    existing = find_by_local_id(channel_id, local_id, thread_root)
    if existing is not None:
        return existing
    body = {"text": marked_text(text, local_id)}
    if local_id:
        body["localId"] = local_id
    if files:
        body["files"] = files
    if thread_root:
        path = (
            f"/v1/channels/{urllib.parse.quote(channel_id)}/messages/"
            f"{urllib.parse.quote(thread_root)}"
        )
    else:
        path = f"/v1/channels/{urllib.parse.quote(channel_id)}/messages"
    return request(path, "POST", body)


def main():
    if len(sys.argv) < 2:
        raise SystemExit("usage: pumble-app-api.py <command> [args...]")
    cmd = sys.argv[1]
    if cmd == "myInfo":
        me = request("/oauth2/me")
        emit({"id": me.get("workspaceUserId"), "name": me.get("workspaceUserName"), **me})
    elif cmd == "listUsers":
        emit(request("/v1/workspaceUsers"))
    elif cmd == "listChannels":
        emit(request("/v1/channels"))
    elif cmd == "listMessages":
        cid = sys.argv[2]
        limit = max(1, min(int(sys.argv[3]) if len(sys.argv) > 3 else 100, 100))
        qs = urllib.parse.urlencode({"limit": str(limit)})
        emit(request(f"/v1/channels/{urllib.parse.quote(cid)}/messages?{qs}"))
    elif cmd == "sendMessage":
        cid = sys.argv[2]
        local_id = sys.argv[3] if len(sys.argv) > 3 else ""
        text = sys.stdin.read()
        emit(send_message(cid, text, local_id))
    elif cmd == "react":
        # channelId is accepted for operator ergonomics and future API variants; the app API only needs messageId.
        _cid = sys.argv[2]
        mid = sys.argv[3]
        code = reaction_code(sys.argv[4])
        data = {"code": code, "skinTone": int(sys.argv[5]) if len(sys.argv) > 5 and sys.argv[5] else 1}
        result = request(f"/v1/messages/{urllib.parse.quote(mid)}/reactions", "POST", data)
        emit({"ok": True, "messageId": mid, "reaction": code, "result": result})
    elif cmd == "unreact":
        _cid = sys.argv[2]
        mid = sys.argv[3]
        code = reaction_code(sys.argv[4])
        data = {"code": code, "skinTone": int(sys.argv[5]) if len(sys.argv) > 5 and sys.argv[5] else 1}
        result = request(f"/v1/messages/{urllib.parse.quote(mid)}/reactions", "DELETE", data)
        emit({"ok": True, "messageId": mid, "reaction": code, "result": result})
    elif cmd == "fetchMessage":
        cid = sys.argv[2]
        mid = sys.argv[3]
        emit(request(f"/v1/channels/{urllib.parse.quote(cid)}/messages/{urllib.parse.quote(mid)}"))
    elif cmd == "reply":
        cid = sys.argv[2]
        root = sys.argv[3]
        local_id = sys.argv[4] if len(sys.argv) > 4 else ""
        text = sys.stdin.read()
        emit(send_message(cid, text, local_id, thread_root=root))
    elif cmd == "threadReplies":
        cid = sys.argv[2]
        root = sys.argv[3]
        qs = urllib.parse.urlencode({"limit": sys.argv[4] if len(sys.argv) > 4 else "100"})
        emit(request(f"/v1/channels/{urllib.parse.quote(cid)}/messages/{urllib.parse.quote(root)}/replies?{qs}"))
    elif cmd == "editMessage":
        cid = sys.argv[2]
        mid = sys.argv[3]
        text = sys.stdin.read()
        emit(request(f"/v1/channels/{urllib.parse.quote(cid)}/messages/{urllib.parse.quote(mid)}", "PUT", {"text": text}))
    elif cmd == "deleteMessage":
        cid = sys.argv[2]
        mid = sys.argv[3]
        result = request(f"/v1/channels/{urllib.parse.quote(cid)}/messages/{urllib.parse.quote(mid)}", "DELETE")
        emit({"ok": True, "channelId": cid, "messageId": mid, "result": result})
    elif cmd == "uploadFile":
        path = sys.argv[2]
        name = sys.argv[3] if len(sys.argv) > 3 else None
        emit(upload_file(path, name))
    elif cmd == "sendFile":
        cid = sys.argv[2]
        path = sys.argv[3]
        local_id = sys.argv[4] if len(sys.argv) > 4 else ""
        text = sys.stdin.read()
        existing = find_by_local_id(cid, local_id)
        if existing is not None:
            emit(existing)
            return
        f = upload_file(path, os.path.basename(path))
        emit(send_message(cid, text, local_id, files=[f.get("id")]))
    elif cmd == "updateStatus":
        status = sys.argv[2] if len(sys.argv) > 2 else ""
        code = reaction_code(sys.argv[3] if len(sys.argv) > 3 else ":speech_balloon:")
        expires_at = int((time.time() + 365 * 24 * 60 * 60) * 1000)
        emit(request("/v1/workspaceUsers/customStatus", "PUT", {"status": status, "code": code, "expiration": "custom", "expiresAt": expires_at, "pausedNotifications": False}))
    elif cmd == "createCall":
        emit(request("/v1/calls/permanent", "POST", {}))
    elif cmd == "dmUser":
        user_id = sys.argv[2]
        local_id = sys.argv[3] if len(sys.argv) > 3 else ""
        text = sys.stdin.read()
        me = request("/oauth2/me")
        bot_id = me["workspaceUserId"]
        participant_ids = ",".join([bot_id, user_id])
        path = "/v1/channels/direct?" + urllib.parse.urlencode({"participantIds": participant_ids})
        try:
            direct = request(path)
        except Exception:
            direct = request("/v1/channels/direct", "POST", {"participantIds": [user_id]})
        cid = (direct.get("channel") or direct).get("id")
        emit(send_message(cid, text, local_id))
    elif cmd == "chan":
        name = sys.argv[2].lower()
        channels = request("/v1/channels")
        for item in channels:
            c = item.get("channel", item)
            if (c.get("name") or "").lower() == name:
                print(c.get("id") or "")
                return
        print("")
    else:
        raise SystemExit(f"unknown command: {cmd}")


if __name__ == "__main__":
    main()
