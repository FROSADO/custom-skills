---
name: onecloudriver-performance-testing
description: "Proceso reproducible de test de rendimiento de onecloudriver usando los scripts de bench/ (run_fuse.sh, seed_data.sh, fuse_bench.py, fuse_report.py, gen_perf_snapshot.sh): dos baterías (binaria local y FUSE de caché), batería de presión de tamaño (issue #66), snapshot de rendimiento por versión (cobertura + benchmarks Go) para comparar versiones futuras, y los pitfalls reales (daemon /dev/fuse, drenaje del dataset, benchtime=200x, red Graph dominante). Usa SIEMPRE que se pida medir rendimiento/benchmark, comparar versiones, o verificar una mejora o regresión de rendimiento del binario o de la caché."
user-invocable: true
---

# onecloudriver — Test de rendimiento (bench reproducible)

> Verificado empíricamente el 2026-08-30 con la issue #66 (sweep TTL por buckets
> + min-heap de tamaño). Toda la maquinaria vive en `bench/`; solo **compila,
> monta, ejecuta y mide** — no modifica código fuente.

## Panorama de los scripts (todo en `bench/`)

| Script | Rol |
|---|---|
| `run_fuse.sh` | Orquestador de la batería **FUSE de caché**: `baseline\|current\|compare\|pressure\|report`. Pasa `--cache-max-entries`, `--press-iters`, etc. |
| `fuse_bench.py` | Monta el binario bajo prueba con `--cache-dir` aislado (forzando desmontaje previo) y recolecta por iteración wall-time + CPU/RSS/I/O del daemon (`/proc/<pid>/{stat,status,io}`). Soporta `--only` (subconjunto), `--press-iters`, `--cache-max-entries`. |
| `seed_data.sh` | (Re)construye y **verifica** el dataset determinista `QA-Bench` en la cuenta de prueba `paveryutu72@hotmail.com` (subidas drenadas + verificación con montaje fresco). |
| `fuse_report.py` | Estadística robusta (recorte 1%/5%, mediana/p95/p99/σ) + informe → `docs/PERFORMANCE_REPORT.md`. Añade la sección de presión si existen `results/*-pressure.json`. |
| `run_benchmark.sh` + `lib_report.py` | Batería **binaria local** (arranque/help/cuenta/completions, CPU/RSS). Representa la comparación sin red. |
| `gen_perf_snapshot.sh` | Genera el **snapshot versionado por versión** de cobertura (`coverage-<v>.out`) y benchmarks Go (`benchmark-<v>.txt`) de `internal/fs` en `bench/perf/`. |

`bench/Makefile`: targets `bins`, `run`, `compare`, `fuse-*`, y `perf-snapshot`.

## Reproducción completa

```bash
cd bench
make bins                 # build baseline v0.1.4 + current en bench/bin
./seed_data.sh            # dataset determinista y verificado (subidas drenadas)
./run_fuse.sh compare     # baseline + current (100 iter) + informe

# solo la batería de PRESIÓN de tamaño (issue #66):
CACHE_MAX_ENTRIES=10 PRESS_ITERS=40 ./run_fuse.sh pressure

# snapshot de rendimiento por versión (para release):
make perf-snapshot
# o manual:
#   bench/gen_perf_snapshot.sh v0.1.4 /tmp/ocr-v014          # baseline (worktree del tag)
#   bench/gen_perf_snapshot.sh 0.1.4-24-ge0678e5             # HEAD actual
```

## Comparar versiones (snapshots en `bench/perf/`)

Cada fichero está etiquetado por versión (`coverage-<v>.out`,
`benchmark-<v>.txt`). Para comparar una versión nueva contra la anterior:

```bash
# cobertura: statements totales por versión
go tool cover -func=bench/perf/coverage-<v-new>.out | tail -1
go tool cover -func=bench/perf/coverage-<v-old>.out | tail -1

# benchmarks solapados (ns/op directo entre versiones)
grep -E "^(BenchmarkSerializeAll|BenchmarkSerializeDirty)" bench/perf/benchmark-*.txt

# benchmarks de evicción #66 (solo existen desde la implementación)
grep -E "^(BenchmarkTTLSweep|BenchmarkSizeEviction|BenchmarkFullSweep)" bench/perf/benchmark-*.txt
```

Umbral (spec QA): **MEJORA NOTABLE ≥10 %**, **MEJORA ACEPTABLE ≥5 %**,
**NEUTRO <5 %**, **DEGRADACIÓN** solo con mediana Y p95 peores ≥5 %,
**NO CONCLUYENTE** si la varianza impide decidir. `delta = (base_med - cur_med)/base_med*100` (menos es mejor); el análisis lo hace `fuse_report.py` (nunca estimación mental).

En release (ver skill `onecloudriver-contributing` → «Release: snapshot de rendimiento» y `CONTRIBUTING.md` → Releasing): generar el snapshot de la nueva versión y si un benchmark clave degrada >10 % vs la anterior, justificarlo.

## ⚠️ Pitfalls reales (críticos, verificados)

1. **Detección del daemon**: el daemon medible es el proceso que **mantiene
   `/dev/fuse` abierto Y cuyo cmdline referencia el mountpoint de prueba**. Un
   match por cmdline solo coge también al propio `fuse_bench.py` (sus args
   llevan `--mount`), y un match por `/dev/fuse` solo puede coger el montaje de
   otra cuenta (p. ej. la principal). Usar `find_daemon_pid(mp)` (filtra por
   holder de /dev/fuse + mountpoint).
2. **Forzar desmontaje antes de medir**: `fuse_bench.py` SIEMPRE desmonta
   cualquier montaje existente (incluso un `rawBridge` zombie de un daemon
   muerto) antes de remontar con `--cache-dir` aislado. Reutilizar una instancia
   viva da una caché caliente y **invalida `cold_read`**.
3. **Drenaje del dataset**: tras sembrar `QA-Bench`, las subidas de contenido
   son asíncronas. Si matas el daemon antes de drenar, el dataset queda **incompleto**
   (le faltan archivos y `cold_read` da ENOENT/`No existe`). `seed_data.sh` hace
   3 pases de `sync` + desmontaje elegante + **verificación con montaje fresco**
   (100/100 coldfiles, 100/100 metadir).
4. **`ls` glob = listado incremental parcial**: contar `ls -1 .../coldfile_*` a
   la primera es poco fiable; verificar por `stat -c '%s' <ruta exacta>` de cada
   fichero.
5. **Red Graph domina**: cada op de montaje FUSE cuesta ~0.5-6 s (mkdir síncrono
   ~1.3 s, ls fresco ~6 s). El **wall-time NO es la señal** para micro-optimizaciones
   de la `InodeCache` (µs); medir la **CPU/RSS globales del daemon** (muestra
   antes/después de TODO el churn, que captura el sweep en background). Deltas de
   CPU < 100 ms = suelo de ruido del sampler (ticks de 10 ms) → NEUTRO.
6. **`-benchtime` acotado (200x) obligatorio** en `gen_perf_snapshot.sh`: con
   benchtime=1s, `BenchmarkSizeEviction_50k` crece el heap sin límite (la iteración
   0 evicta y baja `cachedFolders`, dejando de evictar pero empujando entradas)
   y se vuelve GC-bound (cuelga > 550 s). Con 200x termina en segundos y los ns/op
   son comparables entre versiones.
7. **Limpieza de presión**: nunca `rm -rf` de N carpetas vía FUSE (N borrados Graph
   → timeout). Usar dir único por run (`press_<pid>`) y borrarlo con el CLI
   `onecloudriver rm --path ... -f` (un solo request, independiente del montaje).
8. **No paralelizar unit + integration FUSE** (montajes huérfanos, puertos). El job
   de cobertura corre `-tags integration` (con Setup FUSE en host), no en container.
9. **Restauración de producción**: el benchmark desmonta el montaje de la cuenta de
   prueba; al terminar restaurar `paveryutu72` y comprobar la cuenta principal
   (`mounts` vs `rawBridge`). El `device` del mount es `rawBridge`, no "onecloud"
   (un `grep -i onecloud /proc/mounts` NO matchea).

## Qué mide cada batería (#66)

- Base (`cold_read`, `warm_read`, `write_readback`, `metadata`, `mixed`): respuesta
  del usuario, CPU/RSS/I/O del daemon. NEUTRO a escala normal (∼200 entradas, sin
  expulsión forzada).
- `pressure_evict` (`--cache-max-entries` bajo + churn): fuerza la **expulsión por
  tamaño** (viejo: scan + sort all; nuevo: min-heap persistente). CPU/RSS globales.
- La demostración rigurosa del win de #66 son los **benchmarks Go in-process**
  (`internal/fs/cache_bench_test.go`, 50k inodes): sweep buckets ~0.36 ms vs full
  scan ~9.3 ms por tick; heap de tamaño ~66 ns/op. El FUSE end-to-end no puede
  aislarlos (red + escala).

## Referencias

- `docs/BENCHMARKS.md` — documentación completa de las baterías y reglas.
- `docs/PERFORMANCE_REPORT.md` — informe generado (lista para GitHub).
- `bench/perf/README.md` — formato y comparación de snapshots por versión.
- Skill `onecloudriver-coverage` — entender statements vs líneas de cobertura.