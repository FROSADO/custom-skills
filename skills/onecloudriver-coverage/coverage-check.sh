#!/usr/bin/env bash
#
# coverage-check.sh — onecloudriver coverage helper.
#
# Encapsula la medición de cobertura del repo tal y como la hace el job
# `coverage` de CI (`.github/workflows/ci.yml`), para que el resultado local
# sea comparable con Coveralls. Es el acompañante ejecutable del skill
# `onecloudriver-coverage`; evita los pitfalls documentados en su SKILL.md
# (GITHUB_ACTIONS=true, -tags integration, statements vs líneas).
#
# Uso:
#   coverage-check.sh [flags]
#
# Flags:
#   -c, --ci          simular CI exactamente (GITHUB_ACTIONS=true)   [defecto]
#   -l, --local       NO simular CI (GITHUB_ACTIONS sin forzar; corre tests
#                     que CI salta, p. ej. smoke; solo para diagnóstico)
#   -t, --tags TAGS   tags de build adicionales (defecto: "integration")
#   -o, --out FILE    dónde guardar coverage.out (defecto: /tmp/coverage-check.out)
#   -z, --zeros       listar funciones con 0.0% de cobertura en internal/fs
#   -u, --under N     listar funciones por debajo de N% (defecto: desactivado)
#   -p, --pkg PKG     filtrar funciones por paquete (defecto: internal/fs)
#   -q, --quiet       solo imprimir el total (statements Y líneas)
#   -h, --help        esta ayuda
#
# Salida: total de statements (como `go tool cover`) y total de líneas
# (como goveralls/Coveralls). Son DOS métricas distintas — ver SKILL.md.

set -uo pipefail

# Punto decimal consistente (el locale del sistema puede dar coma en awk).
export LC_NUMERIC=C

# ── Configuración ────────────────────────────────────────────────────────────

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
OUT="${OCR_COV_OUT:-/tmp/coverage-check.out}"
TAGS="integration"
SIMULATE_CI=1
ZEROS=0
UNDER=""
PKG="internal/fs"
QUIET=0

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0; }

# ── Argumentos ───────────────────────────────────────────────────────────────

while [ $# -gt 0 ]; do
    case "$1" in
        -c|--ci)     SIMULATE_CI=1 ;;
        -l|--local)  SIMULATE_CI=0 ;;
        -t|--tags)   TAGS="$2"; shift ;;
        -o|--out)    OUT="$2"; shift ;;
        -z|--zeros)  ZEROS=1 ;;
        -u|--under)  UNDER="$2"; shift ;;
        -p|--pkg)    PKG="$2"; shift ;;
        -q|--quiet)  QUIET=1 ;;
        -h|--help)   usage ;;
        *) die "flag desconocido: $1 (usa -h para ayuda)" ;;
    esac
    shift
done

cd "$REPO_ROOT" || die "no se pudo entrar en $REPO_ROOT"

# ── 1. Generar coverage como CI ──────────────────────────────────────────────

# IMPORTANTE: GITHUB_ACTIONS=true salta los tests que CI salta (smoke, etc.)
# y -tags integration compila los tests FUSE. Sin -count=1, `go test` podría
# reutilizar la caché y dar un perfil vacío o stale.
if [ "$SIMULATE_CI" -eq 1 ]; then
    export GITHUB_ACTIONS=true
else
    unset GITHUB_ACTIONS
fi

COVERPKG="./internal/...,./cmd/..."
ARGS=(-tags "$TAGS" -count=1 -coverprofile="$OUT" -covermode=atomic -coverpkg="$COVERPKG")

if [ "$QUIET" -eq 1 ]; then
    go test "${ARGS[@]}" ./internal/... ./cmd/... >/dev/null 2>&1 \
        || die "go test falló (revisa el fallo sin -q)"
else
    echo "==> go test ${ARGS[*]} ./internal/... ./cmd/..."
    go test "${ARGS[@]}" ./internal/... ./cmd/... || die "go test falló"
fi

# ── 2. Totales: statements (go tool cover) y líneas (Coveralls) ─────────────

STATEMENTS="$(go tool cover -func="$OUT" | tail -1 | awk '{print $NF}')"

# Conversión a líneas — replica goveralls: una línea cuenta si >=1 bloque
# con count>0 la toca. Formato: archivo.go:iniLinea.iniCol,finLinea.finCol N count
LINES_TOTAL=$(awk '!/^mode:/ && NF==3 {
    split($1, a, ":"); split(a[2], b, ",");
    split(b[1], s, "."); split(b[2], e, ".");
    for (l = s[1]; l <= e[1]; l++) { key = a[1] SUBSEP l; if ($3 > max[key]) max[key] = $3 }
} END { n = 0; for (k in max) n++; print n }' "$OUT")

LINES_COVERED=$(awk '!/^mode:/ && NF==3 {
    split($1, a, ":"); split(a[2], b, ",");
    split(b[1], s, "."); split(b[2], e, ".");
    for (l = s[1]; l <= e[1]; l++) { key = a[1] SUBSEP l; if ($3 > max[key]) max[key] = $3 }
} END { n = 0; for (k in max) if (max[k] > 0) n++; print n }' "$OUT")

if [ "$LINES_TOTAL" -gt 0 ] 2>/dev/null; then
    LINES_PCT=$(awk -v c="$LINES_COVERED" -v t="$LINES_TOTAL" 'BEGIN { printf "%.3f", 100*c/t }')
else
    LINES_PCT="n/a"
fi

echo
echo "──────────────────────────────────────────────"
echo "  statements (go tool cover):  $STATEMENTS"
echo "  líneas      (Coveralls):     $LINES_PCT%  ($LINES_COVERED/$LINES_TOTAL)"
echo "  perfil: $OUT"
echo "──────────────────────────────────────────────"
echo

# ── 3. Funciones a 0% / por debajo de un umbral ─────────────────────────────

if [ "$ZEROS" -eq 1 ] || [ -n "$UNDER" ]; then
    if [ "$ZEROS" -eq 1 ]; then
        echo "==> Funciones con 0.0% en $PKG:"
        go tool cover -func="$OUT" | grep "$PKG" | awk '$NF == "0.0%" {print}'
    fi
    if [ -n "$UNDER" ]; then
        echo "==> Funciones por debajo de ${UNDER}% en $PKG:"
        go tool cover -func="$OUT" | grep "$PKG" | awk -v u="$UNDER" \
            '{ pct = $NF; gsub(/%/, "", pct); if (pct+0 < u+0) print }'
    fi
    echo
fi

# ── Notas ────────────────────────────────────────────────────────────────────

if [ "$QUIET" -eq 0 ]; then
    echo "Notas:"
    echo "  • Coveralls usa LÍNEAS; go tool cover usa STATEMENTS (~7-9 pt de diferencia en este repo)."
    if [ "$SIMULATE_CI" -eq 1 ]; then
        echo "  • Ejecutado con GITHUB_ACTIONS=true (como el job coverage de CI)."
    else
        echo "  • Ejecutado SIN GITHUB_ACTIONS — incluye tests que CI salta (smoke, auth sin -short)."
    fi
    echo "  • Comparar con Coveralls: descargar el artefacto del run con"
    echo "      gh run download <run-id> -n coverage -D <dir>"
fi
