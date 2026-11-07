#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="${KEPO_HOST:?Set KEPO_HOST to the target SSH host}"
DEST="${KEPO_DEST:?Set KEPO_DEST to the absolute target runtime directory}"
[[ "$HOST" =~ ^[a-zA-Z0-9_.@-]+$ ]] || { echo "Invalid KEPO_HOST" >&2; exit 2; }
[[ "$DEST" =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo "Invalid KEPO_DEST" >&2; exit 2; }
DRY_RUN="${KEPO_DEPLOY_DRY_RUN:-0}"

EXCLUDES=(
  --exclude ".git"
  --exclude ".git/"
  --exclude ".state/"
  --exclude "archive/"
  --exclude "people/"
  --exclude "public/"
  --exclude "work/"
  --exclude "__pycache__/"
  --exclude "node_modules/"
  --exclude "vigia.env"
  --exclude "vigia.env.*"
  --exclude "AGENTS.md"
  --exclude "CLAUDE.md"
  --exclude "GEMINI.md"
  --exclude "mission.md"
  --exclude "team/"
  --exclude "memory.md"
  --exclude "threads.md"
  --exclude "instances/*/memory.md"
  --exclude "instances/*/threads.md"
  --exclude "instances/*/improvement-ledger.md"
  --exclude "*.log"
  --exclude "*.bak"
  --exclude "*.bak*"
  --exclude "*.pre*"
)

if [ "$DRY_RUN" = "1" ]; then
  rsync -avni "${EXCLUDES[@]}" "$ROOT/" "$HOST:$DEST/"
  exit 0
fi

STAGE=$(ssh "$HOST" "mktemp -d /tmp/kepo-deploy.XXXXXX")
cleanup() {
  ssh "$HOST" "if [ -d '$STAGE' ]; then find '$STAGE' -depth -delete; fi" >/dev/null 2>&1 || true
}
trap cleanup EXIT

rsync -av "${EXCLUDES[@]}" "$ROOT/" "$HOST:$STAGE/"

ssh "$HOST" "set -e
cd '$STAGE'
chmod +x *.sh *.py kepo-socket.js
node --check kepo-socket.js
bash -n vigia.sh pm.sh
python3 -m py_compile pumble-app-api.py kepo_actions.py kepo_action_worker.py kepo_reminders.py kepo_policy.py
"

ssh "$HOST" "set -e
backup='$DEST/.state/deploy-'\$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p \"\$backup\"
cd '$DEST'
while IFS= read -r -d '' source_file; do
  relative=\${source_file#'$STAGE'/}
  if [ -f \"\$relative\" ]; then
    mkdir -p \"\$backup/\$(dirname \"\$relative\")\"
    cp \"\$relative\" \"\$backup/\$relative\"
  fi
done < <(find '$STAGE' -type f -print0)
systemctl --user stop vigia.service kepo-socket.service kepo-actions.service 2>/dev/null || true
rsync -a '$STAGE/' '$DEST/'
chmod +x '$DEST'/*.sh '$DEST'/*.py '$DEST'/kepo-socket.js
mkdir -p \"\$HOME/.config/systemd/user\"
for unit in '$DEST'/systemd/*.service; do
  sed 's|%h/kepo|$DEST|g' \"\$unit\" > \"\$HOME/.config/systemd/user/\$(basename \"\$unit\")\"
done
systemctl --user daemon-reload
systemctl --user enable kepo-actions.service >/dev/null
systemctl --user start kepo-actions.service kepo-socket.service vigia.service
systemctl --user is-active kepo-actions.service kepo-socket.service vigia.service
printf 'backup=%s\n' \"\$backup\"
"
