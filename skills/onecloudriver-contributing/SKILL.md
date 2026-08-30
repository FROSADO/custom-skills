---
name: onecloudriver-contributing
description: "Convenciones de contribución del repo onecloudriver (definidas en CONTRIBUTING.md, raíz del repo): ramas issue-N-slug, commits Conventional Commits, PRs con 'Closes #N', regla de que NO se puede hacer ningún cambio sin una issue previa, y uso obligatorio del paquete internal/printer para símbolos de salida (nunca emojis literales en código Go). Usa SIEMPRE que vayas a crear un commit, una rama o un PR, a modificar código, o a escribir salida por consola/logs de este repo."
user-invocable: true
---

# onecloudriver — Convenciones de contribución

> Fuente de verdad: `CONTRIBUTING.md` (raíz del repo).
> Si `CONTRIBUTING.md` cambia, actualiza este skill para mantenerlo en sincronía.

## 🌐 Idioma

Toda la salida publicada en GitHub (issues, PRs, comentarios, mensajes de commit,
descripciones de release) debe estar en **inglés**. La documentación en español
vive en `docs/` (p. ej. `docs/MANUAL.es.md`).

## ⚠️ Regla absoluta: sin issue no hay cambio

**No se puede hacer ningún cambio (commit, rama o PR) sin una issue previa que
describa el motivo del cambio.**

Flujo obligatorio:

1. Si el cambio que vas a hacer **no tiene issue**, crea la issue **PRIMERO**
   (en inglés, con secciones `Problem` / `Goal` / `Proposed changes` /
   `Files involved`, y un label: `bug`, `enhancement`, `documentation`,
   `code-refactor`, ...). Usa el skill `gh-issue-create` (método `--body-file`).
2. Solo después crea la rama, implementa el cambio y abre el PR.

La issue es el único registro del *por qué*. Un commit o PR sin issue es un
error de proceso y debe corregirse antes de continuar.

## 🌿 Ramas

Una rama por issue, creada **siempre desde `main`**:

```
issue-<N>-<short-slug>
```

Ejemplo: `issue-3-extract-account-helper`.

## 💬 Mensajes de commit

Formato [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>(<optional scope>): <short summary>
```

| Tipo | Uso |
|---|---|
| `feat` | Nueva feature o comportamiento |
| `fix` | Bug fix |
| `docs` | Solo documentación |
| `refactor` | Cambio de código sin cambio de comportamiento |
| `test` | Añadir/mejorar tests |
| `perf` | Mejora de rendimiento |
| `ci` | Config de CI/build |

Ejemplos reales del historial:

```
fix(test): skip TestGetAuthCodeLocalServer_CannotBind in CI
test(graph): add 15 edge-case tests to push graph coverage to 91.0%
docs: align offline documentation with the real behavior
```

El summary va **en inglés** y en imperativo.

## 🖥️ Regla de emojis en la salida

**NUNCA uses emojis literales en código Go** (ni en `fmt.Printf`, ni en
`log.Printf`, ni en strings). Desde la issue #7 (PR #25), toda la salida de
consola/logs debe usar el paquete `internal/printer`, que elige el símbolo
según el entorno (emoji si stdout es un terminal, fallback ASCII si la salida
se redirige, se pipea, va a un journald, o a un terminal no-unicode):

| Símbolo | Emoji (TTY) | ASCII (non-TTY) |
|---|---|---|
| `printer.Rocket` | 🚀 | `[*]` |
| `printer.Folder` | 📁 | `[D]` |
| `printer.Clock` | ⏱️ | `[T]` |
| `printer.Refresh` | 🔄 | `[R]` |
| `printer.Disk` | 💾 | `[S]` |
| `printer.Unplug` | 🔌 | `[-]` |
| `printer.Success` | ✅ | `OK` |
| `printer.Warning` | ⚠️ | `WARN` |
| `printer.Info` | ℹ️ | `INFO` |
| `printer.Error` | ❌ | `ERR` |
| `printer.Stop` | 🛑 | `[!]` |
| `printer.Clipboard` | 📋 | `[i]` |
| `printer.Globe` | 🌐 | `[web]` |
| `printer.Hourglass` | ⏳ | `[wait]` |

```go
// ❌ Incorrecto — emoji literal
fmt.Println("✅ Service installed")
log.Printf("⚠️ Could not connect")

// ✅ Correcto — símbolo del printer
fmt.Println(printer.Success, "Service installed")
log.Printf("%s Could not connect", printer.Warning)
```

- Si necesitas un símbolo nuevo, añádelo a `internal/printer/printer.go` (con
  su pareja emoji/ASCII) en lugar de escribir el emoji en el llamador.
- Los emojis en HTML embebido (p. ej. la página de login en
  `internal/auth/flow.go`) sí son literales — es contenido web, no salida de
  terminal.
- Los scripts de shell (`scripts/*.sh`) quedan fuera de esta regla (no usan
  `internal/printer`).

## 🔀 Pull requests

- Abrir desde la rama `issue-N-slug` hacia `main`.
- Usar la plantilla `.github/PULL_REQUEST_TEMPLATE.md` (secciones: `Closes` /
  `Problem` / `Files involved` / `Test plan` / `Checklist`).
- **Siempre** poner `Closes #N` (o `Related to #N`) en el body: es lo que
  cierra el issue y mueve el item del tablero a **Done** al mergear.
- Esperar los **5 checks** del ruleset `protect-main`: `Build`,
  `Tests (unit + race)`, `Tests (integration FUSE)`, `Lint`, `Security Audit`.
- Merge: **squash**, sin review (no requerida actualmente). Strict policy: la
  rama debe estar actualizada con `main` antes del merge.

## 🔧 Verificación local (comandos `make` exactos)

Antes de commitear, ejecutar **en este orden** (ver `Makefile`):

```bash
make build          # compila el binario (go build -o onecloudriver ./cmd/onecloudriver/)
make test-unit      # tests unit/mock con -race (requiere FUSE para la parte de integración)
make lint-all       # golangci-lint run ./... (estilo + bugs + seguridad básica)
make security-audit # gosec + govulncheck + lint security + race → audit-report.txt
```

> ⚠️ **NUNCA** ejecutar unit e integration en paralelo: `make test-unit` primero,
> después `make test-integration` (interfieren: mounts FUSE huérfanos, puertos).

> 🔐 **No omitas `make security-audit`**: es lo que valida el job `Security Audit`
> del CI. `make lint-all` **NO** lanza `gosec` standalone; para el chequeo rápido
> de gosec (equivale a `gosec -quiet -severity=high ./...` del CI):
>
> ```bash
> gosec -quiet -severity=high ./...
> ```
>
> Lección del PR #90 (issue #32): un falso positivo de gosec (p. ej. G115 en
> conversiones de tipos) puede pasar `build`/`test-unit`/`lint-all` y reventar
> en CI. Añade `//#nosec <regla>` con justificación o reestructura el código.
>
> 🚨 El job `Security Audit` del CI también lanza `golangci-lint` con la config
> **de seguridad** (`.golangci-security.yml`), distinta de `.golangci.yml` que usa
> `make lint-all`. Equivalente exacto del CI (solo sobre el diff del último commit):
>
> ```bash
> golangci-lint run --timeout=5m -c .golangci-security.yml --new-from-rev=HEAD~1 ./...
> ```
>
> Lección del PR #93 (issue #64): la config de seguridad activa `errcheck` con
> `check-type-assertions: true`, así que una aserción de tipo de un solo valor
> `m.(*sync.Mutex)` **falla en CI** aunque `make lint-all` pase. Usa siempre la
> forma comma-ok (`mu, _ := m.(*sync.Mutex)`). Antes de pushear, ejecuta el
> comando de arriba (o `make lint-security`) para no llevarte la sorpresa.

Opcionales según el cambio:

```bash
make test-integration   # solo si el cambio toca FUSE (requiere make setup-fuse antes)
make lint-security      # golangci-lint con .golangci-security.yml (si toca seguridad)
make coverage           # informe de cobertura HTML
```

Para un cambio pequeño y localizado (p. ej. un solo fichero), basta con:

```bash
go build ./... && go vet ./<paquete>/... && go test ./<paquete>/... -count=1 -short
gosec -quiet -severity=high ./...
```

> Estos comandos validan localmente lo que luego exige CI; el ruleset
> `protect-main` sigue exigiendo los 5 checks en el PR.

## 📋 Checklist antes de cualquier cambio

- [ ] ¿Existe una issue que describa el motivo del cambio? (si no, crearla antes)
- [ ] ¿Rama `issue-N-slug` creada desde `main`?
- [ ] ¿Verificación local superada? (`make build && make test-unit && make lint-all && make security-audit`)
- [ ] ¿Commit con Conventional Commits, en inglés?
- [ ] ¿PR con `Closes #N` en el body?
- [ ] ¿CI verde (los 5 checks)?

## 🚀 Release: snapshot de rendimiento (obligatorio)

Al publicar una release (`make release` → `scripts/release.sh`), **genera el
snapshot versionado de rendimiento de la nueva versión** y compáralo con la
anterior antes de taggear:

```bash
make perf-snapshot
# genera bench/perf/coverage-<v>.out y bench/perf/benchmark-<v>.txt (HEAD,
# y del tag previo si existe su worktree en /tmp/ocr-v<tag>)
```

- Se commitean en la release (formato y comparación en `bench/perf/README.md`).
- Compara los benchmarks solapados (p. ej. `SerializeAll`/`SerializeDirty`) y
  los de evicción #66 (`TTLSweep*_50k`, `SizeEviction_50k`) contra el snapshot
  de la versión anterior.
- Si un benchmark clave **degrada >10 %** vs la versión anterior, la release
  debe justificarlo explícitamente.
- Cobertura: el % de statements total se obtiene con
  `go tool cover -func=bench/perf/coverage-<v>.out | tail -1` (ver skill
  `onecloudriver-coverage`).

## 🔗 Referencias

- `CONTRIBUTING.md` (raíz): workflow completo, tablero, release, licencia GPLv3.
- Skill `gh-issue-create`: cómo crear/editar issues sin romper el Markdown
  (nunca `--body` con heredocs inline; usar `--body-file`).
- Skill `onecloudriver-cli`: referencia de comandos y flags del binario.
