#!/usr/bin/env bash
# Initialize local private context without overwriting existing files.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MISSION="${MISSION:-$ROOT}"
umask 077
mkdir -p "$MISSION/.state" "$MISSION/people" "$MISSION/team"
for name in AGENTS.md mission.md memory.md threads.md; do
  if [ ! -e "$MISSION/$name" ]; then
    cp "$ROOT/templates/$name.example" "$MISSION/$name"
  fi
done
if [ ! -e "$MISSION/CLAUDE.md" ]; then
  cp "$MISSION/AGENTS.md" "$MISSION/CLAUDE.md"
fi
if [ ! -e "$MISSION/vigia.env" ]; then
  cp "$ROOT/env.example" "$MISSION/vigia.env"
fi
printf 'Initialized private context in %s; configure vigia.env before starting services.\n' "$MISSION"
