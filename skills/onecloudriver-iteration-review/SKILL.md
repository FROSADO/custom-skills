---
name: onecloudriver-iteration-review
description: "Revisa el estado actual del proyecto onecloudriver en GitHub (issues abiertas, PRs, project board, milestones, iteraciones) y produce un informe de tareas pendientes agrupadas por estado, categoría y prioridad. Usa SIEMPRE que se pida 'revisar el estado de la iteración', 'ver tareas pendientes del proyecto', 'listar issues abiertas', 'qué falta por hacer', o antes de decidir qué issue implementar. Incluye los comandos gh exactos y los errores/pitfalls conocidos."
user-invocable: true
---

# onecloudriver — Revisión del estado de la iteración / tareas pendientes

> Define las tareas de la revisión del estado actual del proyecto en GitHub.
> Si te piden "revisa el estado actual de la iteración" (o variantes: "tareas
> pendientes", "qué falta", "issues abiertas"), ejecuta **todas** las tareas
> de este skill y sintetiza el informe final.

## 🌐 Idioma

- El **informe** para el usuario puede ir en el idioma de la conversación
  (el usuario de este repo suele trabajar en español).
- Cualquier **salida publicada en GitHub** (crear/editar issues, PRs,
  comentarios) va siempre en **inglés** (ver skill `onecloudriver-contributing`).

## ✅ Requisitos previos

- `gh` CLI autenticado: `gh auth status` (debe mostrar una cuenta activa).
- Repo clonado con remote configurado: `git remote -v`.
- Opcional: `jq` y `python3` (se usan para contar y parsear JSON).

## ⚠️ Regla de oro: `git fetch` SIEMPRE secuencial, NUNCA en paralelo con lecturas

**Nunca** lances en paralelo un comando que haga `git fetch` y otro que lea
refs remotas (`origin/main`, `origin/<rama>`, ...). Si van en paralelo, el
lector puede leer la ref **obsoleta** (antes de que el fetch la actualice) y
llegar a conclusiones falsas.

Incidente real (2026-08-12): al verificar si una rama ya mergeada se podía
borrar, se lanzaron en paralelo `git fetch origin --prune` y `git show
origin/main:...`. El segundo leyó `origin/main` SIN el merge → parecía que
`main` no tenía el trabajo (grep vacío, `git diff` de ~217 líneas) → casi se
concluye erróneamente que la rama NO estaba mergeada. Al repetir la
comprobación en secuencia (fetch ya completado) resultó que los árboles eran
**idénticos** (`git diff --stat HEAD origin/main` vacío).

Regla a seguir:

1. Si la verificación necesita refs remotas actualizadas, ejecuta el
   `git fetch` en un comando **secuencial aislado** y espera su resultado
   antes de lanzar nada más.
2. Solo después lanza las lecturas (esas sí pueden ir en paralelo entre sí).
3. Antes de cualquier operación destructiva (borrar rama/tag, force-push),
   verifica SIEMPRE en secuencia con la ref ya actualizada:
   `git diff --stat HEAD origin/main` vacío == mismo contenido (aplica
   también a merges squash, donde `git branch --merged` NO reconoce la rama).

## 🛠️ Script helper: `gh-workflow.sh`

La mayoría de las tareas 1-8 (y el merge/limpieza de ramas) se pueden ejecutar
con el script incluido en este skill, que encapsula los comandos `gh`/`git`
exactos y aplica por ti la Regla de oro (fetch secuencial), el `--body-file`
y el squash merge con limpieza:

```bash
# Ruta: mismo directorio que este SKILL.md
.agents/skills/onecloudriver-iteration-review/gh-workflow.sh <comando>
# (copia espejo en .claude/skills/onecloudriver-iteration-review/gh-workflow.sh)
```

| Comando | Equivale a | Escribe/borra |
|---|---|---|
| `repo` | Tarea 1 + 2 | no |
| `issues` | Tarea 3 + 4 | no |
| `prs` | Tarea 5 | no |
| `checks <N>` | Tarea 5b (checks + mergeable) | no |
| `merge <N>` | Tarea 5b (squash + delete-branch + limpieza local) | **sí** |
| `board [filtro]` | Tarea 6 | no |
| `milestones` | Tarea 7 + 8 | no |
| `issue <N>` | ver detalle de una issue | no |
| `comment <N> <fichero>` | comentar issue vía `--body-file` | escribe |
| `pr <rama> <título> <fichero>` | abrir PR (`--base main`) | escribe |
| `cleanup-branch <rama> [--yes]` | borrar rama local+remota | **sí** |
| `review` | Tareas 1-8 completas | no |

Configuración por variables de entorno: `OCR_GH_OWNER` (def. `FROSADO`),
`OCR_GH_REPO` (def. `onecloudriver`), `OCR_GH_PROJECT` (def. `2`).

Reglas que el script ya aplica por ti:

- `git fetch --prune` SIEMPRE secuencial antes de leer refs remotas (Regla de oro).
- `merge` hace squash + `--delete-branch` y luego limpia la rama local con `git branch -D`.
- `comment`/`pr` usan `--body-file` (nunca `--body "..."`).
- `cleanup-branch` NO borra sin `--yes`: muestra antes el log y el diff de la rama.
- `issues`/`prs`/`milestones` emiten un item por línea (el `--template` original
  pegaba todo en una sola línea con `\t` literales; el script usa `$'...'` para
  tabuladores y saltos reales, así el `sort -n` funciona de verdad).

## 📋 Tareas de la revisión (ejecutar TODAS)

### Tarea 1 — Identificar el repositorio

```bash
git remote -v
gh repo view --json nameWithOwner,url,description
```

Anota `OWNER/REPO` (p. ej. `FROSADO/onecloudriver`) — se usa en todos los
comandos siguientes como `--repo OWNER/REPO`.

### Tarea 2 — Verificar autenticación de gh

```bash
gh auth status
```

Si hay varias cuentas en el keyring, asegurarse de que la **activa** es la que
tiene acceso al repo (`gh api user --jq .login` para comprobar la activa).

### Tarea 3 — Listar issues abiertas (con labels y fechas)

```bash
gh issue list --repo OWNER/REPO --state open --limit 100 \
  --json number,title,labels,createdAt \
  --template '{{range .}}{{.number}}\t{{.title}}\t{{range .labels}}{{.name}} {{end}}\t{{.createdAt}}{{end}}'
```

Ordenar el resultado por número si la salida no viene ordenada:
`| sort -n` (cuidado: los `\t` se conservan al pipear, funciona bien).

> ⚠️ En los templates de `gh`, `join` exige **exactamente 2 argumentos**
> (`join .labels ", "`), no 3. Si intentas pasar un separador de salida extra
> falla con `wrong number of args for join`. Usa el `{{range .labels}}...{{end}}`
> de arriba en su lugar.

### Tarea 4 — Contar issues abiertas/cerradas

```bash
gh issue list --repo OWNER/REPO --state open --limit 100 --json number | jq length
gh issue list --repo OWNER/REPO --state closed --limit 1 --json number | jq length   # solo para saber si hay cerradas
```

> Si el número de issues abiertas es 100 exactamente, puede haber más: subir
> el `--limit` o usar `--paginate` para confirmar el total.

### Tarea 5 — Listar PRs abiertos

```bash
gh pr list --repo OWNER/REPO --state open --limit 50 --json number,title,headRefName,body \
  --template '{{range .}}PR #{{.number}} ({{.headRefName}}): {{.title}}{{end}}'
```

Un PR abierto puede significar que una issue "pendiente" ya está en curso
(aunque no esté marcada como asignada/en progreso en el board).

> 💡 Si hay una rama local/remota `issue-N-*` SIN PR abierto (visible con
> `git status -sb` / `git branch -r`), el trabajo está **implementado pero
> sin PR** — menciónalo en el informe como acción pendiente del propio flujo.

### Tarea 5b — Estado de los checks de CI de un PR (y merge)

Solo si hay PRs abiertos (o se acaba de crear uno) y el usuario pregunta por
el CI:

```bash
gh pr checks <N> --repo OWNER/REPO
gh pr view <N> --repo OWNER/REPO --json mergeable,mergeStateStatus \
  --jq '{mergeable, mergeStateStatus}'
# ¿main tiene branch protection? (404 = sin protección → el merge no está bloqueado)
gh api repos/OWNER/REPO/branches/main/protection
```

Pitfalls aprendidos (PR #51, 2026-08-12):

- **`gh pr checks` solo muestra los checks que YA han arrancado.** Justo
  tras abrir el PR solo aparece `Build`; los otros 4 (Tests unit+race, Tests
  integration FUSE, Lint, Security Audit) aparecen como `pending` cuando
  `Build` termina (en `ci.yml` llevan `needs: build`). No alarmarse si al
  principio solo aparece Build.
- **`coverage/coveralls` (check externo) puede salir `fail` aunque el run
  del workflow esté `success`** (p. ej. "Coverage decreased (-0.06%) to
  73.021%"). NO es uno de los 5 checks requeridos por CONTRIBUTING (Build,
  Tests unit+race, Tests integration FUSE, Lint, Security Audit) y, sin
  branch protection, NO bloquea el merge. Sí provoca `mergeStateStatus:
  UNSTABLE` aunque `mergeable: MERGEABLE`.
- Los 5 checks requeridos son los del `ci.yml`; `coverage/coveralls` y
  `Coverage Report` son informativos para el merge.

Merge con squash (convenio del repo):

```bash
gh pr merge <N> --repo OWNER/REPO --squash --delete-branch
```

- `--delete-branch` borra la rama **remota** automáticamente al mergear.
- Con `Closes #N` en el body, la issue se cierra sola y el item del board
  pasa a **Done** (verificable con `gh issue view <N>` y la Tarea 6).
- Local: `git branch -d` falla con "not fully merged" (git NO reconoce
  merges squash) → borrar con `git branch -D`. Es la misma regla de la
  "Regla de oro", punto 3.
- Tras el merge, `git fetch origin --prune` (secuencial, regla de oro) para
  recoger el squash en `origin/main` y el borrado de la rama remota.

### Tarea 5c — Verificar instalación del paquete en contenedor (lección `path-exclude`)

Solo si la issue/PR toca el **empaquetado** (`.deb`/`.rpm`, p. ej. issues de
packaging como la #44) y se quiere validar que el paquete se instala bien en
un contenedor:

**⚠️ Pitfall crítico (aprendido el 2026-08-12, testing de la #44): NUNCA uses
una imagen `-slim` (p. ej. `debian:bookworm-slim`) para verificar la
instalación de documentación/man pages.** Las imágenes slim llevan en
`/etc/dpkg/dpkg.cfg.d/docker`:

```
path-exclude /usr/share/doc/*
path-exclude /usr/share/man/*
```

Eso hace que `dpkg -i` **lea los datos y los descarte a propósito** (las slim
omiten docs/man para ahorrar espacio) — aunque el paquete sea 100% correcto.

Síntoma que produce conclusiones falsas: binario y unit instalados, pero
`README.md` y `man1/*` "no existen en disco", mientras `dpkg -L` los lista y
`dpkg-deb -x` los extrae sin problema. Fácil de malinterpretar como "el .deb
está roto" cuando el defecto es de la **imagen**, no del paquete.

Cómo actuar:

1. **Usar la imagen normal** (`debian:bookworm`) para la prueba de
   instalación completa — ahí `dpkg -i` instala todo.
2. Diagnóstico rápido del síntoma:
   `cat /etc/dpkg/dpkg.cfg.d/* | grep path-exclude`.
3. Prueba de control para confirmar que es del entorno: instalar `man-db`
   (paquete oficial Debian) → también "pierde" sus man pages en slim.
4. Para verificar el **contenido** del paquete (unit, man, README), leerlo
   directamente del artefacto — NO pasa por `path-exclude`:
   `dpkg-deb --fsys-tarfile onecloudriver_*.deb | tar -xO ./usr/lib/systemd/user/onecloudriver@.service`
   (mismo método que el paso "Verify packaged systemd unit" de `release.yml`).

> 💡 El flujo completo (imagen correcta, herramientas, Go, clone, artefactos
> stale, sanity checks `%i`, verificación post-instalación) está en el skill
> `onecloudriver-container-testing` — úsalo SIEMPRE que haya que probar el
> paquete en contenedor.

### Tarea 5d — Bug del patrón `cpio` en `release.yml` (lección de la #53)

Al revisar/diseñar pasos de CI que **extraen ficheros de un `.rpm`** con
`rpm2cpio | cpio`, hay que recordar dos trampas reales que produjeron un paso
que extraía **0 bytes** y habría hecho fallar el primer release `v*`
(incidente #53, corregido en #54):

1. **`rpm2cpio` guarda los paths con prefijo `./`** → el patrón de `cpio`
   DEBE llevar `./` (si no, no coincide nada).
2. **El flag `-d` rompe `--to-stdout`** (GNU cpio 2.15): con `-d`, cpio no
   emite nada a stdout aunque el patrón coincida.

Combinación correcta:

```bash
rpm2cpio onecloudriver-*.rpm \
  | cpio -i --to-stdout './usr/lib/systemd/user/onecloudriver@.service'
```

> La discrepancia con el `.deb` es sutil: `tar -xO ./usr/...` ya lleva `./`,
> así que ese lado funcionaba; solo el lado `.rpm` estaba roto. Al verificar
> un paso de release que extrae de paquetes, probar el comando REAL (no solo
> el del Makefile) y comprobar el nº de bytes, no solo el exit code (cpio
> devuelve 0 aunque extraiga 0 bytes).

### Tarea 6 — Consultar el project board (estado por item)

```bash
# 1. Listar proyectos del owner (NOTA: gh project NO acepta --repo)
gh project list --owner OWNER --limit 10
```

> ⚠️ Pitfall: `gh project list --repo X` no existe → usar `--owner OWNER`.
> El proyecto puede ser del **owner del repo**, no del usuario autenticado.

```bash
# 2. Listar items del proyecto con su status (Done/Backlog/Ready/In Progress...)
gh project item-list <PROJECT_NUMBER> --owner OWNER --limit 100 --format json \
  | python3 -c "
import sys, json
d = json.load(sys.stdin)
items = d.get('items', [])
print('total items:', len(items))
for i in items:
    c = i.get('content', {})
    print(c.get('number'), '|', c.get('title', '')[:60], '|', i.get('status', '?'))
"
```

Alternativa sin python3 (más verbosa): parsear con `jq`:
```bash
gh project item-list <PROJECT_NUMBER> --owner OWNER --limit 100 --format json \
  --jq '.items[] | "\(.content.number) | \(.status) | \(.title)"'
```

Cada item suele traer además `priority` (P1/P2/...), `size`, `iteration`
(título + fechas) y `assignees` — útiles para el informe.

### Tarea 7 — Consultar milestones activos

```bash
gh api 'repos/OWNER/REPO/milestones?state=open&per_page=20' \
  --jq '.[] | "\(.title) | open: \(.open_issues) closed: \(.closed_issues)\n\(.description)"'
```

> ⚠️ Pitfall: `gh milestone list` **no existe** como subcomando. Y `gh api
> -f state=open` convierte la petición en **POST** (falla con 422 "title
> wasn't supplied"). Los parámetros deben ir en la **query string de la URL**.

### Tarea 8 — Issues por milestone

```bash
gh issue list --repo OWNER/REPO --state open --limit 100 \
  --json number,title,milestone \
  --template '{{range .}}{{if .milestone}}{{.number}} | {{.milestone.title}} | {{.title}}{{end}}{{end}}'
```

Sirve para agrupar el backlog por milestone (p. ej. "systemd service —
Target: next release").

## 🧠 Tarea 9 — Sintetizar el informe

Con los datos de las tareas 1-8, producir un informe estructurado:

1. **Panorama general** (tabla): issues abiertas, cerradas, PRs abiertos,
   items del board (Done / Backlog / Ready / In Progress), milestones activos.
2. **Milestones activos**: lista de issues de cada milestone (con su estado
   del board y prioridad), señalando si el milestone dice "Target: next
   release" u otro objetivo.
3. **Issues por estado del board**:
   - 🟡 **Ready** = listas para empezar (candidatas inmediatas).
   - ⏳ **In Progress** = en curso (revisar si hay PR asociado).
   - ⚪ **Backlog** = pendientes sin empezar.
4. **Agrupación por categoría** (labels): `bug` (P1 primero), `enhancement`,
   `code-refactor` (marcar `good first issue`), `documentation`, `test`.
5. **Siguientes candidatas**: los items en **Ready** y las issues P1, y
   si existe milestone con objetivo de release, las issues de ese milestone.
   Si hay una rama `issue-N-*` sin PR (Tarea 5b), la acción inmediata es
   abrir ese PR antes de empezar otra issue.
6. Si hay PRs abiertos: incluir su estado de checks (Tarea 5b) y si están
   listos para merge.
7. Cerrar con un resumen de 1-2 líneas y ofrecer implementar la siguiente.

## 🔁 Frecuencia / actualización

- El skill es una **fotografía del flujo**, no del estado: el estado cambia en
  GitHub. Cada revisión vuelve a ejecutar las tareas 1-8.
- Si el flujo cambia (nuevo board, campos nuevos del project, cambios de gh
  CLI), actualiza este skill.
- Los directorios `.agents/skills/` y `.claude/skills/` están gitignored
  (tooling personal): este skill **no** se commitea ni necesita issue.

## 🔗 Referencias

- Skill `gh-issue-create`: crear/editar issues sin romper el Markdown.
- Skill `onecloudriver-contributing`: convenciones (issue obligatoria,
  ramas, commits, PRs con `Closes #N`, emoji rule).
- Skill `onecloudriver-container-testing`: prueba del `.deb`/`.rpm` en
  contenedor (imagen correcta, `path-exclude` de las slim, quirks del snap
  Docker, artefactos stale, verificación post-instalación).
- Skill `onecloudriver-rpm-testing`: prueba específica del `.rpm` en Fedora
  (`tsflags=nodocs`, patrón `./` de cpio, `rpm -ivh` vs `dnf`).
- `CONTRIBUTING.md` (raíz): workflow completo del repo.
