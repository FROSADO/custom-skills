#!/usr/bin/env bash
#
# gh-workflow.sh — onecloudriver GitHub workflow helper.
#
# Encapsula las operaciones `gh`/`git` habituales del repo (revisión de la
# iteración, checks de PR, merge squash, comentarios de issues, limpieza de
# ramas). Es el acompañante ejecutable del skill `onecloudriver-iteration-review`;
# cada subcomando evita los pitfalls documentados en su SKILL.md.
#
# Configuración (variables de entorno, opcionales):
#   OCR_GH_OWNER   owner de GitHub              (defecto: FROSADO)
#   OCR_GH_REPO    nombre del repo              (defecto: onecloudriver)
#   OCR_GH_PROJECT número del project board     (defecto: 2)
#
# Uso:
#   gh-workflow.sh <comando> [args...]
#
# Comandos:
#   repo                       repo + estado de autenticación gh
#   issues                     issues abiertas (número, labels, título)
#   prs                        PRs abiertos + ramas remotas issue-* sin PR
#   checks <N>                 checks de CI y mergeabilidad de un PR
#   merge <N>                  merge squash de un PR + limpieza de rama local
#   board [filtro]             items del project board (filtro opcional por texto)
#   milestones                 milestones activos + issues por milestone
#   issue <N>                  detalle de una issue (title/labels/milestone/body)
#   comment <N> <fichero>      comentar una issue desde un fichero Markdown
#   pr <rama> <título> <fichero>  abrir un PR (body con "Closes #N")
#   cleanup-branch <rama> [--yes]  borrar rama local+remota (verifica antes)
#   review                     revisión completa (repo → milestones)
#   help                       esta ayuda

set -uo pipefail

OWNER="${OCR_GH_OWNER:-FROSADO}"
REPO="${OCR_GH_REPO:-onecloudriver}"
PROJECT="${OCR_GH_PROJECT:-2}"
REPO_FLAG="--repo ${OWNER}/${REPO}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need_gh() { command -v gh >/dev/null 2>&1 || die "gh CLI no encontrado en PATH"; }

usage() {
  cat <<'EOF'
Uso: gh-workflow.sh <comando> [args...]

Comandos:
  repo                       repo + estado de autenticación gh
  issues                     issues abiertas (número, labels, título)
  prs                        PRs abiertos + ramas remotas issue-* sin PR
  checks <N>                 checks de CI y mergeabilidad de un PR
  merge <N>                  merge squash de un PR + limpieza de rama local
  board [filtro]             items del project board (filtro opcional por texto)
  milestones                 milestones activos + issues por milestone
  issue <N>                  detalle de una issue (title/labels/milestone/body)
  comment <N> <fichero>      comentar una issue desde un fichero Markdown
  pr <rama> <título> <fichero>  abrir un PR (body con "Closes #N")
  cleanup-branch <rama> [--yes]  borrar rama local+remota (verifica antes)
  review                     revisión completa (repo → milestones)
  help                       esta ayuda

Config (env): OCR_GH_OWNER (def FROSADO), OCR_GH_REPO (def onecloudriver),
              OCR_GH_PROJECT (def 2).
EOF
}

repo() {
  need_gh
  git remote -v
  echo
  gh repo view ${REPO_FLAG} --json nameWithOwner,url,description \
    --jq '{nameWithOwner, url, description}'
  echo
  gh auth status
  echo
  echo "active user: $(gh api user --jq .login)"
}

issues() {
  need_gh
  local tpl=$'{{range .}}{{.number}}\t{{.title}}\t{{range .labels}}{{.name}} {{end}}\t{{.createdAt}}\n{{end}}'
  gh issue list ${REPO_FLAG} --state open --limit 100 \
    --json number,title,labels,createdAt \
    --template "$tpl" \
    | sort -n
  echo
  echo "open: $(gh issue list ${REPO_FLAG} --state open --limit 100 --json number | jq length)"
}

prs() {
  need_gh
  local tpl=$'{{range .}}PR #{{.number}} ({{.headRefName}}): {{.title}}\n{{end}}'
  gh pr list ${REPO_FLAG} --state open --limit 50 \
    --json number,title,headRefName \
    --template "$tpl"
  echo
  echo "remote issue-* branches:"
  # Regla de oro: fetch secuencial ANTES de leer refs remotas.
  git fetch origin --prune >/dev/null 2>&1
  git branch -r | grep -E 'issue-' || echo '  (none)'
}

checks() {
  local n="${1:?uso: checks <N>}"
  need_gh
  gh pr checks "$n" ${REPO_FLAG}
  echo
  gh pr view "$n" ${REPO_FLAG} --json mergeable,mergeStateStatus \
    --jq '{mergeable, mergeStateStatus}'
  echo "nota: coverage/coveralls es informativo (no es de los 5 checks requeridos)"
}

merge() {
  local n="${1:?uso: merge <N>}"
  need_gh
  local branch
  branch="$(gh pr view "$n" ${REPO_FLAG} --json headRefName --jq .headRefName)"
  echo "PR #$n (rama: $branch)"
  gh pr merge "$n" ${REPO_FLAG} --squash --delete-branch || die "merge de #$n falló"
  # Regla de oro: fetch secuencial ANTES de tocar refs locales.
  git fetch origin --prune >/dev/null 2>&1
  if git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
    git checkout main >/dev/null 2>&1 || die "no se pudo hacer checkout de main"
    git branch -D "$branch"
  fi
}

board() {
  local filter="${1:-}"
  need_gh
  gh project list --owner "$OWNER" --limit 10
  echo
  gh project item-list "$PROJECT" --owner "$OWNER" --limit 100 --format json \
    --jq '.items[] | "\(.content.number // "-")\t\(.status // "-")\t\(.priority // "-")\t\(.size // "-")\t\(.iteration.title // "-")\t\(.content.title)"' \
    | { if [[ -n "$filter" ]]; then grep -F "$filter" || true; else cat; fi; } \
    | sort -k1 -n
}

milestones() {
  need_gh
  gh api "repos/${OWNER}/${REPO}/milestones?state=open&per_page=20" \
    --jq '.[] | "\(.title) | open: \(.open_issues) closed: \(.closed_issues)"'
  echo
  echo "open issues per milestone:"
  local tpl=$'{{range .}}{{if .milestone}}{{.number}} | {{.milestone.title}} | {{.title}}\n{{end}}{{end}}'
  gh issue list ${REPO_FLAG} --state open --limit 100 \
    --json number,title,milestone \
    --template "$tpl"
  echo
}

issue() {
  local n="${1:?uso: issue <N>}"
  need_gh
  gh issue view "$n" ${REPO_FLAG} --json number,title,state,labels,milestone,body \
    --jq '{number, title, state, labels: [.labels[].name], milestone: .milestone.title, body}'
}

comment() {
  local n="${1:?uso: comment <N> <fichero>}"
  local f="${2:?uso: comment <N> <fichero>}"
  need_gh
  [[ -f "$f" ]] || die "fichero no encontrado: $f"
  gh issue comment "$n" ${REPO_FLAG} --body-file "$f"
}

pr() {
  local branch="${1:?uso: pr <rama> <título> <fichero>}"
  local title="${2:?uso: pr <rama> <título> <fichero>}"
  local f="${3:?uso: pr <rama> <título> <fichero>}"
  need_gh
  [[ -f "$f" ]] || die "fichero no encontrado: $f"
  gh pr create ${REPO_FLAG} --base main --head "$branch" --title "$title" --body-file "$f"
}

cleanup_branch() {
  local b="${1:?uso: cleanup-branch <rama> [--yes]}"
  local yes="${2:-}"
  need_gh
  git fetch origin --prune >/dev/null 2>&1
  echo "commits en origin/$b:"
  git log "origin/$b" --oneline -5 2>/dev/null || echo "  (no existe remota)"
  echo
  echo "diff stat origin/$b .. origin/main:"
  git diff --stat "origin/$b" origin/main 2>/dev/null || true
  echo
  if [[ "$yes" != "--yes" ]]; then
    echo "para borrar, ejecuta de nuevo con --yes (revisa el diff primero)"
    return 0
  fi
  git push origin --delete "$b" 2>/dev/null || echo "rama remota '$b' ya no existe"
  git branch -D "$b" 2>/dev/null || echo "no hay rama local '$b'"
}

review() {
  echo "=== repo/auth ==="
  repo
  echo
  echo "=== open issues ==="
  issues
  echo
  echo "=== open PRs ==="
  prs
  echo
  echo "=== board ==="
  board
  echo
  echo "=== milestones ==="
  milestones
}

case "${1:-help}" in
  repo) repo ;;
  issues) issues ;;
  prs) prs ;;
  checks) checks "${2:-}" ;;
  merge) merge "${2:-}" ;;
  board) board "${2:-}" ;;
  milestones) milestones ;;
  issue) issue "${2:-}" ;;
  comment) comment "${2:-}" "${3:-}" ;;
  pr) pr "${2:-}" "${3:-}" "${4:-}" ;;
  cleanup-branch) cleanup_branch "${2:-}" "${3:-}" ;;
  review) review ;;
  help|-h|--help) usage ;;
  *) usage; die "comando desconocido: ${1:-}" ;;
esac
