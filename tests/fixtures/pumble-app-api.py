#!/usr/bin/env python3
import json
import os
import sys

CHANNEL_ID = "aaaaaaaaaaaaaaaaaaaaaaaa"
MEMBER_ID = "bbbbbbbbbbbbbbbbbbbbbbbb"
KEPO_ID = "222222222222222222222222"

mission = os.environ["MISSION"]
command = sys.argv[1]
with open(os.path.join(mission, "commands.log"), "a", encoding="utf-8") as log:
    log.write(command + "\n")

if command == "myInfo":
    print(json.dumps({"id": KEPO_ID}))
elif command == "listUsers":
    print(json.dumps([
        {"id": "admin", "name": "Owner Example"},
        {"id": MEMBER_ID, "name": "Member Example"},
        {"id": KEPO_ID, "name": "Kepo"},
    ]))
elif command == "listChannels":
    print(json.dumps([{
        "channel": {
            "id": CHANNEL_ID,
            "channelType": "DIRECT",
            "name": "",
            "isMember": True,
        },
        "users": [MEMBER_ID, KEPO_ID],
    }]))
elif command == "listMessages":
    history_path = os.path.join(mission, "history.json")
    if os.path.exists(history_path):
        with open(history_path, encoding="utf-8") as history:
            print(json.dumps(json.load(history)))
        raise SystemExit
    messages = []
    for index in range(1, 100):
        messages.append({
            "id": f"message-{index}",
            "author": MEMBER_ID,
            "text": "x" * 1500,
            "timestampMilli": index,
            "files": [],
            "subtype": "",
            "deleted": False,
        })
    messages.append({
        "id": "message-100",
        "author": MEMBER_ID,
        "text": "Kepo, prueba determinista",
        "timestampMilli": 100,
        "files": [],
        "subtype": "",
        "deleted": False,
    })
    print(json.dumps({"messages": messages}))
elif command == "threadReplies":
    print(json.dumps({"messages": []}))
elif command == "sendMessage":
    text = sys.stdin.read()
    channel_id = sys.argv[2]
    with open(os.path.join(mission, "sent.log"), "a", encoding="utf-8") as sent:
        sent.write(json.dumps({"channelId": channel_id, "text": text}, ensure_ascii=False) + "\n")
    print(json.dumps({"ok": True}))
elif command == "reply":
    raise SystemExit("reply was not expected")
else:
    raise SystemExit(f"unexpected command: {command}")
