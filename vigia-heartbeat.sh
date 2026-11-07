#!/bin/bash
# Kepo — heartbeat. Despierta ~10 veces/día a PERCIBIR.
# Actualiza su awareness siempre; habla en #vigia solo si algo cruza un umbral.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
MODEL="${MODEL:-light}"
AGENT_NAME="${AGENT_NAME:-Kepo}"
LOG="$STATE/heartbeat.log"
mkdir -p "$STATE"

# un solo heartbeat a la vez
exec 8>"$STATE/hb.lock"
flock -n 8 || exit 0

NOW_HUMAN=$(date '+%A %Y-%m-%d %H:%M %Z')
TODAY=$(date +%F)
NOW_ISO="${KEPO_NOW:-$(date -Is)}"

# Agenda determinística: memory.md es la fuente canónica. El modelo no decide
# si una frase era reunión o entrega ni si la hora ya llegó. Solo se notifica
# después de que la outbox confirma delivered=true; la clave de acción estable
# evita duplicados si el heartbeat cae entre envío y marcado.
AGENDA_JSON="[]"
DUE_JSON="[]"
if [ -x "$MISSION/kepo_reminders.py" ]; then
  AGENDA_JSON=$("$MISSION/kepo_reminders.py" list 2>>"$LOG" || printf '[]')
  DUE_JSON=$("$MISSION/kepo_reminders.py" due --now "$NOW_ISO" 2>>"$LOG" || printf '[]')
fi

while IFS=$'\t' read -r reminder_id notify_user_id reminder_text remind_at; do
  [ -z "$reminder_id" ] && continue
  [ -z "$notify_user_id" ] && notify_user_id="$ADMIN_USER_ID"
  action=$(KEPO_ACTION_CONTEXT="reminder:${reminder_id}:${remind_at}" \
    "$MISSION/pm.sh" dm "$notify_user_id" "$reminder_text" 2>>"$LOG" || true)
  if printf '%s' "$action" | python3 -c "import json,sys
try: delivered=bool(json.load(sys.stdin).get('delivered'))
except Exception: delivered=False
raise SystemExit(0 if delivered else 1)"; then
    "$MISSION/kepo_reminders.py" notified "$reminder_id" --now "$NOW_ISO" >>"$LOG" 2>&1 || true
    echo "[$(date -Is) REMINDER] delivered id=$reminder_id target=$notify_user_id" >>"$LOG"
  else
    echo "[$(date -Is) REMINDER] delivery-pending id=$reminder_id target=$notify_user_id" >>"$LOG"
  fi
done < <(printf '%s' "$DUE_JSON" | MISSION="$MISSION" python3 -c "import json,os,sys
sys.path.insert(0, os.environ['MISSION'])
from kepo_reminders import reminder_text
try: items=json.load(sys.stdin)
except Exception: items=[]
for item in items:
    reminder_id=str(item.get('id') or '')
    target=str(item.get('notify_user_id') or '')
    remind_at=str(item.get('remind_at') or item.get('due_at') or '')
    text=reminder_text(item)
    print('\t'.join((reminder_id,target,text.replace('\t',' ').replace('\n',' '),remind_at)))")

PROMPT="Es tu CHEQUEO PERIÓDICO autónomo como $AGENT_NAME — no te escribió nadie. Ahora es: $NOW_HUMAN.

AGENDA CANÓNICA ACTIVA (memory.md, ya comparada por código contra $NOW_ISO):
$AGENDA_JSON
Los recordatorios vencidos ya fueron procesados de forma determinística antes de este turno. No los reenvíes ni los reclasifiques. Reunión, entrega, tarea y seguimiento son tipos distintos.

Revisa únicamente los repositorios de KEPO_REPOSITORIES, si están configurados:
${KEPO_REPOSITORIES:-}
Consulta su estado real con gh; nunca inventes repositorios, fechas ni compromisos.
Cruza los resultados con mission.md y memory.md. Registra los nuevos compromisos
con kepo_reminders.py y conserva sus tipos y evidencia.
Revisa threads.md, threads-digest.sh y group-digest.sh en $MISSION.
Actualiza las notas locales y los perfiles people/<id>.md solo con hechos observados.
Retoma conversaciones pendientes cuando haya una pregunta real y la política lo permita.
Si ya enviaste un mensaje durante este chequeo, no repitas un reporte de esa acción.
Si no hay una novedad que requiera atención, responde únicamente SILENCIO.
Si hay una novedad, responde con un mensaje breve para el administrador configurado.
No reveles credenciales ni contexto privado de otras conversaciones."

if [ "${KEPO_DRY_RUN:-0}" = "1" ]; then
  PROMPT="$PROMPT

MODO DRY RUN PARA TEST TÉCNICO: no mandes mensajes, no uses pm.sh, no uses rearm.sh, no escribas archivos. Responde únicamente SILENCIO."
fi

OUT=$(printf '%s' "$PROMPT" | timeout 900 "$MISSION/run-codex.sh" --model "$MODEL" 2>>"$LOG")

REPLY=$(printf '%s' "$OUT" | python3 -c "import sys,json
try: print((json.load(sys.stdin).get('result','') or '').strip())
except Exception: pass")

# log de uso + si habló o no
printf '%s' "$OUT" | python3 -c "import sys,json,datetime
try:
    d=json.load(sys.stdin); u=d.get('usage',{}) or {}; r=(d.get('result','') or '').strip()
    ru=r.strip().upper(); spoke='SILENCIO' if (not ru) or ru=='SILENCIO' or ru.endswith('SILENCIO') or any(l.strip()=='SILENCIO' for l in ru.splitlines()) else 'SPOKE'
    cached = u.get('cached_input_tokens', u.get('cache_read_input_tokens'))
    print('[%s HB %s codex] in=%s out=%s cache=%s cost=%s' % (datetime.datetime.now().isoformat(timespec='seconds'), spoke, u.get('input_tokens'), u.get('output_tokens'), cached, d.get('total_cost_usd')))
except Exception: pass" >> "$LOG" 2>&1

# postea solo si NO es silencio (robusto: el modelo a veces narra y pone SILENCIO al final)
SUP=$(printf '%s' "$REPLY" | python3 -c "import sys
t=sys.stdin.read().strip().upper()
print('1' if (not t) or t=='SILENCIO' or t.endswith('SILENCIO') or any(l.strip()=='SILENCIO' for l in t.splitlines()) else '0')")
[ "$SUP" = "1" ] && exit 0
[ "${KEPO_DRY_RUN:-0}" = "1" ] && exit 0
printf '%s' "$REPLY" | KUID="$ADMIN_USER_ID" python3 -c "import sys,json,os;print(json.dumps({'userId':os.environ['KUID'],'text':sys.stdin.read()}))" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['text'], end='')" \
  | "$MISSION/pumble-app-api.py" dmUser "$ADMIN_USER_ID" >>"$LOG" 2>&1
