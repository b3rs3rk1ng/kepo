#!/bin/bash
# Run Codex headless and emit a Claude-compatible JSON envelope:
# {"result":"...","session_id":"...","usage":{...}}
set -u

export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

MISSION="${MISSION:-$HOME/kepo}"
STATE="${STATE:-$MISSION/.state}"
LOG="${LOG:-$STATE/codex.log}"
mkdir -p "$STATE"

MODEL=""
SESSION=""
IMAGES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --model)
      MODEL="${2:-}"
      shift 2
      ;;
    --resume)
      SESSION="${2:-}"
      shift 2
      ;;
    --image)
      IMAGES+=("${2:-}")
      shift 2
      ;;
    *)
      echo "run-codex.sh: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

PROMPT_FILE=$(mktemp "$STATE/codex-prompt.XXXXXX")
OUT_FILE=$(mktemp "$STATE/codex-jsonl.XXXXXX")
MSG_FILE=$(mktemp "$STATE/codex-final.XXXXXX")
trap 'rm -f "$PROMPT_FILE" "$OUT_FILE" "$MSG_FILE"' EXIT
cat > "$PROMPT_FILE"

MODEL_ARG=()
EFFORT_ARG=()
case "$MODEL" in
  router)
    [ -n "${CODEX_ROUTER_MODEL:-}" ] && MODEL_ARG=(-m "$CODEX_ROUTER_MODEL")
    [ -n "${CODEX_ROUTER_EFFORT:-}" ] && EFFORT_ARG=(-c "model_reasoning_effort=\"$CODEX_ROUTER_EFFORT\"")
    ;;
  light)
    [ -n "${CODEX_LIGHT_MODEL:-}" ] && MODEL_ARG=(-m "$CODEX_LIGHT_MODEL")
    [ -n "${CODEX_LIGHT_EFFORT:-}" ] && EFFORT_ARG=(-c "model_reasoning_effort=\"$CODEX_LIGHT_EFFORT\"")
    ;;
  heavy)
    [ -n "${CODEX_HEAVY_MODEL:-}" ] && MODEL_ARG=(-m "$CODEX_HEAVY_MODEL")
    [ -n "${CODEX_HEAVY_EFFORT:-}" ] && EFFORT_ARG=(-c "model_reasoning_effort=\"$CODEX_HEAVY_EFFORT\"")
    ;;
  *)
    [ -n "${CODEX_MODEL:-}" ] && MODEL_ARG=(-m "$CODEX_MODEL")
    [ -n "${CODEX_EFFORT:-}" ] && EFFORT_ARG=(-c "model_reasoning_effort=\"$CODEX_EFFORT\"")
    ;;
esac

IMAGE_ARGS=()
for img in "${IMAGES[@]}"; do
  [ -n "$img" ] && [ -f "$img" ] && IMAGE_ARGS+=(-i "$img")
done

if [ -n "$SESSION" ]; then
  CMD=(codex exec resume --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox -o "$MSG_FILE" "${MODEL_ARG[@]}" "${EFFORT_ARG[@]}" "${IMAGE_ARGS[@]}" "$SESSION" -)
else
  CMD=(codex exec --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox -o "$MSG_FILE" "${MODEL_ARG[@]}" "${EFFORT_ARG[@]}" "${IMAGE_ARGS[@]}" -)
fi

if ! (cd "$MISSION" && "${CMD[@]}" < "$PROMPT_FILE" > "$OUT_FILE" 2>>"$LOG"); then
  {
    echo "[$(date -Is)] codex failed model=${MODEL:-default} session=${SESSION:-new} args=${MODEL_ARG[*]:-default-model} ${EFFORT_ARG[*]:-default-effort}"
    tail -n 20 "$OUT_FILE" 2>/dev/null || true
  } >> "$LOG"
  exit 1
fi

MSG_FILE="$MSG_FILE" OUT_FILE="$OUT_FILE" python3 <<'PY'
import json
import os

result = ""
try:
    with open(os.environ["MSG_FILE"], "r", encoding="utf-8") as f:
        result = f.read()
except Exception:
    result = ""

thread_id = ""
usage = {}
commands = []
try:
    with open(os.environ["OUT_FILE"], "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except Exception:
                continue
            if event.get("type") == "thread.started":
                thread_id = event.get("thread_id") or thread_id
            if event.get("type") == "turn.completed":
                usage = event.get("usage") or usage
            item = event.get("item") or {}
            if item.get("type") == "command_execution" and item.get("command"):
                commands.append(item.get("command"))
            if item.get("type") == "agent_message" and item.get("text"):
                result = item.get("text") or result
except Exception:
    pass

print(json.dumps({
    "result": result,
    "session_id": thread_id,
    "usage": usage,
    "commands": commands,
    "total_cost_usd": None,
}, ensure_ascii=False))
PY
