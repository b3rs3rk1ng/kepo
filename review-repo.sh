#!/usr/bin/env bash
# review-repo.sh — clona un repo PÚBLICO de GitHub en read-only y vuelca su digest.
# Uso: review-repo.sh <url-o-owner/repo>
# Nunca ejecuta código del repo (no npm install, no build). Solo clona y lee.
# Pensado para que Kepo revise repos sin pelear con el allowlist: UN solo comando.
set -euo pipefail

ARG="${1:-}"
[ -z "$ARG" ] && { echo "uso: review-repo.sh <url-o-owner/repo>"; exit 2; }

# Normaliza a owner/repo
SLUG=$(printf '%s' "$ARG" \
  | sed -E 's#^https?://github\.com/##; s#\.git$##; s#/+$##' \
  | sed -E 's#^git@github\.com:##')
OWNER=$(printf '%s' "$SLUG" | cut -d/ -f1)
NAME=$(printf '%s' "$SLUG"  | cut -d/ -f2)
[ -z "$OWNER" ] || [ -z "$NAME" ] && { echo "no pude parsear '$ARG' a owner/repo"; exit 2; }

DEST="/tmp/kepo-repos/${OWNER}-${NAME}"
mkdir -p /tmp/kepo-repos
rm -rf "$DEST"

echo "=== META (gh repo view) ==="
gh repo view "${OWNER}/${NAME}" --json name,description,visibility,isPrivate,primaryLanguage,pushedAt,defaultBranchRef,licenseInfo 2>&1 \
  | python3 -c "import sys,json;d=json.load(sys.stdin);print('\n'.join(f'{k}: {v}' for k,v in d.items()))" 2>/dev/null \
  || echo "(gh repo view falló — quizá no existe o no es accesible)"

echo
echo "=== CLONE (--depth 1, read-only) ==="
if ! git clone --depth 1 "https://github.com/${OWNER}/${NAME}.git" "$DEST" 2>&1; then
  echo "CLONE_FAILED: el repo no es accesible (privado, no existe, o sin permisos)."
  exit 1
fi

cd "$DEST"
echo
echo "=== ÁRBOL (sin .git/node_modules) ==="
find . -type f \
  -not -path './.git/*' \
  -not -path '*/node_modules/*' \
  -not -path '*/.expo/*' \
  -not -path '*/dist/*' \
  | sed 's#^\./##' | sort

echo
echo "=== ARCHIVOS CLAVE (read-only, max 400 líneas c/u) ==="
for f in $(find . -type f \
  -not -path './.git/*' \
  -not -path '*/node_modules/*' \
  -not -path '*/.expo/*' \
  -not -path '*/dist/*' \
  \( -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.jsx' \
     -o -name '*.json' -o -name '*.md' -o -name '*.py' -o -name '*.go' \
     -o -name '*.yaml' -o -name '*.yml' -o -name '*.toml' -o -name '*.env.example' \) \
  | sed 's#^\./##' | sort); do
  sz=$(wc -c < "$f" 2>/dev/null || echo 0)
  [ "$sz" -gt 200000 ] && { echo "----- $f (SKIP, ${sz} bytes) -----"; continue; }
  echo "----- $f -----"
  head -400 "$f"
  echo
done

echo
echo "=== FIN. Archivos clonados en: $DEST (puedes leer cualquiera con Read). ==="
