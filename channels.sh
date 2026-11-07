#!/bin/bash
# Lista, en vivo, los canales de Pumble donde el agente es miembro.
# Nada hardcodeado: lo lee de Pumble cada vez. Úsalo cuando quieras saber dónde estás.
set -u
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
"$MISSION/pumble-app-api.py" listChannels | python3 -c '
import sys,json
d=json.load(sys.stdin)
rows=[]
for it in d:
    c=it.get("channel",it)
    if not c.get("isMember"): continue
    rows.append((c.get("channelType") or "", c.get("name") or "(dm)", c.get("id") or ""))
rows.sort()
print("tipo      | nombre              | id")
print("-"*60)
for t,n,i in rows:
    print("%-9s | %-18s | %s" % (t,n,i))
print("\nTotal:", len(rows), "canales. (PUBLIC/PRIVATE = grupo; DIRECT = DM; SELF = tus notas)")
'
