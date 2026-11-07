#!/bin/bash
# Kepo — DIGEST de conversaciones. Le da al modelo el ESTADO REAL de cada hilo (DMs):
# los ultimos mensajes con quien dijo que y cuando, y quien hablo ultimo / hace cuanto.
# Read-only. Es la base para que Kepo decida solo a quien retomar (cruzando con threads.md).
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
KEPO_ID=$(cat "$STATE/kepo_id" 2>/dev/null || echo "")
UF="$STATE/users.json"
N="${1:-6}"   # cuantos mensajes por hilo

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
    if m<60: return "%dmin"%m
    if m<1440: return "%dh"%(m//60)
    return "%dd"%(m//1440)
rows=[]
for it in d:
    c=it.get("channel",it)
    if not c.get("isMember") or c.get("channelType")!="DIRECT": continue
    ms=[m for m in fetch(c.get("id")) if not (m.get("deleted") or m.get("subtype") or (m.get("authorAppId") and m.get("author")!=kepo))]
    if not ms: continue
    ms.sort(key=lambda m:int(m.get("timestampMilli") or 0))
    other=[users.get(m.get("author"),"?") for m in ms if m.get("author")!=kepo]
    name=other[-1] if other else "DM"
    last=ms[-1]; who="Kepo" if last.get("author")==kepo else name
    rows.append((int(last.get("timestampMilli") or 0), c.get("id"), name, who, ms[-N:]))
rows.sort(reverse=True)
if not rows:
    print("(sin DMs)"); sys.exit(0)
for lts,cid,name,who,tail in rows:
    print("### %s  (channelId=%s)" % (name, cid))
    print("ultimo: %s hace %s" % (who, ago(lts)))
    for m in tail:
        a="Kepo" if m.get("author")==kepo else users.get(m.get("author"),"?")
        print("  [%s] %s: %s" % (ago(int(m.get("timestampMilli") or 0)), a, (m.get("text") or "").strip().replace("\n"," ")[:200]))
    print()
PY
