---
name: onecloudriver-personal-data-hygiene
description: "Flujo probado para sacar datos personales (cuenta de OneDrive, emails, rutas $HOME) de los scripts y artefactos versionados de onecloudriver y evitar que vuelvan: resolución obligatoria de la cuenta en tiempo de ejecución (env → prompt en TTY → error), saneado del GENERADOR y no solo del fichero generado, ignorar las muestras crudas específicas de la máquina, barrido repo-wide con git grep (docs, planes, fixtures Go, carpetas sin trackear) y recetas de verificación (bash -n, py_compile, setsid </dev/null, script -qec para el prompt, binario stub para comprobar el argv). Incluye el staging selectivo de un hunk propio en .gitignore sin arrastrar cambios ajenos. Usa SIEMPRE que un script, plantilla o documento incluya una cuenta, un email o una ruta personal, cuando haya que añadir configuración obligatoria a un runner, o cuando un artefacto generado pueda re-publicar datos de la máquina."
user-invocable: true
---

# onecloudriver — Sacar datos personales del repo y que no vuelvan

> Destilado de #161 / PR #162 (`bench/` llevaba una cuenta real de OneDrive
> como default y los JSON crudos del benchmark la re-publicaban en cada
> ejecución).

## Cuándo usarlo

- Un script, plantilla, doc o fixture contiene una cuenta real, un email o una
  ruta de `/home/<usuario>`.
- Hay que añadir a un runner una configuración que **no puede** vivir en el
  repo (cuenta de prueba, token, endpoint privado).
- Un artefacto generado (informe, JSON crudo, log) se commitea y arrastra datos
  de la máquina.
- Repaso preventivo antes de abrir un PR de scripts/docs.

## Reglas duras

1. **Sin default.** Si el dato no puede versionarse, no hay fallback: o lo pasa
   el que ejecuta, o se pregunta, o el script falla. Un default con una cuenta
   real es exactamente el bug.
2. **Sanea el generador, no el fichero generado.** Editar a mano
   `docs/PERFORMANCE_REPORT.md` no sirve si `fuse_report.py` lo reescribe con la
   cuenta: cambia la plantilla (`FUNC_EVIDENCE`, líneas del informe) para que la
   regeneración sea segura por construcción.
3. **Los artefactos específicos de la máquina no se versionan.** Muestras crudas
   de benchmark, logs y caches → `.gitignore` + `git rm --cached`. Lo versionado
   es el entregable derivado y saneado (el informe), no el volcado.
4. **El barrido es repo-wide, no "solo la carpeta del script".** En #161 la
   cuenta estaba además en `docs/MANUAL.md`, `docs/MANUAL.es.md`,
   `docs/BENCHMARKS.md`, `docs/plans/PLAN_4.md` y un fixture de
   `cmd/onecloudriver/service_install_test.go`.
5. **Sin issue no hay cambio.** Crea la issue antes (inglés,
   `Problem`/`Goal`/`Proposed changes`/`Files involved`, label) con el skill
   `gh-issue-create` y `--body-file`; cierra con `Closes #N` en el PR.

## Patrón: resolución obligatoria en tiempo de ejecución

Orden: **env/flag → prompt (si hay TTY) → error accionable** (exit 2). Nunca
`${VAR:-cuenta@real}`.

Helper bash compartido (`bench/lib_account.sh`), reutilizado por
`run_fuse.sh` y `seed_data.sh` con `. "$SCRIPT_DIR/lib_account.sh"`:

```bash
ocr_require_account() {
    local bin="$1"
    if [ -n "${ACCOUNT:-}" ]; then printf '%s\n' "$ACCOUNT"; return 0; fi
    if [ -t 0 ]; then
        # el prompt y la lista van a stderr: stdout queda limpio para $(...)
        ...
        read -r -p "Test account [1-N or address]: " typed || typed=""
        ...
    fi
    cat >&2 <<'EOF'
ERROR: no test account given for the benchmark.
    ACCOUNT=user@example.com ./run_fuse.sh compare
EOF
    return 1
}
```

Claves del helper:

- `read -p` y los mensajes a **stderr**; la función imprime la cuenta por
  stdout, así `ACCOUNT="$(ocr_require_account "$BIN")"` no se contamina.
- `account list` imprime `Configured accounts:` y luego `  - <cuenta>`; parsea
  solo `^[[:space:]]*-[[:space:]]+(.+)$` (el encabezado está i18n-izado).
- Resolución **perezosa** por subcomando: el modo `report` (que solo re-renderiza
  JSON) no debe exigir credenciales. En `run_fuse.sh`:

  ```bash
  require_account() {
      if [ -z "$ACCOUNT" ]; then ACCOUNT="$(ocr_require_account "$BIN_CURRENT")" || exit 2; fi
      MOUNTPOINT="${MOUNTPOINT:-$HOME/OneDrive/$ACCOUNT}"
  }
  case "$1" in baseline|current|compare|pressure) require_account ;; esac
  ```

- Con `set -u`, inicializa `ACCOUNT="${ACCOUNT:-}"` y `MOUNTPOINT="${MOUNTPOINT:-}"`
  antes; el default de `MOUNTPOINT` se aplica después de resolver la cuenta.
- En Python, la flag es **obligatoria** (`required=True`) y se propaga a *todas*
  las invocaciones del binario, no solo al `mount`: en #161 también se colaba en
  el `rm -a` de limpieza del churn de presión.

## Artefactos generados: gitignore + untrack

```bash
# el fichero sigue en disco, deja de versionarse
git rm --cached -q bench/results/baseline.json bench/results/current.json \
    bench/results/baseline-pressure.json bench/results/current-pressure.json \
    bench/results/summary.json
```

```gitignore
# bench/ raw FUSE samples: machine-specific and they embed the real mountpoint
bench/results/*.json
```

Ajusta la doc del directorio: el entregable versionado es
`docs/PERFORMANCE_REPORT.md`; los crudos se regeneran y son locales. Si el
informe regenerado no debe nombrar la cuenta, imprime una etiqueta genérica
("secundaria, indicada vía `ACCOUNT`") y marcadores `<mount>` / `<account>`.

## Staging selectivo en un fichero compartido

`.gitignore` suele tener cambios del usuario sin commitear. Para commitear
**solo tu hunk** sin arrastrar los ajenos (sin `git add -p` interactivo):

```bash
# construir el contenido exacto a indexar a partir de HEAD + tu bloque
python3 - <<'PY'   # escribe /tmp/gi.staged = HEAD:.gitignore + tu regla
...
PY
sha=$(git hash-object -w /tmp/gi.staged)
git update-index --cacheinfo 100644,$sha,.gitignore
git diff --cached .gitignore     # verifica: solo tu hunk
```

Tras el commit, el cambio ajeno reaparece como único diff sin stage. Usa
`git add <rutas>` explícitas, nunca `git add -A`.

## Verificación (recetas reales)

```bash
# 1. no queda el dato en el árbol trackeado
git grep -I -i "<cuenta>"        # 0 resultados; ante la duda, sin -i también

# 2. sintaxis
for f in bench/*.sh; do bash -n "$f"; done
python3 -m py_compile bench/*.py

# 3. camino de error: sin var y sin TTY → exit 2 con uso accionable
setsid ./run_fuse.sh current </dev/null; echo "exit=$?"     # espera 2

# 4. camino interactivo: necesita un pty, `</dev/null` NO vale
printf '2\n' | script -qec 'bash /tmp/t_prompt.sh' /dev/null

# 5. argv real sin montar nada: binario stub que escribe sus args y duerme
timeout 4 python3 bench/fuse_bench.py --binary /tmp/fakebin.sh \
    --account test@example.com --mount /tmp/fakemnt \
    --cache-dir /tmp/fakecache --out /tmp/o.json --log /tmp/o.log
cat /tmp/fakebin.args   # mount <mp> -a test@example.com --cache-dir ... --pre-warm-depth 1

# 6. flag obligatoria
python3 bench/fuse_bench.py --binary /bin/true --mount /x --cache-dir /x --out /o.json
# → error: the following arguments are required: --account

# 7. Go tocado (aunque sea un fixture)
go build ./... && go vet ./cmd/onecloudriver/... && go test ./cmd/onecloudriver/... -short
```

Si `golangci-lint` local falla en ficheros que no has tocado, comprueba que es
preexistente **en un worktree de `main`** antes de atribuírtelo:

```bash
git worktree add -q /tmp/ocr-lint-main main
(cd /tmp/ocr-lint-main && golangci-lint run ./cmd/onecloudriver/...)
git worktree remove --force /tmp/ocr-lint-main
```

(Pitfall real: `golangci-lint v1.64.8` da `undefined: yaml` en
`output_test.go`; la CI instala `@latest` y no falla. No es tu cambio.)

## Pitfalls

- **Regenerar el informe pisa la fecha.** `fuse_report.py` escribe
  `**Fecha:** <hoy>`; si el dato es de otra fecha, restáurala a mano después de
  regenerar o el informe mentirá sobre cuándo se midió.
- **`git grep` no ve lo no trackeado.** En #161 quedaba la cuenta en
  `onedriver_test/` (sin trackear). Revísalo aparte: se filtraría al `git add`.
- **Mirar solo `bench/*.sh` no basta.** Cuenta también en docs, planes
  históricos y fixtures de test; los fixtures con emails inventados
  (`user@example.com`) cumplen igual el test.
- **No cambies el comportamiento del benchmark.** El saneado es de
  configuración y presentación; los valores medidos y el dataset no se tocan.
- **Cierra el ciclo en GitHub.** Rama `issue-N-slug` desde `main`, commit
  Conventional (`chore(bench): ...`), PR con el template y `Closes #N`; el
  merge squash cierra la issue y mueve el item del board.

## Checklist de salida

- [ ] `git grep -I -i "<cuenta>"` sin resultados (incluye docs y fixtures).
- [ ] Ningún `${VAR:-cuenta-real}`; resolución env → prompt → error.
- [ ] El generador del artefacto no imprime el dato; el informe usa etiquetas
      genéricas.
- [ ] Muestras crudas de la máquina en `.gitignore` y fuera del índice; la doc
      dice cuál es el entregable versionado.
- [ ] `bash -n` / `py_compile` / camino de error / camino interactivo / argv
      verificado.
- [ ] Go tocado: `go build` + `go vet` + `go test -short` (y lint comparado con
      `main` si falla).
- [ ] Issue creada, rama `issue-N-slug`, PR con `Closes #N`.
