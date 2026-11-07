#!/bin/bash
# Kepo — generar PDF LIMPIO desde Markdown o HTML. A4 vertical, ancho completo, tablas que se ven bien.
# Markdown -> pandoc FRAGMENTO (sin su plantilla, que centra y deja espacios) -> envuelto en mi HTML/CSS -> weasyprint.
# HTML -> weasyprint directo.
# Uso: make-pdf.sh <archivo.md|.html> [salida.pdf]   ->   imprime la ruta del PDF
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
SRC="${1:?uso: make-pdf.sh <archivo.md o .html> [salida.pdf]}"
[ -f "$SRC" ] || { echo "no existe: $SRC" >&2; exit 1; }
OUT="${2:-${SRC%.*}.pdf}"
WORK=$(mktemp -d)

read -r -d '' CSS <<'CSS'
@page { size: A4; margin: 1.6cm 1.4cm; }
html, body { margin:0; padding:0; }
body { font-family:"Liberation Sans",Arial,sans-serif; font-size:10.5pt; line-height:1.4; color:#222; }
h1 { color:#1a3e6e; font-size:19pt; margin:0 0 .2em; } h1+p { color:#666; margin-top:0; }
h2 { color:#1a3e6e; font-size:14pt; margin:1.1em 0 .3em; border-bottom:1px solid #dce3ee; padding-bottom:2px; }
h3 { color:#27496d; font-size:11.5pt; margin:.8em 0 .2em; }
a { color:#1a5fb4; word-break:break-all; }
code { background:#eee; padding:1px 3px; font-family:monospace; font-size:9.5pt; }
ul { margin:.3em 0 .3em 1.2em; padding:0; }
table { width:100%; border-collapse:collapse; margin:.5em 0 1em; font-size:9pt; }
th, td { border:1px solid #b9b9b9; padding:4px 7px; text-align:left; vertical-align:top; }
th { background:#e8eef7; font-weight:bold; }
tr:nth-child(even) td { background:#f6f8fb; }
CSS

case "$SRC" in
  *.md|*.markdown)
    FRAG="$WORK/frag.html"
    pandoc "$SRC" -f gfm -t html5 -o "$FRAG" 2>"$WORK/err" \
      || { echo "pandoc fallo:" >&2; cat "$WORK/err" >&2; rm -rf "$WORK"; exit 1; }
    { printf '<!doctype html><html><head><meta charset="utf-8"><style>%s</style></head><body>' "$CSS"; cat "$FRAG"; printf '</body></html>'; } > "$WORK/doc.html"
    weasyprint "$WORK/doc.html" "$OUT" 2>"$WORK/werr" \
      || { echo "weasyprint fallo:" >&2; cat "$WORK/werr" >&2; rm -rf "$WORK"; exit 1; } ;;
  *)
    weasyprint "$SRC" "$OUT" 2>"$WORK/werr" \
      || { echo "weasyprint fallo:" >&2; cat "$WORK/werr" >&2; rm -rf "$WORK"; exit 1; } ;;
esac

[ -f "$OUT" ] || { echo "no se genero el PDF" >&2; rm -rf "$WORK"; exit 1; }
rm -rf "$WORK"
echo "$OUT"
