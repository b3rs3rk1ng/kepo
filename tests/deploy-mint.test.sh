#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY="$ROOT/scripts/deploy-mint.sh"

if grep -Eq 'rsync[^\n]*--delete|^[[:space:]]*--delete' "$DEPLOY"; then
  echo "deploy must never delete runtime files" >&2
  exit 1
fi

for required in \
  '--exclude ".git"' \
  '--exclude "memory.md"' \
  '--exclude "threads.md"' \
  'KEPO_DEPLOY_DRY_RUN' \
  'kepo-actions.service'; do
  grep -F -- "$required" "$DEPLOY" >/dev/null
done

echo "deploy safety checks: OK"
