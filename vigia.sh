#!/bin/bash
# Kepo — poller multi-canal con AUTO-DESCUBRIMIENTO. Corre cada ~3s vía vigia-loop.sh (systemd).
#
# Siempre encendido y escuchando. Permisos por AUTOR: Owner -> acceso total; tercero -> SAFE_TOOLS.
# Canales auto-descubiertos (listChannels, isMember). Lee/escribe por channelId. id propio via myInfo.
# DECODIFICA menciones de Pumble: <<@userid>> -> @Nombre, <<#channelid>> -> #nombre (channelId id),
#   porque Pumble manda ids crudos, no el texto legible.
# Modelo: router decide LIGHT (charla) vs HEAVY (implementar software).
# Se le pasa SIEMPRE quién le escribe + en qué canal está (nombre + id).
# HABLAR vs CALLAR en grupos: si no lo nombran ni viene en conversación, un TRIAGE haiku barato
# decide si amerita intervenir. Si no -> calla, ni corre el modelo grande.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
STATE="$MISSION/.state"
AGENT_NAME="${AGENT_NAME:-Kepo}"
IDLE_LIMIT="${IDLE_LIMIT:-2700}"
CONV_WINDOW="${CONV_WINDOW:-1800}"
ATTACHMENT_WINDOW_MS="${ATTACHMENT_WINDOW_MS:-300000}"
RECENT_CONTEXT_WINDOW_MS="${RECENT_CONTEXT_WINDOW_MS:-$((CONV_WINDOW * 1000))}"
RECENT_CONTEXT_LIMIT="${RECENT_CONTEXT_LIMIT:-12}"
ROUTER_MODEL="${ROUTER_MODEL:-router}"
LIGHT_MODEL="${LIGHT_MODEL:-light}"
HEAVY_MODEL="${HEAVY_MODEL:-heavy}"
LOG="$STATE/loop.log"
mkdir -p "$STATE"
find "$STATE/attachments" -type f -mmin +1440 -delete 2>/dev/null || true
find "$STATE/attachments" -type d -empty -delete 2>/dev/null || true

exec 9>"$STATE/lock"
if [ "${KEPO_WAIT_LOCK:-0}" = "1" ]; then flock -w 20 9 || exit 75; else flock -n 9 || exit 0; fi

KEPO_ID=$(cat "$STATE/kepo_id" 2>/dev/null || echo "")
if [ -z "$KEPO_ID" ]; then
  KEPO_ID=$("$MISSION/pumble-app-api.py" myInfo \
    | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('id','') or '')
except Exception: pass")
  [ -n "$KEPO_ID" ] && echo "$KEPO_ID" > "$STATE/kepo_id"
fi

# Cache de usuarios (id -> nombre); refresca cada hora. Para decodificar menciones y saber quién escribe.
UF="$STATE/users.json"
if [ ! -f "$UF" ] || [ $(( $(date +%s) - $(stat -c %Y "$UF" 2>/dev/null || echo 0) )) -gt 3600 ]; then
  "$MISSION/pumble-app-api.py" listUsers > "$UF.tmp" 2>/dev/null && mv "$UF.tmp" "$UF"
fi

# Canales: se piden cada corrida (para descubrimiento) y se cachean para decodificar <<#id>>.
CF="$STATE/channels.json"
channels_resp=$("$MISSION/pumble-app-api.py" listChannels 2>/dev/null)
[ -n "$channels_resp" ] && printf '%s' "$channels_resp" > "$CF"

run_codex() {
  local model="$1"
  local resume="${2:-}"
  if [ -n "$resume" ]; then
    "$MISSION/run-codex.sh" --model "$model" --resume "$resume"
  else
    "$MISSION/run-codex.sh" --model "$model"
  fi
}

pick_model() {
  local m="$1" route chars
  chars=$(printf '%s' "$m" | wc -c)
  # Latencia: para charla corta sin señales de trabajo real, saltamos el router y vamos directo al modelo rápido.
  if [ "$chars" -lt "700" ] && ! printf '%s' "$m" | grep -Eiq 'implementa|migra|cablea|arregla|fix|crea|haz|hacer|edita|modifica|deploy|despliega|prueba|test|build|repo|branch|pr |pull request|issue|archivo|pdf|imagen|screenshot|diseñ|error|stack|trace|script|servicio|systemd|socket|webhook|api|endpoint|latencia|modelo|config'; then
    echo "$LIGHT_MODEL"
    return
  fi
  route=$(printf 'Eres un router de modelo. ¿El siguiente mensaje requiere HACER TRABAJO REAL con herramientas o varios pasos (generar o editar archivos/PDFs/imágenes, armar un documento, escribir o editar código, abrir o revisar un PR, build o tests, revisar un repo)? Responde SOLO una palabra: HEAVY si sí. LIGHT si es solo conversar, responder una pregunta, explicar o saludar sin producir un artefacto.

---
%s' "$m"     | run_codex "$ROUTER_MODEL" "" 2>>"$LOG"     | python3 -c "import sys,json
try: print((json.load(sys.stdin).get('result','') or '').strip().upper())
except Exception: print('')")
  case "$route" in *HEAVY*) echo "$HEAVY_MODEL" ;; *) echo "$LIGHT_MODEL" ;; esac
}

triage() {
  local m="$1" d
  d=$(printf 'Eres el filtro de %s, un agente especializado presente en un chat grupal del equipo. NADIE lo nombró en estos mensajes. ¿Debería intervenir IGUAL? Solo si hay algo REAL de su área que un buen miembro del equipo no dejaría pasar. Charla normal del equipo, coordinación entre ellos, bromas, o temas que no lo necesitan: NO. Ante la duda: NO. Responde SOLO una palabra: ENGAGE o SKIP.\n\nMensajes:\n%s' "$AGENT_NAME" "$m" \
    | run_codex "$ROUTER_MODEL" "" 2>>"$LOG" \
    | python3 -c "import sys,json
try: print((json.load(sys.stdin).get('result','') or '').strip().upper())
except Exception: print('SKIP')")
  case "$d" in *ENGAGE*) echo ENGAGE ;; *) echo SKIP ;; esac
}

sender_info() {
  AUTHORS="$1" ADMIN="$ADMIN_USER_ID" UF="$UF" python3 <<'PY'
import os,json
ids=[x for x in os.environ["AUTHORS"].split(",") if x]
admin=os.environ["ADMIN"]
try: users={u["id"]:(u.get("name") or "?") for u in json.load(open(os.environ["UF"]))}
except Exception: users={}
parts=[]
for i in ids:
    nm=users.get(i,"alguien")
    tag=" (el dueño)" if i==admin else ""
    parts.append("%s (id %s)%s" % (nm,i,tag))
print("; ".join(parts) or "alguien")
PY
}

process_channel() (
  local CID="$1" CNAME="$2" CTYPE="$3"
  local THREAD_ROOT="${KEPO_THREAD_ROOT:-}"
  local EVENT_MESSAGE_ID="${KEPO_EVENT_MESSAGE_ID:-}"
  local KEY; KEY=$(printf '%s' "$CID" | tr -c 'A-Za-z0-9' '_')
  if [ -n "$THREAD_ROOT" ]; then
    KEY="${KEY}_thread_$(printf '%s' "$THREAD_ROOT" | tr -c 'A-Za-z0-9' '_')"
  fi
  local TSF="$STATE/${KEY}.last_ts" SIDF="$STATE/${KEY}.session" ACTF="$STATE/${KEY}.lastact"

  if [ ! -f "$TSF" ]; then
    if [ "${KEPO_FORCE_PROCESS:-0}" = "1" ]; then echo 0 > "$TSF"; else echo "$(( $(date +%s) * 1000 ))" > "$TSF"; return; fi
  fi

  local response_dir response_file
  response_dir=$(mktemp -d "$STATE/vigia-response.XXXXXX") || return 1
  response_file="$response_dir/messages.json"
  trap 'find "$response_dir" -maxdepth 1 -type f -delete 2>/dev/null || true; rmdir "$response_dir" 2>/dev/null || true' EXIT

  local last_ts; last_ts=$(cat "$TSF" 2>/dev/null || echo 0)
  if [ -n "${KEPO_THREAD_RESP_FILE:-}" ]; then
    cp -- "$KEPO_THREAD_RESP_FILE" "$response_file" || return 1
  elif [ -n "${KEPO_EVENT_FILE:-}" ]; then
    EVENT_FILE="$KEPO_EVENT_FILE" EVENT_MESSAGE_ID="$EVENT_MESSAGE_ID" python3 > "$response_file" <<'PY'
import json, os, sys, time

def walk(value):
    if isinstance(value, dict):
        yield value
        for v in value.values():
            yield from walk(v)
    elif isinstance(value, list):
        for item in value:
            yield from walk(item)

def first(value, names):
    wanted={n.lower() for n in names}
    for obj in walk(value):
        for k,v in obj.items():
            if k.lower() in wanted and v not in (None, ""):
                if isinstance(v, (str, int, float)):
                    return str(v)
                if isinstance(v, dict):
                    for kk in ("id", "messageId", "workspaceUserId"):
                        if v.get(kk):
                            return str(v[kk])
    return ""

def first_obj(value, names):
    wanted={n.lower() for n in names}
    for obj in walk(value):
        for k,v in obj.items():
            if k.lower() in wanted and isinstance(v, list):
                return v
    return []

try:
    payload=json.load(open(os.environ["EVENT_FILE"], encoding="utf-8"))
except Exception:
    sys.exit(0)

body=payload.get("body", payload) if isinstance(payload, dict) else payload
if isinstance(body, str):
    try:
        body=json.loads(body)
    except Exception:
        body={"text": body}

mid=os.environ.get("EVENT_MESSAGE_ID") or first(body, ["mId","messageId","id"])
text=first(body, ["tx","text","messageText","content"])
author=first(body, ["author","authorId","aId","senderId","sender","userId","uId","workspaceUserId","createdBy"])
author_app_id=first(body, ["authorAppId","aaId"])
ts=first(body, ["tsm","timestampMilli","timestamp","createdAt","created"])
files=first_obj(body, ["files","attachments"])

if not mid:
    sys.exit(0)
try:
    ts_int=int(float(ts))
except Exception:
    ts_int=int(time.time()*1000)
if ts_int and ts_int < 10_000_000_000:
    ts_int *= 1000

print(json.dumps({"messages":[{
    "id": mid,
    "text": text,
    "author": author,
    "authorAppId": author_app_id,
    "timestampMilli": ts_int,
    "files": files,
    "subtype": "",
    "deleted": False,
}]}, ensure_ascii=False))
PY
  else
    "$MISSION/pumble-app-api.py" listMessages "$CID" > "$response_file" 2>/dev/null || return 1
  fi
  [ ! -s "$response_file" ] && return

  if [ -z "${KEPO_EVENT_FILE:-}" ] && [ -z "${KEPO_THREAD_RESP_FILE:-}" ]; then
    local thread_roots root replies_file
    thread_roots=$(RESP_FILE="$response_file" python3 <<'PY'
import json, os
try:
    with open(os.environ["RESP_FILE"], encoding="utf-8") as f:
        data=json.load(f)
except Exception:
    raise SystemExit
for m in data.get("messages") or []:
    info=m.get("threadRootInfo") or {}
    root=m.get("id") or ""
    if root and info and int(info.get("lastReplyTimestampMilli") or 0) > 0:
        print(root)
PY
)
    while IFS= read -r root; do
      [ -z "$root" ] && continue
      replies_file="$response_dir/thread-replies.json"
      "$MISSION/pumble-app-api.py" threadReplies "$CID" "$root" 100 > "$replies_file" 2>/dev/null || true
      [ ! -s "$replies_file" ] && continue
      KEPO_THREAD_ROOT="$root" KEPO_THREAD_RESP_FILE="$replies_file" KEPO_FORCE_PROCESS=1 process_channel "$CID" "$CNAME" "$CTYPE"
    done <<< "$thread_roots"
  fi

  # Parser: filtra nuevos, detecta addressed sobre el texto CRUDO (con id), y DECODIFICA menciones
  # (<<@id>>-> @Nombre, <<#id>>-> #nombre (channelId id)) para el texto que lee Kepo.
  local parsed; parsed=$(RESP_FILE="$response_file" LAST_TS="$last_ts" ADMIN="$ADMIN_USER_ID" KEPO="$KEPO_ID" AGENT_NAME="$AGENT_NAME" UF="$UF" CF="$CF" STATE="$STATE" MISSION="$MISSION" THREAD_ROOT="$THREAD_ROOT" PUMBLE_APP_ID="${PUMBLE_APP_ID:-}" PUMBLE_APP_KEY="${PUMBLE_APP_KEY:-}" PUMBLE_BOT_TOKEN="${PUMBLE_BOT_TOKEN:-}" PUMBLE_USER_TOKEN="${PUMBLE_USER_TOKEN:-}" CONV_WINDOW_MS="$((CONV_WINDOW * 1000))" ATTACHMENT_WINDOW_MS="$ATTACHMENT_WINDOW_MS" python3 <<'PY'
import os, json, sys, re, urllib.request, pathlib, subprocess
sys.path.insert(0, os.environ["MISSION"])
from kepo_routing import analyze_messages

last=int(os.environ["LAST_TS"]); admin=os.environ["ADMIN"]; kepo=os.environ["KEPO"]
state=pathlib.Path(os.environ["STATE"])
thread_root=os.environ.get("THREAD_ROOT","")
pumble_app_key=os.environ.get("PUMBLE_APP_KEY","")
pumble_file_token=os.environ.get("PUMBLE_BOT_TOKEN") or os.environ.get("PUMBLE_USER_TOKEN") or ""
try: users={u["id"]:(u.get("name") or "?") for u in json.load(open(os.environ["UF"]))}
except Exception: users={}
try:
    chans={}
    for it in json.load(open(os.environ["CF"])):
        c=it.get("channel",it); chans[c.get("id")]=(c.get("name") or "")
except Exception: chans={}
try:
    with open(os.environ["RESP_FILE"], encoding="utf-8") as f:
        d=json.load(f)
except Exception: sys.exit(0)
messages = d if isinstance(d, list) else (d.get("messages") or [])
agent_name=os.environ.get("AGENT_NAME","Kepo").lower()
aliases=[x.strip().lower() for x in os.environ.get("AGENT_ALIASES", agent_name).split(",") if x.strip()]
analysis=analyze_messages(
    messages,
    last_ts=last,
    kepo_id=kepo,
    kepo_app_id=os.environ.get("PUMBLE_APP_ID", ""),
    aliases=aliases,
    users=users,
    conversation_window_ms=int(os.environ.get("CONV_WINDOW_MS", "1800000")),
    attachment_window_ms=int(os.environ.get("ATTACHMENT_WINDOW_MS", "300000")),
)
new=[]
for m in analysis["messages"]:
    ts=int(m.get("timestampMilli") or 0)
    a=m.get("author")
    t=(m.get("text") or "").strip()
    files=m.get("files") or []
    new.append((ts,a,t,files,m.get("id") or str(ts)))
if not new: sys.exit(0)
new.sort()
raw="\n".join(t for _,_,t,_,_ in new)
authors=[]
for _,a,_,_,_ in new:
    if a and a not in authors: authors.append(a)
admin_only = bool(admin) and set(authors)=={admin}
agent_name=os.environ.get("AGENT_NAME","Kepo").lower()
aliases=[x.strip().lower() for x in os.environ.get("AGENT_ALIASES", agent_name).split(",") if x.strip()]
addressed = bool(analysis["addressed"])
directed_elsewhere = bool(analysis["directed_elsewhere"])
continuing = bool(analysis["continuing"])
def deco(s):
    def u(m):
        i=m.group(1); return "@"+(("ti(%s)" % os.environ.get("AGENT_NAME","Kepo")) if i==kepo else users.get(i,i))
    def c(m):
        i=m.group(1); nm=chans.get(i,""); return "#"+(nm or i)+" (channelId "+i+")"
    s=re.sub(r"<<@([0-9a-fA-F]+)>>", u, s)
    s=re.sub(r"<<#([0-9a-fA-F]+)>>", c, s)
    return s
def speaker(a):
    nm=users.get(a,a); return nm+(" (dueño)" if a==admin else "")
def safe(s):
    s=re.sub(r"[^A-Za-z0-9._-]+","-",s or "file").strip(".-")
    return s[:90] or "file"
def download_file(f,msgid):
    size=int(f.get("size") or 0)
    if size and size > 25_000_000:
        return None, "archivo demasiado grande para descargar (>25MB)"
    url=f.get("publicPath") or f.get("path") or ""
    if not isinstance(url,str) or not url.startswith("http"):
        return None, "sin URL descargable"
    name=safe(f.get("name") or f.get("id") or "file")
    fid=safe(f.get("id") or name)
    ddir=state/"attachments"/safe(msgid)
    ddir.mkdir(parents=True, exist_ok=True)
    dest=ddir/(fid+"-"+name)
    if not dest.exists():
        headers={"User-Agent":"kepo-codex/1.0","Accept":"*/*"}
        if pumble_file_token and pumble_app_key and "files.pumble.com" in url:
            headers.update({"token": pumble_file_token, "x-app-token": pumble_app_key})
        req=urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=45) as r, open(dest,"wb") as out:
            out.write(r.read(25_000_001))
        if dest.stat().st_size > 25_000_000:
            dest.unlink(missing_ok=True)
            return None, "descarga excedió 25MB"
    return dest, ""
image_paths=[]
text_parts=[]
for _,a,t,files,msgid in new:
    prefix=f"[messageId {msgid}]"
    if thread_root:
        prefix += f" [threadRoot {thread_root}]"
    line=prefix+" "+speaker(a)+(": "+deco(t) if t else ": [mensaje con adjunto sin texto]")
    file_notes=[]
    for f in files:
        name=f.get("name") or "archivo"
        mime=(f.get("mimeType") or "").lower()
        size=f.get("size") or 0
        try:
            dest,err=download_file(f,msgid)
        except Exception as e:
            dest,err=None,str(e)
        if err:
            file_notes.append(f"- {name} ({mime or 'sin mime'}, {size} bytes): no pude descargarlo: {err}")
            continue
        file_notes.append(f"- {name} ({mime or 'sin mime'}, {size} bytes): descargado en {dest}")
        if mime.startswith("image/") and not mime.endswith("svg+xml"):
            image_paths.append(str(dest))
        elif mime == "application/pdf" or name.lower().endswith(".pdf"):
            try:
                txt=subprocess.run(["pdftotext","-layout","-enc","UTF-8",str(dest),"-"], check=False, capture_output=True, text=True, timeout=45).stdout.strip()
                if txt:
                    file_notes.append("  Texto extraído del PDF (primeros 12000 chars):\n"+txt[:12000])
            except Exception as e:
                file_notes.append(f"  No pude extraer texto PDF: {e}")
            try:
                prefix=str(dest.with_suffix(""))+"-page"
                subprocess.run(["pdftoppm","-png","-f","1","-l","3","-r","144",str(dest),prefix], check=False, timeout=60, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                for p in sorted(dest.parent.glob(dest.with_suffix("").name+"-page-*.png"))[:3]:
                    image_paths.append(str(p))
                    file_notes.append(f"  Página renderizada para visión: {p}")
            except Exception as e:
                file_notes.append(f"  No pude renderizar PDF: {e}")
        else:
            file_notes.append("  Tipo no visual/PDF; solo se entrega metadata.")
    if file_notes:
        line += "\nAdjuntos:\n" + "\n".join(file_notes)
    text_parts.append(line)
text="\n".join(text_parts)
print(max(ts for ts,_,_,_,_ in new))
print("1" if admin_only else "0")
print("1" if addressed else "0")
print("1" if directed_elsewhere else "0")
print("1" if continuing else "0")
print(",".join(authors))
print(json.dumps(image_paths))
print(text)
PY
)
  [ -z "$parsed" ] && return
  local maxts adminonly addressed directed_elsewhere continuing authors image_paths_json msg
  maxts=$(printf '%s' "$parsed" | sed -n 1p)
  adminonly=$(printf '%s' "$parsed" | sed -n 2p)
  addressed=$(printf '%s' "$parsed" | sed -n 3p)
  directed_elsewhere=$(printf '%s' "$parsed" | sed -n 4p)
  continuing=$(printf '%s' "$parsed" | sed -n 5p)
  authors=$(printf '%s' "$parsed" | sed -n 6p)
  image_paths_json=$(printf '%s' "$parsed" | sed -n 7p)
  msg=$(printf '%s' "$parsed" | tail -n +8)
  [ -z "$msg" ] && return
  local image_args=()
  while IFS= read -r img; do
    [ -n "$img" ] && image_args+=(--image "$img")
  done < <(printf '%s' "$image_paths_json" | python3 -c "import sys,json
try:
    data=json.load(sys.stdin)
    [print(x) for x in data if isinstance(x,str) and x]
except Exception:
    pass")

  local is_dm=0; [ "$CTYPE" = "DIRECT" ] && is_dm=1
  # Shared configurable DM policy; no deployment identities live in code.
  if [ "$is_dm" = "1" ]; then
    local _sid="${authors##*,}"
    # Un evento sin autor verificable nunca debe provocar una respuesta. Esta
    # barrera evita que un cambio de schema de Pumble se convierta en feedback.
    if [ -z "$_sid" ]; then
      echo "$maxts" > "$TSF"
      echo "$(date -Is) $KEY dm-skipped-empty-author" >> "$LOG"
      return
    fi
    if ! MISSION="$MISSION" ADMIN_USER_ID="${ADMIN_USER_ID:-}" KEPO_ALLOWED_DM_IDS="${KEPO_ALLOWED_DM_IDS:-}" python3 "$MISSION/kepo_policy.py" "$_sid"; then
      printf %s "Para hablar con Kepo usa un canal general del equipo." | "$MISSION/pumble-app-api.py" sendMessage "$CID" >>"$LOG" 2>&1 || true
      echo "$maxts" > "$TSF"
      echo "$(date -Is) $KEY dm-blocked sender=$_sid" >> "$LOG"
      return
    fi
  fi
  # Fast path: algunos mensajes explícitos piden solo reacción. Evita router + Codex.
  local fast_mid fast_emoji=""
  fast_mid=$(printf '%s' "$msg" | sed -n 's/^\[messageId \([^]]*\)\].*/\1/p' | head -1)
  if [ -n "$fast_mid" ]; then
    if printf '%s' "$msg" | grep -Eiq 'dame[[:space:]]+like|pon(me)?[[:space:]]+like|no[[:space:]]+respondas[[:space:]]+texto|solo[[:space:]]+(like|reacci[oó]n)|reacciona[[:space:]]+(con[[:space:]]+)?(like|👍)'; then fast_emoji="like"; fi
    if printf '%s' "$msg" | grep -Eiq 'dame[[:space:]]+(fuego|llama)|reacciona[[:space:]]+(con[[:space:]]+)?(fuego|llama|fire|🔥)'; then fast_emoji="fire"; fi
    if printf '%s' "$msg" | grep -Eiq 'marca(lo)?[[:space:]]+como[[:space:]]+(hecho|recibido)|recibido[[:space:]]+sin[[:space:]]+texto|check'; then fast_emoji="check"; fi
    if [ -n "$fast_emoji" ]; then
      "$MISSION/pm.sh" react "$CID" "$fast_mid" "$fast_emoji" >>"$LOG" 2>&1 || true
      echo "$maxts" > "$TSF"
      echo "$(date +%s)" > "$ACTF"
      echo "[$(date -Is) $KEY fast-react] $fast_emoji msg=$fast_mid" >> "$LOG"
      return
    fi
  fi

  local now; now=$(date +%s)
  local lastact; lastact=$(cat "$ACTF" 2>/dev/null || echo 0)

  # Turn-taking de canal: una mención o saludo dirigido solo a otra persona manda.
  # Se corta antes del modelo, incluso si Kepo habló hace pocos minutos.
  if [ "$is_dm" = "0" ] && [ "$directed_elsewhere" = "1" ]; then
    echo "$maxts" > "$TSF"
    echo "[$(date -Is) $KEY routing] skip-directed-elsewhere" >> "$LOG"
    return
  fi

  # Sin mención directa ni continuidad real (Kepo fue el mensaje inmediatamente
  # anterior), siempre pasa por triage. El reloj solo ya no abre la conversación.
  if [ "$is_dm" = "0" ] && [ "$addressed" != "1" ] && [ "$continuing" != "1" ]; then
    if [ "$(triage "$msg")" != "ENGAGE" ]; then echo "$maxts" > "$TSF"; return; fi
  fi

  # Socket Mode entrega solo el evento actual para no adelantar el cursor con
  # mensajes futuros. Antes de invocar el modelo, recupera un contexto acotado
  # y estrictamente anterior al trigger. Routing, autor y política DM siguen
  # dependiendo solo del evento actual.
  local recent_context="" context_file="$response_dir/recent-context.json"
  if [ -n "${KEPO_EVENT_FILE:-}" ]; then
    if [ -n "$THREAD_ROOT" ]; then
      "$MISSION/pumble-app-api.py" threadReplies "$CID" "$THREAD_ROOT" "$RECENT_CONTEXT_LIMIT" > "$context_file" 2>/dev/null || true
    else
      "$MISSION/pumble-app-api.py" listMessages "$CID" "$RECENT_CONTEXT_LIMIT" > "$context_file" 2>/dev/null || true
    fi
    if [ -s "$context_file" ]; then
      recent_context=$(RESP_FILE="$context_file" TRIGGER_TS="$maxts" TRIGGER_ID="$EVENT_MESSAGE_ID" KEPO="$KEPO_ID" PUMBLE_APP_ID="${PUMBLE_APP_ID:-}" UF="$UF" CF="$CF" MISSION="$MISSION" CONTEXT_WINDOW_MS="$RECENT_CONTEXT_WINDOW_MS" CONTEXT_LIMIT="$RECENT_CONTEXT_LIMIT" KEPO_TIMEZONE="${KEPO_TIMEZONE:-America/Lima}" python3 <<'PY'
import datetime as dt
import json
import os
import re
import sys
from zoneinfo import ZoneInfo

sys.path.insert(0, os.environ["MISSION"])
from kepo_routing import recent_context_messages

try:
    with open(os.environ["RESP_FILE"], encoding="utf-8") as handle:
        payload = json.load(handle)
except Exception:
    raise SystemExit
messages = payload if isinstance(payload, list) else (payload.get("messages") or [])
try:
    users = {item["id"]: (item.get("name") or "?") for item in json.load(open(os.environ["UF"]))}
except Exception:
    users = {}
try:
    channels = {}
    for item in json.load(open(os.environ["CF"])):
        channel = item.get("channel", item)
        channels[channel.get("id")] = channel.get("name") or ""
except Exception:
    channels = {}

kepo_id = os.environ["KEPO"]
context = recent_context_messages(
    messages,
    trigger_timestamp=int(os.environ["TRIGGER_TS"]),
    trigger_message_id=os.environ.get("TRIGGER_ID", ""),
    kepo_id=kepo_id,
    kepo_app_id=os.environ.get("PUMBLE_APP_ID", ""),
    context_window_ms=int(os.environ["CONTEXT_WINDOW_MS"]),
    limit=int(os.environ["CONTEXT_LIMIT"]),
)
timezone = ZoneInfo(os.environ["KEPO_TIMEZONE"])

def decode(text):
    def user(match):
        user_id = match.group(1)
        return "@" + ("Kepo" if user_id == kepo_id else users.get(user_id, user_id))
    def channel(match):
        channel_id = match.group(1)
        return "#" + (channels.get(channel_id) or channel_id)
    text = re.sub(r"<<@([0-9a-fA-F]+)>>", user, text)
    return re.sub(r"<<#([0-9a-fA-F]+)>>", channel, text)

for message in context:
    timestamp = int(message.get("timestampMilli") or 0)
    local_time = dt.datetime.fromtimestamp(
        timestamp / 1000,
        tz=dt.timezone.utc,
    ).astimezone(timezone).isoformat(timespec="seconds")
    author = str(message.get("author") or "")
    speaker = users.get(author) or ("Kepo" if author == kepo_id else author or "alguien")
    text = decode((message.get("text") or "").strip())
    if not text and message.get("files"):
        text = "[mensaje con adjunto]"
    print(f"[context messageId {message.get('id') or timestamp}] [timestamp {local_time}] {speaker}: {text}")
PY
)
    fi
  fi

  local model_msg="$msg"
  if [ -n "$recent_context" ]; then
    model_msg="[Contexto reciente anterior al mensaje actual. Úsalo para resolver referencias, compromisos y fechas. No respondas estos mensajes por separado.]
$recent_context
[Mensaje actual]
$msg"
  fi

  local sid resume=""
  sid=$(cat "$SIDF" 2>/dev/null || echo "")
  if [ -n "$sid" ] && [ $(( now - lastact )) -lt "$IDLE_LIMIT" ]; then resume="$sid"; else : > "$SIDF"; fi

  local who; who=$(sender_info "$authors")
  local agenda_json="[]"
  if [ -x "$MISSION/kepo_reminders.py" ]; then
    agenda_json=$("$MISSION/kepo_reminders.py" list 2>>"$LOG" || printf '[]')
  fi
  local where
  if [ "$is_dm" = "1" ]; then
    where="un DM directo (channelId ${CID})"
  elif [ -n "$THREAD_ROOT" ]; then
    where="un hilo dentro del canal #${CNAME:-?} (channelId ${CID}, threadRoot ${THREAD_ROOT})"
  else
    where="el canal #${CNAME:-?} (channelId ${CID})"
  fi
  local senderline="[Estás en ${where}. Lo que respondas se postea aquí mismo, en este canal o hilo. Tu runtime está en ${MISSION}. Las acciones de Pumble son determinísticas: pm.sh solo registra una acción y el servicio host la valida y ejecuta sin exponerte credenciales. Nunca intentes leer vigia.env ni llamar Pumble directo. Para postear en OTRO canal: saca su id con 'bash ${MISSION}/pm.sh chan <nombre>' (ej: pm.sh chan general) y usa 'pm.sh post <id> \"...\"'. Para reaccionar al mensaje en vez de responder texto: usa bash ${MISSION}/pm.sh react ${CID} <messageId> <emoji> con el messageId que aparece en el prompt; si reaccionas, tu respuesta final debe ser exactamente NADA para no mandar mensaje duplicado. Para responder manualmente en hilo: bash ${MISSION}/pm.sh reply ${CID} <messageId> "..." y luego NADA. Para editar/borrar tus mensajes: pm.sh edit ${CID} <messageId> "..." o pm.sh delete ${CID} <messageId>. Para mandar archivos: pm.sh file ${CID} <ruta> "texto". Quien te escribe ahora: ${who}; para 'mándame' o 'su DM' usa 'pm.sh dm <ese id> \"...\"'. Si piden enviarlo después o dicen 'no ahora', programa con 'pm.sh schedule-dm <id> <ISO-8601|+2m> \"...\"' o schedule-post. Un estado scheduled confirma que quedó programado, no entregado; solo succeeded con delivered=true confirma entrega. Pasá lo que escribas por humanizer-es si está disponible; si falla o no carga, escribí natural y posteá igual — NO te bloquees ni reportes que no podés postear por eso.]
"
  local toolhint="[AGENDA CANÓNICA DE COMPROMISOS (leída ahora desde memory.md):
$agenda_json
Antes de responder sobre pendientes, usa esta agenda; no reclasifiques un tipo. Una entrega nunca es reunión salvo evidencia explícita. Cuando alguien acepte un compromiso futuro, regístralo EN ESE MISMO TURNO con: bash $MISSION/kepo_reminders.py add --kind reunion|entrega|tarea|seguimiento --title \"...\" --owner-name \"...\" --owner-id <pumble_id si existe> --due-at <ISO-8601 con zona horaria> --evidence \"mensaje/canal\". Si cambia la fecha usa update <id>. Cuando se cumpla usa done <id>. Además, si tu constitución o mission.md te dan otra cola/herramienta específica, úsala antes de contestar desde memoria. Si un pedido está fuera de tu scope, recházalo corto y deriva.]
"

  local ctx=""
  if [ "$is_dm" = "0" ]; then
    ctx="[Habla SOLO si te nombran, te preguntan, venías conversando, o si hay algo real de tu área que un buen miembro no dejaría pasar. Si la charla NO te necesita, responde EXACTAMENTE: NADA. Si hablas sin que te nombren, sé breve y no encadenes.]
"
  fi

  local RUN_MODEL; RUN_MODEL=$(pick_model "$msg")
  [ ${#image_args[@]} -gt 0 ] && RUN_MODEL="$HEAVY_MODEL"

  local out reply newsid
  # Perfil de quien te escribe — INYECTADO siempre. El modelo no tiene que acordarse de buscarlo:
  # ya viene en el prompt. Así adapta el lenguaje al contexto que el operador configuró para esa persona.
  local sid="${authors##*,}" profile=""
  [ -n "$sid" ] && [ -f "$MISSION/people/$sid.md" ] && profile="[ESTO ES LO QUE SABÉS DE QUIEN TE ESCRIBE — ajustá tu tono, tu lenguaje y el contenido a esto, SIEMPRE. Si aprendés algo nuevo de cómo tratar a esta persona, actualizá su archivo people/${sid}.md:
$(cat "$MISSION/people/$sid.md")
]
"
  if [ -n "$resume" ]; then
    out=$(printf '%s%s%s%s%s' "$senderline" "$profile" "$toolhint" "$ctx" "$model_msg" | KEPO_ACTION_CONTEXT="${KEY}:${maxts}" timeout 600 "$MISSION/run-codex.sh" --model "$RUN_MODEL" --resume "$resume" "${image_args[@]}" 2>>"$LOG")
  else
    out=$(printf '%s%s%s%s%s' "$senderline" "$profile" "$toolhint" "$ctx" "$model_msg" | KEPO_ACTION_CONTEXT="${KEY}:${maxts}" timeout 600 "$MISSION/run-codex.sh" --model "$RUN_MODEL" "${image_args[@]}" 2>>"$LOG")
  fi
  # out vacio = timeout/crash/kill: NO avanzar el puntero; reintentar (tope 3) para no tragar el mensaje.
  if [ -z "$out" ]; then
    local FAILF="$STATE/${KEY}.fails" fails
    fails=$(( $(cat "$FAILF" 2>/dev/null || echo 0) + 1 )); echo "$fails" > "$FAILF"
    echo "[$(date -Is) $KEY] llamada vacia (intento $fails) -> no avanzo puntero, reintento" >> "$LOG"
    if [ "$fails" -ge 3 ]; then echo "$maxts" > "$TSF"; : > "$FAILF"; echo "[$(date -Is) $KEY] 3 fallos seguidos -> avanzo puntero, mensaje sin responder" >> "$LOG"; fi
    return
  fi
  rm -f "$STATE/${KEY}.fails"
  echo "$maxts" > "$TSF"
  reply=$(printf '%s' "$out" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('result','') or '')
except Exception: pass")
  local action_guard
  action_guard=$(printf '%s' "$out" | python3 -c "import sys,json,re
try:
    d=json.load(sys.stdin)
except Exception:
    print('')
    raise SystemExit
reply=(d.get('result') or '').strip()
commands=d.get('commands') or []
cmd_text='\n'.join(c for c in commands if isinstance(c,str))
pm_cmd=bool(re.search(r'/(pm\.sh|pumble-app-api\.py)\b|bash\s+[^\\n]*pm\.sh\b', cmd_text))
action_claim=bool(re.search(r'\b(ya\s+)?(le\s+)?(avis[eé]|escrib[ií]|mand[eé]|poste[eé]|publiqu[eé]|reaccion[eé]|respond[ií]\s+en\s+hilo|sub[ií]|adjunt[eé]|edit[eé]|borr[eé]|elimin[eé])\b|listo,\s+ya\s+le\s+avis[eé]', reply, re.I))
print('BLOCK_ACTION_CLAIM' if action_claim and not pm_cmd else '')")
  if [ "$action_guard" = "BLOCK_ACTION_CLAIM" ]; then
    echo "[$(date -Is) $KEY guard] bloqueo confirmacion de accion externa sin pm.sh: $(printf '%s' "$reply" | tr '\n' ' ' | cut -c1-240)" >> "$LOG"
    reply="No ejecuté esa acción todavía, así que no la doy por hecha."
  fi
  newsid=$(printf '%s' "$out" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('session_id','') or '')
except Exception: pass")
  [ -n "$newsid" ] && echo "$newsid" > "$SIDF"
  echo "$now" > "$ACTF"

  printf '%s' "$out" | RUN_MODEL="$RUN_MODEL" KEY="$KEY" python3 -c "import sys,json,datetime,os
try:
    d=json.load(sys.stdin); u=d.get('usage',{}) or {}
    cached = u.get('cached_input_tokens', u.get('cache_read_input_tokens'))
    print('[%s %s %s codex] in=%s out=%s cache=%s cost=%s' % (datetime.datetime.now().isoformat(timespec='seconds'), os.environ['KEY'], os.environ['RUN_MODEL'], u.get('input_tokens'), u.get('output_tokens'), cached, d.get('total_cost_usd')))
except Exception: pass" >> "$LOG" 2>&1

  # supresion robusta: NADA/SILENCIO aunque el modelo narre antes y ponga el sentinel al final
  if printf '%s' "$reply" | python3 -c "import sys
t=sys.stdin.read().strip().upper()
sys.exit(0 if ((not t) or t in ('NADA','SILENCIO') or t.endswith('NADA') or t.endswith('SILENCIO') or any(l.strip() in ('NADA','SILENCIO') for l in t.splitlines())) else 1)"; then return; fi
  if [ -n "$THREAD_ROOT" ]; then
    printf '%s' "$reply" | "$MISSION/pumble-app-api.py" reply "$CID" "$THREAD_ROOT" >>"$LOG" 2>&1
  else
    printf '%s' "$reply" | CID="$CID" python3 -c "import sys,json,os; print(json.dumps({'channelId':os.environ['CID'],'text':sys.stdin.read()}))" \
      | python3 -c "import sys,json; print(json.load(sys.stdin)['text'], end='')" \
      | "$MISSION/pumble-app-api.py" sendMessage "$CID" >>"$LOG" 2>&1
  fi
)

if [ "${1:-}" = "--event" ]; then
  cid="${2:-}"
  mid="${3:-}"
  root="${4:-}"
  event_file="${5:-}"
  [ -z "$cid" ] && exit 2
  [ -z "$mid" ] && exit 2
  [ -z "$event_file" ] && exit 2
  cinfo=$(CID="$cid" CF="$CF" python3 - <<'INNERPY'
import json, os
cid=os.environ['CID']
try:
    data=json.load(open(os.environ['CF']))
except Exception:
    data=[]
for it in data:
    c=it.get('channel', it)
    if c.get('id') == cid:
        print((c.get('channelType') or '') + '	' + (c.get('name') or ''))
        break
INNERPY
)
  ctype="$(printf '%s' "$cinfo" | cut -f1)"
  cname="$(printf '%s' "$cinfo" | cut -f2-)"
  [ -z "$ctype" ] && ctype="DIRECT"
  KEPO_FORCE_PROCESS="${KEPO_FORCE_PROCESS:-1}" KEPO_EVENT_FILE="$event_file" KEPO_EVENT_MESSAGE_ID="$mid" KEPO_THREAD_ROOT="$root" process_channel "$cid" "$cname" "$ctype"
  exit $?
fi

if [ "${1:-}" = "--channel" ]; then
  cid="${2:-}"
  [ -z "$cid" ] && exit 2
  cinfo=$(CID="$cid" CF="$CF" python3 - <<'INNERPY'
import json, os
cid=os.environ['CID']
try:
    data=json.load(open(os.environ['CF']))
except Exception:
    data=[]
for it in data:
    c=it.get('channel', it)
    if c.get('id') == cid:
        print((c.get('channelType') or '') + '	' + (c.get('name') or ''))
        break
INNERPY
)
  ctype="${3:-$(printf '%s' "$cinfo" | cut -f1)}"
  cname="${4:-$(printf '%s' "$cinfo" | cut -f2-)}"
  [ -z "$ctype" ] && ctype="DIRECT"
  KEPO_FORCE_PROCESS="${KEPO_FORCE_PROCESS:-1}" process_channel "$cid" "$cname" "$ctype"
  exit $?
fi

# --- AUTO-DESCUBRIMIENTO: usa el listChannels ya pedido arriba; pollea miembros (excepto SELF) ---
disc=$(CF="$CF" python3 <<'PY'
import os,json,sys
try:
    with open(os.environ["CF"], encoding="utf-8") as f:
        d=json.load(f)
except Exception: sys.exit(0)
for it in d:
    c=it.get("channel",it)
    if not c.get("isMember"): continue
    ct=c.get("channelType")
    if ct=="SELF": continue
    print("%s\t%s\t%s" % (c.get("id"), ct, (c.get("name") or "")))
PY
)
[ -z "$disc" ] && exit 0
while IFS=$'\t' read -r cid ctype cname; do
  [ -z "$cid" ] && continue
  process_channel "$cid" "$cname" "$ctype"
done <<< "$disc"
