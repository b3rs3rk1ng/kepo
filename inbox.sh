#!/bin/bash
# Kepo — BANDEJA. Lista los DMs donde el ÚLTIMO mensaje NO es de Kepo: alguien le
# escribió y él todavía no respondió (lo dejó "en visto"). Read-only, no postea nada.
# Kepo usa esto en su heartbeat para no dejar a nadie colgado. Él decide a quién contestar.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
KEPO_ID=$(cat "$STATE/kepo_id" 2>/dev/null || echo "")
UF="$STATE/users.json"

channels=$("$MISSION/pumble-app-api.py" listChannels 2>/dev/null)
[ -z "$channels" ] && { echo "no pude leer canales (Pumble?)"; exit 0; }

CHANNELS="$channels" KEPO="$KEPO_ID" UF="$UF" API="$MISSION/pumble-app-api.py" python3 <<'PY'
import os,json,sys,subprocess,time
kepo=os.environ["KEPO"]; API=os.environ["API"]
try: users={u["id"]:(u.get("name") or "?") for u in json.load(open(os.environ["UF"]))}
except Exception: users={}
try: d=json.loads(os.environ["CHANNELS"])
except Exception: sys.exit(0)
def msgs(cid):
    try:
        return json.loads(subprocess.check_output([API, "listMessages", cid], timeout=20)).get("messages") or []
    except Exception: return []
now=time.time(); pend=[]
for it in d:
    c=it.get("channel",it)
    if not c.get("isMember"): continue
    if c.get("channelType")!="DIRECT": continue   # solo DMs: en grupos no responder es normal
    # Conservar los mensajes de Kepo (llevan authorAppId pero author==kepo) y descartar los de OTRAS
    # apps/bots (Clockify, Plaky, etc.: authorAppId con autor != kepo) y los de sistema/borrados.
    ms=[m for m in msgs(c.get("id")) if not (m.get("deleted") or m.get("subtype") or (m.get("authorAppId") and m.get("author")!=kepo))]
    if not ms: continue
    ms.sort(key=lambda m:int(m.get("timestampMilli") or 0))
    last=ms[-1]
    if last.get("author")==kepo: continue   # Kepo habló al final -> nada pendiente
    who=users.get(last.get("author"),"alguien")
    age=int((now-int(last.get("timestampMilli") or 0)/1000)/60)
    pend.append((age, c.get("id"), who, (last.get("text") or "").strip()[:200]))
pend.sort()
if not pend:
    print("BANDEJA VACIA — no le debes respuesta a nadie en DM.")
else:
    print("PENDIENTES (te escribieron y NO respondiste; usa criterio, reabre con rearm.sh el que amerite):")
    for age,cid,who,txt in pend:
        print("- channelId=%s | hace %dmin | %s escribio: %r" % (cid, age, who, txt))
PY
