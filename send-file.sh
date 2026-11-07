#!/bin/bash
# Kepo — PUBLICAR un archivo y obtener un link para compartir por Pumble.
# Copia el archivo a la carpeta servida bajo un token aleatorio (link no-adivinable, no se lista)
# y te devuelve la URL publica. Vos despues mandas ese link en el chat.
# Uso: send-file.sh <ruta-al-archivo>   ->   imprime  https://files.example.test/<token>/<nombre>
set -eu
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
source "$MISSION/vigia.env"
: "${FILES_BASE_URL:?Set FILES_BASE_URL in vigia.env before publishing a file}"
PUB="$MISSION/public"
SRC="${1:?uso: send-file.sh <archivo>}"
[ -f "$SRC" ] || { echo "no existe el archivo: $SRC" >&2; exit 1; }
mkdir -p "$PUB"
TOK=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d " \n")
base=$(basename "$SRC" | tr " " "_" | tr -cd "A-Za-z0-9._-")
[ -z "$base" ] && base="archivo"
mkdir -p "$PUB/$TOK"
cp "$SRC" "$PUB/$TOK/$base"
echo "${FILES_BASE_URL%/}/$TOK/$base"
