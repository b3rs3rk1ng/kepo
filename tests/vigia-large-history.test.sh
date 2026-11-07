#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_RUNTIME="$(mktemp -d)"
CHANNEL_ID="aaaaaaaaaaaaaaaaaaaaaaaa"
trap 'rm -rf -- "$TEST_RUNTIME"' EXIT

mkdir -p "$TEST_RUNTIME/.state" "$TEST_RUNTIME/people" "$TEST_RUNTIME/bin"
cp "$ROOT/tests/fixtures/pumble-app-api.py" "$TEST_RUNTIME/pumble-app-api.py"
cp "$ROOT/tests/fixtures/run-codex.sh" "$TEST_RUNTIME/run-codex.sh"
cp "$ROOT/kepo_policy.py" "$TEST_RUNTIME/kepo_policy.py"
cp "$ROOT/kepo_reminders.py" "$TEST_RUNTIME/kepo_reminders.py"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_RUNTIME/pm.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_RUNTIME/bin/flock"
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$TEST_RUNTIME/bin/timeout"
printf '%s\n' \
  'KEPO_ALLOWED_DM_IDS=bbbbbbbbbbbbbbbbbbbbbbbb' \
  'ADMIN_USER_ID=admin' \
  'KEPO_TIMEZONE=America/Lima' \
  'PUMBLE_APP_KEY=test' \
  'PUMBLE_APP_ID=kepo-app' \
  'ROUTER_MODEL=router' \
  'LIGHT_MODEL=light' \
  'HEAVY_MODEL=heavy' \
  > "$TEST_RUNTIME/vigia.env"
chmod +x "$TEST_RUNTIME/pumble-app-api.py" "$TEST_RUNTIME/run-codex.sh" "$TEST_RUNTIME/kepo_reminders.py" "$TEST_RUNTIME/pm.sh" "$TEST_RUNTIME/bin/flock" "$TEST_RUNTIME/bin/timeout"
export PATH="$TEST_RUNTIME/bin:$PATH"
export KEPO_TIMEZONE=America/Lima

MISSION="$TEST_RUNTIME" ADMIN_USER_ID=admin "$TEST_RUNTIME/kepo_reminders.py" add \
  --kind entrega \
  --title "Revisión del documento de ejemplo" \
  --owner-name "Member Example" \
  --owner-id "bbbbbbbbbbbbbbbbbbbbbbbb" \
  --due-at "2030-08-13T19:00:00-05:00" \
  --evidence "Pumble #example" >/dev/null

# Main path: one WebSocket event can itself be larger than MAX_ARG_STRLEN. The
# event remains the only fresh message while recent history is read from a file.
python3 - "$TEST_RUNTIME/event.json" "$CHANNEL_ID" <<'PY'
import json
import pathlib
import sys

event_file = pathlib.Path(sys.argv[1])
channel_id = sys.argv[2]
event_file.write_text(json.dumps({
    "event": "NEW_MESSAGE",
    "body": {
        "channelId": channel_id,
        "mId": "event-message",
        "author": "bbbbbbbbbbbbbbbbbbbbbbbb",
        "tx": "Kepo, procesa esto: " + ("y" * 140_000) + " FIN_EVENTO",
        "tsm": 1_000,
    },
}), encoding="utf-8")
PY

MISSION="$TEST_RUNTIME" KEPO_FORCE_PROCESS=1 bash "$ROOT/vigia.sh" \
  --event "$CHANNEL_ID" event-message '' "$TEST_RUNTIME/event.json"

python3 - "$TEST_RUNTIME" "$CHANNEL_ID" <<'PY'
import json
import pathlib
import sys

runtime = pathlib.Path(sys.argv[1])
channel_id = sys.argv[2]
sent = [json.loads(line) for line in (runtime / "sent.log").read_text(encoding="utf-8").splitlines()]
assert sent == [{"channelId": channel_id, "text": "Respuesta determinista"}], sent
prompt = (runtime / "prompt.log").read_text(encoding="utf-8")
assert "FIN_EVENTO" in prompt
assert "AGENDA CANÓNICA DE COMPROMISOS" in prompt
assert '"kind": "entrega"' in prompt
assert "Una entrega nunca es reunión" in prompt
commands = (runtime / "commands.log").read_text(encoding="utf-8").splitlines()
assert "listMessages" in commands, commands
PY

# Regression for separate-event context: Member's deadline answer was a separate
# event 14 seconds before Owner asked Kepo to remember it. It must be present as
# context, while a later message must not leak backward into this turn.
rm -f \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.last_ts" \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.lastact" \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.session" \
  "$TEST_RUNTIME/sent.log" \
  "$TEST_RUNTIME/prompt.log" \
  "$TEST_RUNTIME/commands.log"

python3 - "$TEST_RUNTIME/history.json" "$TEST_RUNTIME/deadline-event.json" "$CHANNEL_ID" <<'PY'
import json
import pathlib
import sys

history_path = pathlib.Path(sys.argv[1])
event_path = pathlib.Path(sys.argv[2])
channel_id = sys.argv[3]
kepo_id = "222222222222222222222222"
member_id = "bbbbbbbbbbbbbbbbbbbbbbbb"
messages = [
    {
        "id": "request",
        "author": kepo_id,
        "authorAppId": "kepo-app",
        "text": "Member, revisa el documento de prueba cuando puedas.",
        "timestampMilli": 1_786_462_366_000,
        "files": [], "subtype": "", "deleted": False,
    },
    {
        "id": "question",
        "author": "admin",
        "text": f"Para cuando lo puedes tener <<@{member_id}>>",
        "timestampMilli": 1_786_462_384_000,
        "files": [], "subtype": "", "deleted": False,
    },
    {
        "id": "new-deadline",
        "author": member_id,
        "text": "El jueves a las 19:00",
        "timestampMilli": 1_786_462_444_000,
        "files": [], "subtype": "", "deleted": False,
    },
    {
        "id": "trigger",
        "author": "admin",
        "text": f"<<@{kepo_id}>> recuerda el plazo de ejemplo",
        "timestampMilli": 1_786_462_458_000,
        "files": [], "subtype": "", "deleted": False,
    },
    {
        "id": "future",
        "author": "admin",
        "text": "Gracias Member",
        "timestampMilli": 1_786_462_463_000,
        "files": [], "subtype": "", "deleted": False,
    },
]
history_path.write_text(json.dumps({"messages": messages}), encoding="utf-8")
event_path.write_text(json.dumps({
    "event": "NEW_MESSAGE",
    "body": {
        "channelId": channel_id,
        "mId": "trigger",
        "author": "admin",
        "tx": f"<<@{kepo_id}>> recuerda el plazo de ejemplo",
        "tsm": 1_786_462_458_000,
    },
}), encoding="utf-8")
PY

MISSION="$TEST_RUNTIME" KEPO_FORCE_PROCESS=1 bash "$ROOT/vigia.sh" \
  --event "$CHANNEL_ID" trigger '' "$TEST_RUNTIME/deadline-event.json"

python3 - "$TEST_RUNTIME" "$CHANNEL_ID" <<'PY'
import pathlib
import sys

runtime = pathlib.Path(sys.argv[1])
channel_id = sys.argv[2]
prompt = (runtime / "prompt.log").read_text(encoding="utf-8")
assert "[Contexto reciente anterior al mensaje actual" in prompt, prompt
assert "El jueves a las 19:00" in prompt, prompt
assert "2026-08-11T10:34:04-05:00" in prompt, prompt
assert "[Mensaje actual]" in prompt, prompt
assert "Gracias Member" not in prompt, prompt
assert (runtime / ".state" / f"{channel_id}.last_ts").read_text().strip() == "1786462458000"
PY

rm -f "$TEST_RUNTIME/history.json"

# Reset only this channel's deterministic state, then exercise the recovery
# poller independently with a 100-message page larger than MAX_ARG_STRLEN.
rm -f \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.last_ts" \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.lastact" \
  "$TEST_RUNTIME/.state/$CHANNEL_ID.session" \
  "$TEST_RUNTIME/sent.log" \
  "$TEST_RUNTIME/prompt.log" \
  "$TEST_RUNTIME/commands.log"

payload_size=$(MISSION="$TEST_RUNTIME" "$TEST_RUNTIME/pumble-app-api.py" listMessages "$CHANNEL_ID" | wc -c | tr -d ' ')
if [ "$payload_size" -le 131072 ]; then
  echo "fixture must exceed Linux MAX_ARG_STRLEN, got $payload_size bytes" >&2
  exit 1
fi

MISSION="$TEST_RUNTIME" KEPO_FORCE_PROCESS=1 bash "$ROOT/vigia.sh" --channel "$CHANNEL_ID"

python3 - "$TEST_RUNTIME" "$CHANNEL_ID" <<'PY'
import json
import pathlib
import sys

runtime = pathlib.Path(sys.argv[1])
channel_id = sys.argv[2]
sent = [json.loads(line) for line in (runtime / "sent.log").read_text(encoding="utf-8").splitlines()]
assert sent == [{"channelId": channel_id, "text": "Respuesta determinista"}], sent
prompt = (runtime / "prompt.log").read_text(encoding="utf-8")
assert "Member Example" in prompt
assert "Kepo, prueba determinista" in prompt
assert (runtime / ".state" / f"{channel_id}.last_ts").read_text().strip() == "100"
PY

# The same 100-message page is a deterministic duplicate. The timestamp cursor
# must prevent a second response.
MISSION="$TEST_RUNTIME" KEPO_FORCE_PROCESS=1 bash "$ROOT/vigia.sh" --channel "$CHANNEL_ID"

python3 - "$TEST_RUNTIME" <<'PY'
import pathlib
import sys

runtime = pathlib.Path(sys.argv[1])
assert len((runtime / "sent.log").read_text(encoding="utf-8").splitlines()) == 1
PY

if grep -q 'Argument list too long' "$TEST_RUNTIME/.state/loop.log" 2>/dev/null; then
  echo "large history still crossed argv/env transport" >&2
  exit 1
fi

# Pumble's real Socket Mode schema uses aId/aaId. A message emitted by Kepo
# must be discarded before DM policy can answer it and create a feedback loop.
rm -f "$TEST_RUNTIME/sent.log" "$TEST_RUNTIME/prompt.log"
python3 - "$TEST_RUNTIME/own-event.json" "$CHANNEL_ID" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
channel_id = sys.argv[2]
path.write_text(json.dumps({
    "eventType": "NEW_MESSAGE",
    "body": {
        "cId": channel_id,
        "mId": "own-message",
        "aId": "222222222222222222222222",
        "aaId": "kepo-app",
        "tx": "Para hablar con Kepo usa un canal general del equipo.",
        "tsm": 2_000,
        "ty": "NEW_MESSAGE",
    },
}), encoding="utf-8")
PY

MISSION="$TEST_RUNTIME" KEPO_FORCE_PROCESS=1 bash "$ROOT/vigia.sh" \
  --event "$CHANNEL_ID" own-message '' "$TEST_RUNTIME/own-event.json"

if [ -s "$TEST_RUNTIME/sent.log" ] || [ -s "$TEST_RUNTIME/prompt.log" ]; then
  echo "own compact event triggered a response" >&2
  exit 1
fi
