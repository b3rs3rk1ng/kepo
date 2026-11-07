#!/bin/bash
# Kepo — REABRIR una conversacion. Mueve el puntero last_ts del canal a la ultima respuesta
# de Kepo (o al inicio si nunca respondio), para que el loop reactivo re-procese y conteste
# TODO lo que quedo sin responder despues. No postea: el reply lo hace el loop (camino seguro).
# Uso: rearm.sh <channelId>
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
CID="${1:?uso: rearm.sh <channelId>}"
KEPO_ID=$(cat "$STATE/kepo_id" 2>/dev/null || echo "")

ms=$("$MISSION/pumble-app-api.py" listMessages "$CID" 2>/dev/null)
[ -z "$ms" ] && { echo "no pude leer el canal $CID"; exit 1; }

NEWTS=$(printf '%s' "$ms" | KEPO="$KEPO_ID" python3 -c "import sys,json,os
kepo=os.environ['KEPO']
d=json.load(sys.stdin)
ml=[m for m in (d.get('messages') or []) if not (m.get('deleted') or m.get('subtype'))]
ml.sort(key=lambda m:int(m.get('timestampMilli') or 0))
last_kepo=0
for m in ml:
    if m.get('author')==kepo: last_kepo=int(m.get('timestampMilli') or 0)
print(last_kepo)")

[ -z "$NEWTS" ] && NEWTS=0
echo "$NEWTS" > "$STATE/$CID.last_ts"
rm -f "$STATE/$CID.fails"
echo "reabierto $CID -> last_ts=$NEWTS (el loop reactivo va a contestar lo pendiente en su proximo tick)"
