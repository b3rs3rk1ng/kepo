#!/bin/bash
# Kepo — CONSCIENCIA DE MEMBRESIA. Como un colega que se entera cuando lo suman o lo sacan
# de un canal. Detecta deltas de isMember vs la ultima vez:
#   - canal NUEVO  -> Kepo decide si presentarse (con criterio; si no corresponde, NADA).
#   - canal QUE YA NO -> lo registra en el log.
# Primera vez (sin estado previo): SIEMBRA la lista sin saludar (evita saludar en todos de golpe).
# Corre seguido (lo llama vigia.sh en background); lock propio para no pisarse.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
LOG="$STATE/loop.log"
LIGHT_MODEL="${LIGHT_MODEL:-light}"
AGENT_NAME="${AGENT_NAME:-Kepo}"

exec 7>"$STATE/chanwatch.lock"
flock -n 7 || exit 0

KNOWN="$STATE/known_channels"
resp=$("$MISSION/pumble-app-api.py" listChannels 2>/dev/null)
[ -z "$resp" ] && exit 0

CUR=$(printf '%s' "$resp" | python3 -c "import sys,json
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
for it in d:
    c=it.get('channel',it)
    if c.get('isMember') and c.get('channelType')!='SELF': print(c.get('id'))" | sort -u)
[ -z "$CUR" ] && exit 0

# Primera vez: sembrar sin saludar.
if [ ! -f "$KNOWN" ]; then printf '%s\n' "$CUR" > "$KNOWN"; exit 0; fi

NEW=$(comm -13 "$KNOWN" <(printf '%s\n' "$CUR"))
GONE=$(comm -23 "$KNOWN" <(printf '%s\n' "$CUR"))
printf '%s\n' "$CUR" > "$KNOWN"

for cid in $GONE; do
  [ -n "$cid" ] && echo "[$(date -Is) CHAN-REMOVED $cid] me sacaron de un canal" >> "$LOG"
done

for cid in $NEW; do
  [ -z "$cid" ] && continue
  info=$(printf '%s' "$resp" | NCID="$cid" python3 -c "import sys,json,os
ncid=os.environ['NCID']; d=json.load(sys.stdin)
for it in d:
    c=it.get('channel',it)
    if c.get('id')==ncid:
        print((c.get('name') or 'DM')+'\t'+(c.get('channelType') or '')); break")
  cname=$(printf '%s' "$info" | cut -f1); ctype=$(printf '%s' "$info" | cut -f2)
  echo "[$(date -Is) CHAN-ADDED $cid #$cname] me agregaron" >> "$LOG"
  prompt="[Te acaban de agregar al canal #${cname} (tipo ${ctype}). Eres ${AGENT_NAME}. Si tiene sentido, presentate en UNA linea corta y clara: quien sos y que haces. Si es un canal donde conviene observar primero o no corresponde saludar, responde EXACTAMENTE: NADA. Si saludas, pasa el texto por la skill humanizer-es.]"
  out=$(cd "$MISSION" && printf '%s' "$prompt" | timeout 120 "$MISSION/run-codex.sh" --model "$LIGHT_MODEL" 2>>"$LOG")
  reply=$(printf '%s' "$out" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('result','') or '')
except Exception: pass")
  case "${reply^^}" in ""|NADA*|SILENCIO*) echo "[$(date -Is) CHAN-ADDED $cid] decidio observar (NADA)" >> "$LOG"; continue ;; esac
  printf '%s' "$reply" | CID="$cid" python3 -c "import sys,json,os;print(json.dumps({'channelId':os.environ['CID'],'text':sys.stdin.read()}))" \
    | python3 -c "import sys,json; print(json.load(sys.stdin)['text'], end='')" \
    | "$MISSION/pumble-app-api.py" sendMessage "$cid" >>"$LOG" 2>&1
  echo "[$(date -Is) CHAN-ADDED $cid] saludo al entrar" >> "$LOG"
done
