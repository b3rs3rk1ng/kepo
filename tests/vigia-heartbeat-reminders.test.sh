#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_RUNTIME="$(mktemp -d)"
trap 'rm -rf -- "$TEST_RUNTIME"' EXIT

mkdir -p "$TEST_RUNTIME/.state" "$TEST_RUNTIME/bin"
cp "$ROOT/kepo_reminders.py" "$TEST_RUNTIME/kepo_reminders.py"

cat > "$TEST_RUNTIME/run-codex.sh" <<'SH'
#!/usr/bin/env bash
cat > "$MISSION/prompt.log"
printf '%s\n' '{"result":"SILENCIO","session_id":"test","usage":{}}'
SH

cat > "$TEST_RUNTIME/pm.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$MISSION/actions.log"
printf '%s\n' '{"status":"succeeded","delivered":true}'
SH

printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$TEST_RUNTIME/bin/timeout"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_RUNTIME/bin/flock"
printf '%s\n' \
  'KEPO_ALLOWED_DM_IDS=bbbbbbbbbbbbbbbbbbbbbbbb' \
  'ADMIN_USER_ID=aaaaaaaaaaaaaaaaaaaaaaaa' \
  'KEPO_TIMEZONE=America/Lima' \
  'PUMBLE_APP_KEY=test' \
  'PUMBLE_APP_ID=kepo-app' \
  > "$TEST_RUNTIME/vigia.env"
chmod +x \
  "$TEST_RUNTIME/kepo_reminders.py" \
  "$TEST_RUNTIME/run-codex.sh" \
  "$TEST_RUNTIME/pm.sh" \
  "$TEST_RUNTIME/bin/timeout" \
  "$TEST_RUNTIME/bin/flock"
export PATH="$TEST_RUNTIME/bin:$PATH"
export KEPO_TIMEZONE=America/Lima

MISSION="$TEST_RUNTIME" ADMIN_USER_ID=aaaaaaaaaaaaaaaaaaaaaaaa \
  "$TEST_RUNTIME/kepo_reminders.py" add \
  --kind entrega \
  --title "Revisión del documento de ejemplo" \
  --owner-name "Member Example" \
  --due-at "2026-08-13T19:00:00-05:00" \
  --evidence "Pumble #example" >/dev/null

MISSION="$TEST_RUNTIME" KEPO_NOW="2026-08-13T19:00:00-05:00" \
  bash "$ROOT/vigia-heartbeat.sh"

python3 - "$TEST_RUNTIME" <<'PY'
import json
import pathlib
import sys

runtime = pathlib.Path(sys.argv[1])
actions = runtime.joinpath("actions.log").read_text(encoding="utf-8").splitlines()
assert len(actions) == 1, actions
assert actions[0].startswith("dm\taaaaaaaaaaaaaaaaaaaaaaaa\t"), actions
assert "entrega pendiente" in actions[0], actions
assert "reunión" not in actions[0], actions

memory = runtime.joinpath("memory.md").read_text(encoding="utf-8")
start = memory.index("```json") + len("```json")
end = memory.index("```", start)
items = json.loads(memory[start:end])
assert items[0]["kind"] == "entrega", items
assert items[0]["last_notified_at"] == "2026-08-13T19:00:00-05:00", items

prompt = runtime.joinpath("prompt.log").read_text(encoding="utf-8")
assert "AGENDA CANÓNICA ACTIVA" in prompt, prompt
assert '"kind": "entrega"' in prompt, prompt
PY

# A later heartbeat must not deliver the same reminder again.
MISSION="$TEST_RUNTIME" KEPO_NOW="2026-08-13T21:00:00-05:00" \
  bash "$ROOT/vigia-heartbeat.sh"

test "$(wc -l < "$TEST_RUNTIME/actions.log" | tr -d ' ')" = "1"
