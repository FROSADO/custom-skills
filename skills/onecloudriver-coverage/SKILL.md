---
name: onecloudriver-coverage
description: "Cómo se calcula y se interpreta la cobertura de tests del proyecto onecloudriver: el comando exacto del job de CI, la diferencia entre statements (go tool cover) y líneas (Coveralls), por qué el % local nunca coincide con el de la CI, qué tests NO aportan cobertura (build tags, t.Skip, subprocesos, benchmarks) y cómo medir el impacto de un cambio. Usa SIEMPRE que se pregunte por cobertura, Coveralls, 'por qué el CI da X% y local Y%', tests que no aportan, o antes de decidir si reactivar/desactivar tests por cobertura."
user-invocable: true
---

# onecloudriver — Cobertura de tests: cómo se calcula y cómo entenderla

> Todo lo verificado empíricamente el 2026-08-15 (issues #72, #78, #80; PRs
> #76, #77, #79). Los números de referencia son de esa fecha y de la máquina
> local del mantenedor; pueden variar, pero **la metodología no cambia**.

## ⚠️ La regla de oro: hay DOS métricas distintas y NO son intercambiables

| Métrica | Quién la calcula | Unidad | Valor de referencia (ago 2026) |
|---|---|---|---|
| **Statements** (bloques) | `go tool cover -func` | bloques cubiertos / bloques totales | ~84.5% en CI |
| **Líneas** | Coveralls (vía goveralls) | líneas con ≥1 bloque cubierto / líneas con bloque | ~75-77% en CI |

- `go tool cover -func=coverage.out | tail -1` → **statements** (el valor que
  imprime el job de CI al final del paso "Generate coverage").
- Coveralls/goveralls → **líneas**. La conversión statements→líneas pierde
  ~7-9 puntos en este repo (Go tiene muchas líneas con varios statements,
  p. ej. `if err != nil { return ..., errno }`).
- **Conclusión**: si `go tool cover` dice 84.5% y Coveralls dice 75.08%,
  NO hay nada roto — es la misma cobertura medida con unidades distintas.
  Verificado: el cálculo de líneas sobre el `coverage.out` de CI da
  **exactamente** 75.082%, el mismo número que muestra Coveralls.

## 🛠️ Script helper: `coverage-check.sh`

El script incluido en este skill (`coverage-check.sh`) encapsula la medición
completa: genera el `coverage.out` simulando CI (`GITHUB_ACTIONS=true`,
`-tags integration`, `-count=1`, `-coverpkg=./internal/...,./cmd/...`) y
reporta AMBAS métricas (statements y líneas). No requiere dependencias fuera
de `go` y `awk`.

```bash
.coverage-check.sh                     # run completo + notas
.coverage-check.sh -q                  # solo totales (statements + líneas)
.coverage-check.sh -z                  # + funciones a 0.0% en internal/fs
.coverage-check.sh -u 50               # + funciones < 50% en internal/fs
.coverage-check.sh -p internal/graph   # filtrar funciones por paquete
.coverage-check.sh -l                  # SIN simular CI (incluye smoke/auth)
.coverage-check.sh -o /tmp/cov.out     # guardar el perfil en otra ruta
```

Flags: `-c/--ci` (defecto), `-l/--local`, `-t/--tags`, `-o/--out`,
`-z/--zeros`, `-u/--under N`, `-p/--pkg`, `-q/--quiet`, `-h/--help`.

## 🔧 Cómo se genera la cobertura (comando exacto del job `coverage` en CI)

```bash
# Job .github/workflows/ci.yml → "Generate coverage (unit + integration FUSE)"
go test -tags integration -coverprofile=coverage.out -covermode=atomic \
  -coverpkg=./internal/...,./cmd/... ./internal/... ./cmd/...
go tool cover -func=coverage.out | tail -1   # → total de statements
```

Detalles que importan:

- `-tags integration` compila e incluye `internal/fs/integration_test.go`
  (tag `//go:build integration`). Sin ese tag, los tests FUSE **ni se
  compilan** y `fuseMkdir`, `fuseCreate`, `Root.Mkdir/Rename/Create`, etc.
  salen a 0.0% (esto era así antes del PR #79; el job de coverage ahora
  incluye un paso "Setup FUSE" idéntico al de `test-integration`, porque el
  job corre en el host del runner, no en un container — FUSE no funciona en
  containers de GitHub Actions).
- `-coverpkg=./internal/...,./cmd/...` mide la cobertura de TODOS los
  paquetes contra TODOS los tests: cada paquete de la lista aparece en
  `coverage.out` aunque ningún test del propio paquete lo toque.
- El job `coverage` corre **sin** `-short` y **sin** `-race`. El job `test`
  corre con `-short -race` y el job `stress` con `-race -count=10` — ninguno
  genera `coverage.out`.
- El upload a Coveralls usa `goveralls -coverprofile=coverage.out` con el
  `GITHUB_TOKEN` (no requiere secrets nuevos).
- El artefacto `coverage` del run se descarga con:
  `gh run download <run-id> -n coverage -D <dir>` (hay que estar dentro del repo).

## 🖥️ Por qué el % local NUNCA coincide con el de CI

Tres diferencias acumuladas (de mayor a menor impacto):

1. **Líneas vs statements** (~7-9 puntos): ya explicado arriba. Para comparar
   peras con peras, convierte el `coverage.out` local a líneas (script al
   final de este skill) antes de comparar con Coveralls.
2. **`GITHUB_ACTIONS=true` en CI**: varios tests se saltan en CI pero corren
   localmente:
   - `cmd/onecloudriver/smoke_test.go` — `TestMain` no compila el binario en
     CI (`binaryPath` vacío → todos los tests smoke hacen `t.Skip`).
   - Históricamente `internal/auth/addaccount_test.go` y `flow_test.go`
     saltaban 6 tests con `os.Getenv("GITHUB_ACTIONS") != ""`; el PR #80
     eliminó ese check (solo quedan los skips por `testing.Short()`), así que
     el job `coverage` (sin `-short`) ahora SÍ los ejecuta.
   - Para simular CI localmente: `GITHUB_ACTIONS=true go test ...`.
3. **`-short`**: el job `test` de CI usa `make test-unit-short` (que pasa
   `-short`) → los tests con `testing.Short()` se saltan. Eso es intencional:
   son los que tardan con `-race` (p. ej. los 6 tests de auth del punto 2).

## 🚫 Tests que NO aportan cobertura (y por qué)

| Categoría | Ejemplos en el repo | Motivo |
|---|---|---|
| Tests con build tag | `internal/fs/integration_test.go` | No se compilan sin `-tags integration`; el job de coverage SOLO los ve desde el PR #79 |
| Tests con `t.Skip` incondicional | `root_test.go`, `root_write_test.go`, `drive_item_node_test.go`, `drive_item_node_write_test.go` (8 skips "Requires mounted FUSE bridge (NewInode)") | Se compilan, arrancan y se saltan al instante → 0% siempre. Son **tests fantasma**: pasan en verde sin validar nada |
| Tests en subprocesos | `crash_sim_test.go` (hijo SIGKILL), `smoke_test.go` (binario compilado) | La cobertura del subproceso muere con él (SIGKILL) o no se agrega al `coverage.out` del padre (proceso separado) |
| Benchmarks | `bench_test.go` | No corren con `go test` (solo con `-bench`) → 0% por diseño |
| Fuzz | `client_fuzz_test.go`, `content_cache_fuzz_test.go` | Solo ejecutan el seed corpus como tests normales → aporte mínimo |

Funciones que quedan a 0.0% tras el PR #79 (y por qué):
- `Mount` (entrypoint CLI, `internal/fs/mount.go`) — requiere cuenta real
  autenticada (healthCheck contra Graph). Solo lo cubrirían los tests
  "reallive" con cuenta OneDrive real.
- `HasPendingUpload` (getter trivial de 5 líneas) — solo falta un test
  unitario de 10 líneas; la interfaz se testea con mock en `delta_test.go`.## 📏 Cómo medir el impacto de un cambio en cobertura (receta verificada)

La forma rápida es el script helper (ver arriba):

```bash
coverage-check.sh -q -o /tmp/cov_new.out        # 2 métricas de una vez
coverage-check.sh -z -o /tmp/cov_new.out        # + funciones a 0%
```

Si prefieres los comandos manuales (equivalente exacto):

```bash
# 1. Generar coverage SIMULANDO CI (importante: GITHUB_ACTIONS=true)
GITHUB_ACTIONS=true go test -count=1 -tags integration \
  -coverprofile=/tmp/cov_new.out -covermode=atomic \
  -coverpkg=./internal/...,./cmd/... ./internal/... ./cmd/...

# 2. Ver total de statements
go tool cover -func=/tmp/cov_new.out | tail -1

# 3. Convertir a líneas (lo que verá Coveralls) — script python:
python3 - <<'EOF'
def lines_coverage(path):
    lines_by_file = {}
    for raw in open(path):
        raw = raw.strip()
        if not raw or raw.startswith('mode:'):
            continue
        loc, _, count = raw.split()
        fname, pos = loc.split(':')
        start_s, end_s = pos.split(',')
        sl = int(start_s.split('.')[0]); el = int(end_s.split('.')[0])
        d = lines_by_file.setdefault(fname, {})
        for ln in range(sl, el+1):
            d[ln] = max(d.get(ln, 0), int(count))
    cov = tot = 0
    for d in lines_by_file.values():
        for c in d.values():
            tot += 1
            if c > 0: cov += 1
    return 100.0*cov/tot, cov, tot
print(f"{lines_coverage('/tmp/cov_new.out')[0]:.3f}%")
EOF

# 4. Para ver funciones concretas a 0% o <50%
go tool cover -func=/tmp/cov_new.out | grep -E 'internal/fs' | awk '$NF=="0.0%"'
```

El formato de `coverage.out` es: `archivo.go:inicioLinea.inicioCol,finalLinea.finalCol numStatements count`.
Ojo: `go tool cover -func` cuenta **bloques** (statements); el script de arriba
cuenta **líneas** (una línea cuenta si ≥1 bloque con count>0 la toca) — es
exactamente lo que goveralls envía a Coveralls. El `coverage-check.sh` hace
esta conversión internamente con `awk` (sin dependencias).

## 🔎 Diagnóstico rápido: "¿por qué Coveralls da X% y yo veo Y%?"

1. ¿El job de coverage incluye `-tags integration`? (sin él, los tests FUSE
   ni se compilan — eran 7 funciones a 0% antes del PR #79).
2. ¿Comparas statements (local) con líneas (Coveralls)? Convierte primero.
3. ¿Corriste con `GITHUB_ACTIONS=true`? Si no, tu ejecución local incluye
   tests que CI salta (smoke, auth sin `-short`).
4. ¿El check `coverage/coveralls` falla por "Coverage decreased (-0.04%)"?
   Es **ruido de medición** (varianza run-to-run): si el PR no toca código de
   producción, la cobertura no puede bajar de verdad. Coveralls marca
   cualquier descenso como fail aunque sea 0.01%. Verificar: `git diff
   origin/main...HEAD --stat` → si solo cambian tests/CI/scripts, el fallo es
   ruido. Re-ejecutar el job suele dejarlo en pass.

## 🧪 Cómo saber si un test concreto se saltó

```bash
GITHUB_ACTIONS=true go test -count=1 -v ./internal/auth/... 2>&1 | grep -cE '^--- SKIP'
# 7 en auth con -short (los 6 reactivados + 1 incondicional de flow_test.go)
# 0 sin -short desde el PR #80
```

## 📚 Referencias del repo (dónde vive todo)

- `Makefile` → targets `coverage` (solo `internal/fs`, sin `-coverpkg`, para
  HTML local), `test-unit-short`, `test-integration-short`, `bench`,
  `crash-sim`.
- `.github/workflows/ci.yml` → jobs `test` (`-short -race`), `test-integration`
  (FUSE en host), `stress` (`-race -count=10` + fuzz 10s), `crash-simulation`,
  `coverage` (genera `coverage.out` + goveralls).
- `.github/workflows/benchmarks.yml` → workflow manual de benchmarks
  (save/compare contra `.bench/baseline.json`, umbral 20% por defecto).
- `scripts/bench_baseline.sh` → `--save` / `--compare` (métrica: ns/op, B/op,
  allocs/op lower-is-better; MB/s higher-is-better).
- Skills relacionados: `onecloudriver-contributing` (reglas de issues/PRs),
  `golang-testing` (técnicas de tests), `onecloudriver-iteration-review`.

## 📌 Hechos verificados (para no re-descubrirlos)

- Baseline local (Ryzen 5 6600H, ago 2026): total repo 84.5% statements con
  `GITHUB_ACTIONS=true -tags integration`; 77.2% líneas (Coveralls).
- Tras el PR #79 (integration en coverage): +0.5 puntos Coveralls
  (74.55% → 75.08%); `fuseMkdir`/`fuseCreate` 0% → 80%; `Root.Mkdir/Rename/
  Create` 0% → 100%.
- Tras el PR #80 (auth reactivado): +2.1 puntos Coveralls (75.08% → 77.19%);
  `getAuthCodeLocalServer` 6% → 92%; auth 63.6% → 83.4% statements.
- El `-covermode=atomic` es obligatorio con `-coverpkg` multi-paquete en Go
  moderno (los contadores atómicos evitan corrupción con tests en paralelo).
- `internal/types` aparece como "[no test files]" en el log de coverage —
  es un paquete de tipos puros, sin statements que medir.
