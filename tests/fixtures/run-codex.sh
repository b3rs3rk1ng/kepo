#!/usr/bin/env bash
set -euo pipefail

python3 -c 'import json, os, sys
prompt = sys.stdin.read()
with open(os.path.join(os.environ["MISSION"], "prompt.log"), "a", encoding="utf-8") as log:
    log.write(prompt + "\n")
print(json.dumps({"result": "Respuesta determinista", "session_id": "session-test", "usage": {"input_tokens": 1, "output_tokens": 1}}))'
