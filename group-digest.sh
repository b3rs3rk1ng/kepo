#!/bin/bash
# Kepo — DIGEST de GRUPOS. Actividad reciente de los canales grupales, atribuida a cada persona
# (nombre + id + qué dijo), para que Kepo construya/enriquezca perfiles observando cómo habla
# y qué le importa a cada uno. Read-only.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
KEPO_ID=$(cat "$STATE/kepo_id" 2>/dev/null || echo "")
UF="$STATE/users.json"
N="${1:-10}"

channels=$("$MISSION/pumble-app-api.py" listChannels 2>/dev/null)
[ -z "$channels" ] && { echo "no pude leer canales"; exit 0; }

CHANNELS="$channels" KEPO="$KEPO_ID" UF="$UF" API="$MISSION/pumble-app-api.py" N="$N" python3 <<'PY'
import os,json,sys,subprocess,time
kepo=os.environ["KEPO"]; API=os.environ["API"]; N=int(os.environ["N"])
try: users={u["id"]:(u.get("name") or "?") for u in json.load(open(os.environ["UF"]))}
except Exception: users={}
try: d=json.loads(os.environ["CHANNELS"])
except Exception: sys.exit(0)
def fetch(cid):
    try:
        return json.loads(subprocess.check_output([API, "listMessages", cid], timeout=20)).get("messages") or []
    except Exception: return []
now=time.time()
def ago(ms):
    m=int((now-ms/1000)/60)
    return "%dmin"%m if m<60 else ("%dh"%(m//60) if m<1440 else "%dd"%(m//1440))
any_out=False
for it in d:
    c=it.get("channel",it)
    if not c.get("isMember"): continue
    ct=c.get("channelType")
    if ct in ("DIRECT","SELF"): continue   # grupos solamente
    ms=[m for m in fetch(c.get("id")) if not (m.get("deleted") or m.get("subtype") or (m.get("authorAppId") and m.get("author")!=kepo))]
    ms=[m for m in ms if m.get("author")!=kepo]   # lo que dijeron OTROS, para perfilarlos
    if not ms: continue
    ms.sort(key=lambda m:int(m.get("timestampMilli") or 0))
    any_out=True
    print("### #%s" % (c.get("name") or "?"))
    for m in ms[-N:]:
        a=m.get("author"); name=users.get(a,"?")
        print("  [%s] %s (id %s): %s" % (ago(int(m.get("timestampMilli") or 0)), name, a, (m.get("text") or "").strip().replace("\n"," ")[:200]))
    print()
if not any_out: print("(sin actividad reciente de otros en grupos)")
PY
