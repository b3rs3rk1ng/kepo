#!/usr/bin/env bash
# Secret-free Kepo messaging CLI. Every side effect is validated and executed
# by kepo-actions.service outside the managed model sandbox.
set -euo pipefail

MISSION="${MISSION:-$HOME/kepo}"
ACTIONS="$MISSION/kepo_actions.py"
WAIT_SECONDS="${KEPO_ACTION_WAIT_SECONDS:-20}"

enqueue_text() {
  local kind="$1" run_at="$2" wait_seconds="$3" text_value="$4"
  shift 4
  printf '%s' "$text_value" | "$ACTIONS" enqueue \
    --kind "$kind" --run-at "$run_at" --wait-seconds "$wait_seconds" \
    --read-text "$@"
}

enqueue_plain() {
  local kind="$1" wait_seconds="$2"
  shift 2
  "$ACTIONS" enqueue --kind "$kind" --run-at now \
    --wait-seconds "$wait_seconds" "$@"
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  whois)
    "$ACTIONS" whois "${1:-}" ;;
  channels)
    "$ACTIONS" channels ;;
  chan)
    "$ACTIONS" channel "${1:-}" ;;
  dm)
    uid="${1:-}"; shift || true
    enqueue_text dm now "$WAIT_SECONDS" "$*" --target "$uid" ;;
  schedule-dm)
    uid="${1:-}"; run_at="${2:-}"; shift 2 || true
    enqueue_text dm "$run_at" 0 "$*" --target "$uid" ;;
  post)
    cid="${1:-}"; shift || true
    enqueue_text post now "$WAIT_SECONDS" "$*" --target "$cid" ;;
  schedule-post)
    cid="${1:-}"; run_at="${2:-}"; shift 2 || true
    enqueue_text post "$run_at" 0 "$*" --target "$cid" ;;
  react)
    enqueue_plain react "$WAIT_SECONDS" --target "${1:-}" \
      --message-id "${2:-}" --emoji "${3:-}" ;;
  unreact)
    enqueue_plain unreact "$WAIT_SECONDS" --target "${1:-}" \
      --message-id "${2:-}" --emoji "${3:-}" ;;
  reply)
    cid="${1:-}"; root="${2:-}"; shift 2 || true
    enqueue_text reply now "$WAIT_SECONDS" "$*" \
      --target "$cid" --thread-root "$root" ;;
  fetch)
    enqueue_plain fetch "$WAIT_SECONDS" --target "${1:-}" \
      --message-id "${2:-}" ;;
  replies)
    enqueue_plain replies "$WAIT_SECONDS" --target "${1:-}" \
      --thread-root "${2:-}" --limit "${3:-100}" ;;
  edit)
    cid="${1:-}"; mid="${2:-}"; shift 2 || true
    enqueue_text edit now "$WAIT_SECONDS" "$*" \
      --target "$cid" --message-id "$mid" ;;
  delete)
    enqueue_plain delete "$WAIT_SECONDS" --target "${1:-}" \
      --message-id "${2:-}" ;;
  upload)
    enqueue_plain upload "$WAIT_SECONDS" --file-path "${1:-}" --name "${2:-}" ;;
  file)
    cid="${1:-}"; path="${2:-}"; shift 2 || true
    enqueue_text file now "$WAIT_SECONDS" "$*" \
      --target "$cid" --file-path "$path" ;;
  status)
    text_value="${1:-}"; emoji="${2:-:speech_balloon:}"
    enqueue_text status now "$WAIT_SECONDS" "$text_value" --emoji "$emoji" ;;
  call)
    enqueue_plain call "$WAIT_SECONDS" ;;
  action)
    "$ACTIONS" status "${1:-}" ;;
  await)
    "$ACTIONS" status "${1:-}" --wait-seconds "${2:-30}" ;;
  actions)
    if [ -n "${1:-}" ]; then
      "$ACTIONS" list --status "$1" --limit "${2:-20}"
    else
      "$ACTIONS" list --limit "${2:-20}"
    fi ;;
  *)
    echo "uso: pm.sh whois [f] | channels | chan <nombre> | dm <userId> <txt> | schedule-dm <userId> <ISO|+2m> <txt> | post <channelId> <txt> | schedule-post <channelId> <ISO|+2m> <txt> | react <channelId> <messageId> <emoji> | unreact <channelId> <messageId> <emoji> | reply <channelId> <rootId> <txt> | fetch <channelId> <messageId> | replies <channelId> <rootId> [limit] | edit <channelId> <messageId> <txt> | delete <channelId> <messageId> | upload <path> [name] | file <channelId> <path> <txt> | status <txt> [emoji] | call | action <id> | await <id> [segundos] | actions [estado]" >&2
    exit 1 ;;
esac
