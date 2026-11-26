# CI de onecloudriver: fallos típicos y arreglos

## Ver los logs de un job (aunque el run siga en curso)

```bash
gh pr checks <PR>                     # nombre, estado y URL del job
gh pr checks <PR> --json name,state   # para polling
gh api repos/<owner>/<repo>/actions/jobs/<job-id>/logs --allow-escape-sequences
```

Sin `--allow-escape-sequences`, `gh api` se niega a imprimir los logs de
GitHub Actions. Para saber qué paso falló:

```bash
gh api repos/<owner>/<repo>/actions/jobs/<job-id> \
  --jq '{name,conclusion,steps:[.steps[]|select(.conclusion!="success")|{name,conclusion}]}'
```

## Checks requeridos por `protect-main`

`Build`, `Tests (unit + race)`, `Tests (integration FUSE)`, `Lint`,
`Security Audit`. `git` squash-merge solo con los 5 verdes y
`mergeState=CLEAN`.

## Lint: `unparam` en fetchers de test

Firma típica:

```text
internal/fs/cache_test.go:185:61: TestX$1 - result 1 (error) is always nil (unparam)
```

Causa: el `ChildrenFetcher` de test devuelve `nil` siempre. Arreglo:

```go
fetch := func(ctx context.Context, _ string) ([]graph.DriveItem, error) {
    // ...
    if err := ctx.Err(); err != nil {
        return nil, err
    }
    return items, nil
}
```

Nombra el primer parámetro y comprueba `ctx.Err()` antes de cada `return`;
así el resultado de error ya no es siempre `nil` y el test gana realismo.

## Lint: otras causas vistas

- `gofmt`/`goimports`: `gofmt -w .` y ordena imports (stdlib, blank line,
  externos). CI lo bloquea.
- `--new-from-rev=HEAD~1`: en el checkout de un PR, `HEAD~1` es `main`; por
  tanto **todos** los cambios de la rama cuentan como nuevos, no solo el
  último commit.
- Type assertions: `.golangci-security.yml` activa
  `errcheck.check-type-assertions: true`. Usa siempre `v, ok := x.(T)`.
- `golangci-lint` local viejo puede fallar con "no go files to analyze" porque
  no soporta el `go` del módulo. No es un fallo del código: valida con
  `gofmt`, `go vet` y `unparam` standalone, y deja que CI use `@latest`.

## Security Audit: `govulncheck` y CVEs de la stdlib

Firma típica:

```text
Vulnerability #1: GO-2026-6859
  Found in: net/http@go1.26.7
  Fixed in: net/http@go1.26.11
...
Your code is affected by 11 vulnerabilities from the Go standard library.
```

- Los CVEs de stdlib dependen de la **toolchain**, no del código del PR. Si
  `origin/main` fija el mismo `go` directive, el fallo es **preexistente**.
- No lo ignores: crea una issue (p. ej. "ci: bump Go toolchain to X"), sube el
  `go` directive de `go.mod` al patch que corrige (`setup-go` lo instala desde
  `go-version-file`) y referencia la issue en el PR (`Closes #157`).
- Las vulnerabilidades "in packages you import / modules you require" que
  `govulncheck` marca como no llamadas no hacen fallar el job; solo las
  alcanzables cuentan.
- Comprueba con `govulncheck` usando la toolchain nueva antes de subir.

## Gosec / Security lint

`make security-audit` local ejecuta `gosec`, `govulncheck` y
`golangci-lint -c .golangci-security.yml`. El CI además hace
`gosec -quiet -severity=high ./...` y el lint de seguridad.

## Sandbox DSH (bwrap)

- `/dev/fuse` está oculto y el PID namespace no ve el host: los tests FUSE y
  los servicios/mounts reales requieren `danger-full-access` (aprobación).
- `GOCACHE`/`GOMODCACHE` de `$HOME` pueden ser de solo lectura:
  ```bash
  export GOCACHE=$PWD/.dsh/gocache
  export GOMODCACHE=$PWD/.dsh/gomodcache
  export GOSUMDB=off   # si el sumdb también es de solo lectura
  ```
- Un `git fetch` puntual puede fallar por SSH; reintenta antes de asumir que
  el remoto está roto (`git ls-remote` sirve de control).

## Comandos de verificación equivalentes a CI

```bash
go build ./... && go vet ./... && gofmt -l internal/fs/
go test -race ./internal/fs/ -count=1
go test -race ./internal/auth/... ./internal/control/... ./internal/graph/... -short
go test -tags=integration -race ./internal/fs/ -count=1
make lint-all   # si la versión local de golangci-lint soporta el go del módulo
make security-audit
```
