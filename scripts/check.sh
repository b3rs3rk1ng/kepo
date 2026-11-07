#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
while IFS= read -r -d '' path; do bash -n "$path"; done < <(find . -path ./.git -prune -o -name '*.sh' -print0)
python3 -m compileall -q .
python3 -m unittest discover -s tests -p 'test_*.py'
node --test tests/*.test.js
for test_file in tests/*.test.sh; do bash "$test_file"; done
python3 scripts/check-public.py
