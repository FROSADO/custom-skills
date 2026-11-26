---
name: onecloudriver-pr-validation
description: "Flujo probado para validar y aterrizar un cambio de onecloudriver de principio a fin: comprobar que el código cumple la issue, escribir tests de regresión que FALLEN con el código pre-fix, añadir integración FUSE hermética con mock (sin cuentas reales), pasar la verificación local, publicar el PR con Closes #N, dejar los 5 checks requeridos en verde y comentar la issue. Incluye los pitfalls reales de CI (unparam en fetchers de test, govulncheck atado a la toolchain de go.mod, type assertions de la config de seguridad, --new-from-rev en PRs) y del sandbox DSH (/dev/fuse oculto, GOCACHE/GOMODCACHE de solo lectura, logs de GitHub con secuencias de escape). Usa SIEMPRE que vayas a validar/entregar un fix o PR de onecloudriver, cuando Lint o Security Audit estén rojos, o al preparar tests de regresión FUSE."
user-invocable: true
---

# onecloudriver — Validar y aterrizar un fix/PR hasta CI verde

> Destilado de #153 (singleflight por carpeta), PR #156 y #157 (bump de
> toolchain por CVEs de stdlib). Añade la verificación real y los fallos de CI
> que no cubre `CONTRIBUTING.md`.

## Cuándo usarlo

- Decidir si un fix/PR cumple de verdad su issue antes de publicarlo.
- Añadir cobertura de regresión (unitaria y/o FUSE) para caché, concurrencia,
  listados o rendimiento.
- `Lint` o `Security Audit` rojos y el log no es obvio.
- Publicar/cerrar el trabajo: PR, comentario de issue, checks, merge.

## Reglas duras

1. **Sin issue no hay cambio.** Si no existe, créala antes (inglés,
   `Problem`/`Goal`/`Proposed changes`/`Files involved`, label) con
   `gh-issue-create` y `--body-file`.
2. **Tests herméticos, sin cuentas reales.** Unitarios e integración usan un
   `httptest` local que simula Graph. Nunca uses una cuenta real en tests
   automatizados ni publiques cuenta/correo en issues, PRs o commits.
3. **Todo lo que va a GitHub, en inglés.**
4. **No mergees sin instrucción explícita.** Deja el PR listo
   (`mergeState=CLEAN`) y di cómo mergearlo.
5. **No toques cambios locales ajenos** (`.gitignore`, `onedriver_test/`,
   worktrees). Si el usuario dice "ignora los cambios en local", déjalos
   intactos.

## Fase 0 — Contexto

```bash
git status --short --branch
git log --oneline origin/main..HEAD
gh issue view <N> --json title,body,state,labels
git diff --stat origin/main...HEAD
bash scripts/setup-fuse.sh    # ¿hay entorno FUSE?
```

Comprueba el `go` directive de `go.mod` y si `origin/main` ya tiene un check
rojo preexistente (`gh run list --branch main --workflow CI --limit 1`).

## Fase 1 — ¿El código cumple la issue?

Contrasta cada criterio del ticket con el diff; no te fíes del mensaje del
commit.

| Criterio | Comprobación |
|---|---|
| Comportamiento pedido | ¿Ruta completa (helper + caller)? |
| Casos límite | Cancelación, error, caché fría/caliente, concurrencia |
| Tests exigidos | ¿Existen y fallan pre-fix? ¿Se borró cobertura previa? |
| Restricciones | `gofmt`, type assertions comma-ok, comentarios |

Señales de fix incompleto vistas en #153: `singleflight.Do` compartía el `ctx`
del primer llamador, faltaba re-check dentro del grupo, faltaba el guard de
evicción in-flight y el test nuevo había reemplazado al existente.

## Fase 2 — Tests de regresión (imprescindible)

Regla: **el test debe fallar con el código pre-fix**. Recetas en
[`references/test-recipes.md`](references/test-recipes.md).

1. **Unitario en la capa compartida** (p. ej. `InodeCache.getChildren`):
   N llamadas concurrentes → 1 fetch; todas reciben el resultado; una llamada
   posterior es cache hit.
2. **A nivel de operación** (`lookupChild`, `readdirChildren`) para cubrir el
   camino real sin bridge FUSE.
3. **Integración FUSE** (`mountTestFS` + mock paginado): `os.ReadDir` + un
   `os.Stat` por entrada, concurrentes, en frío; debe haber **un solo listado
   paginado** (2 peticiones). `ls -la` solo no basta: READDIRPLUS puede servir
   los `stat` desde atributos.
4. **Proof pre-fix**: worktree en `origin/main`, copia los tests, confirma el
   FAIL esperado; luego `git worktree remove --force` y `git worktree prune`.

## Fase 3 — Verificación local

```bash
go build ./... && go vet ./...
gofmt -l internal/fs/                       # debe estar vacío
go test -race ./internal/fs/ -count=1
go test -race ./internal/fs/ -run '<tests nuevos>' -count=25
go test -race ./internal/auth/... ./internal/control/... ./internal/graph/... -short
go test -tags=integration -race -run 'TestIntegration_<nuevo>' ./internal/fs/ -count=3
```

- **Nunca** unit e integration en paralelo.
- Checks de CI: `Build`, `Tests (unit + race)`, `Tests (integration FUSE)`,
  `Lint`, `Security Audit`.

### Sandbox DSH

- `/dev/fuse` no está en el `bwrap`: usa
  `sandbox_permissions: "danger-full-access"` (aprobación) para tests FUSE y
  para ver servicios/mounts del host.
- `GOCACHE`/`GOMODCACHE` de `$HOME` pueden ser de solo lectura: usa
  `$PWD/.dsh/...`; para instalar herramientas ad-hoc añade `GOSUMDB=off`.
- Logs de un job en curso:
  `gh api repos/<owner>/<repo>/actions/jobs/<id>/logs --allow-escape-sequences`.

## Fase 4 — CI: fallos ya vistos

Detalle y firmas en [`references/ci-failures.md`](references/ci-failures.md).

| Síntoma | Causa / arreglo |
|---|---|
| `unparam`: `result 1 (error) is always nil` | Fetcher de test siempre nil: nombra `ctx` y devuelve `ctx.Err()` si no es nil. |
| `govulncheck`: CVEs de `net/http@go1.26.7` | CVEs de **stdlib** atadas al `go` directive; suele ser preexistente. Crea issue, sube el patch (`go 1.26.11`) y referénciala en el PR. |
| Type assertion sin chequear | `.golangci-security.yml` activa `check-type-assertions`; usa `v, ok := x.(T)`. |
| `gofmt`/`goimports` | `gofmt -w` y ordena imports. |
| `--new-from-rev=HEAD~1` | En el checkout de PR, `HEAD~1` es `main`: todos los cambios de la rama cuentan. |
| `golangci-lint` local no carga el módulo | Binario viejo; no es fallo del código. Valida con `gofmt`, `go vet` y `unparam` standalone; CI usa `@latest`. |

## Fase 5 — Publicar, comentar y aterrizar

1. `git push -u origin HEAD`.
2. PR con `.github/PULL_REQUEST_TEMPLATE.md` y **`Closes #N`** (y `Closes #M`
   si incluye un prerrequisito). Usa `--body-file`, nunca `--body` inline.
3. Comentario en la issue: cambios + verificación, en inglés y sin cuentas
   reales. Indica qué tests fallan pre-fix y cuáles pasan.
4. Poll:
   ```bash
   gh pr checks <PR> --json name,state
   gh pr view <PR> --json mergeable,mergeStateStatus,url
   ```
5. Con los 5 verdes: actualiza el checklist del PR y, si procede, comenta el
   estado final de CI. `mergeState=CLEAN` = listo.
6. Tras el merge (si lo piden): `git switch main`,
   `git merge --ff-only origin/main`, `git push origin --delete <rama>`,
   `git branch -D <rama>` (el squash no la deja como ancestro),
   `git fetch --prune`, `git remote set-head origin -a`.

## Referencias

- [`references/test-recipes.md`](references/test-recipes.md) — unit/FUSE,
  proof pre-fix y A/B manual aislado.
- [`references/ci-failures.md`](references/ci-failures.md) — firmas, logs y
  arreglos de Lint/Security.
- Skills: `onecloudriver-contributing`, `gh-issue-create`,
  `onecloudriver-listing-hang-debug`, `onecloudriver-performance-testing`.
