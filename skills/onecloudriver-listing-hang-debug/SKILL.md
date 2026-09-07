---
name: onecloudriver-listing-hang-debug
description: "Diagnóstico y arreglo de 'una carpeta no carga / el listado tarda o se cuelga' en el mount FUSE de onecloudriver. Divide el problema por capas (fetch Graph paginado vs Readdir bloqueante todo-o-nada vs Lookup por nombre = listado completo vs evicción de caché por tamaño), reconoce la firma de 'eviction thrash' (stat ~= duración de un refetch completo, nunca cache hit, incluso repitiendo el mismo fichero), revisa que la config persistida de la cuenta no envenene el mount (p. ej. cacheMaxEntries pequeño), y reproduce en un test unitario de regresión que FALLE con el código pre-fix. Incluye el método A/B contra la cuenta real (snapshot del inodes.db, montaje temporal con el valor buggy) y las lecciones de go-fuse (DirStream progresivo, readdirplus hace un Lookup por entrada). Usa SIEMPRE que se reporte un listado lento/cuelgue, refetch por carpeta en cada operación, o sospecha de evicción por tamaño/TTL de la caché de metadatos."
user-invocable: true
---

# onecloudriver — Carpeta que no carga / listado lento o colgado

> Lecciones destiladas de la sesión del 2026-09-07 (issues #152/#153, PR #154).
> Síntoma real: abrir `QA-Bench` (carpeta de la cuenta de pruebas, ~205 items)
> en Nautilus / `ls -la` se quedaba en "cargando" durante >40 s o minutos.

## Regla de oro: el problema casi nunca es "FUSE" ni "Nautilus"

FUSE **soporta** listado progresivo: en go-fuse v2, `Readdir` devuelve un
`DirStream` que el bridge consume de forma lazy y persistente entre requests
(`dirStreamAsFile.Readdirent`, `fs/dirstream.go`; `readDirMaybeLookup`,
`fs/bridge.go`). `READDIRPLUS` hace **un `Lookup` por entrada** dentro del mismo
bucle (bridge.go). Por tanto el cuello de botella suele estar en el FS:
bloquear el primer `READDIR` hasta tener TODO el listado, y/o en el estado de la
caché de metadatos. Graph solo aporta la latencia base por página (~RTT × nº de
páginas, paginación secuencial con `$skiptoken`).

## Escalera de diagnóstico (empírica, en ~5 minutos)

Ejecutar contra el mount real, cronometrando. El contraste entre operaciones
aísla la capa culpable:

| Operación | Qué ejercita |
|---|---|
| `ls -1 <carpeta>` | Solo `Readdir`/`getdents` (listado completo) |
| `stat <carpeta>/<un fichero>` | Un solo `Lookup` por nombre → en este código = listado completo del padre (`GetChildren`) |
| `ls -la <carpeta>` | readdir + 1 `Lookup`/`stat` por fichero |
| repetir el mismo `stat` | ¿cache hit? si tarda lo mismo cada vez → nunca cachea |

Lectura de resultados:
- `ls -1` lento (segundos/minutos) → fetch Graph del listado completo
  (paginación secuencial) o readdir bloqueante.
- `ls -1` rápido pero `ls -la`/`stat` cuelgan o tardan ~igual que un fetch
  completo **cada vez** → firma de **eviction thrash** (ver abajo).
- Una sola operación lenta y la siguiente instantánea → caché funciona; es
  coste de fetch en frío (esperado).

## Causas raíz y dónde mirar (código, julio 2026)

1. **Readdir todo-o-nada y bloqueante** — `readdirChildren` (internal/fs/fs_ops.go)
   llama a `cache.GetChildren`, que hace el fetch completo y solo después monta
   el `DirStream`. No pinta ni una entrada hasta tener todas las páginas.
2. **`Lookup` por nombre = listado completo del padre** — `lookupChild` →
   `GetChildren` (fs_ops.go). Un `stat` de un fichero re-descarga toda la
   carpeta si no está en caché.
3. **Sin singleflight por carpeta** — N lookups concurrentes = N listados
   completos idénticos → 429 de Graph + reintentos (issue #153).
4. **Evicción por tamaño que expulsa la carpeta en uso** — issue #152:
   `getChildren` solo contaba como acceso el *cache hit*; al poblar desde Graph
   el folder quedaba con `accessCount=0` → `sizeScore=0` → primer candidato del
   min-heap de tamaño (`evictChildrenBySizeLimit`, cache.go). Con el cupo lleno
   se evictaba en <1 s la carpeta recién listada → cada operación re-fetch.

### Firma inequívoca de "eviction thrash"

- `stat` del **mismo** fichero tarda ~lo mismo que un fetch completo cada vez
  (p. ej. ~3 s con 2 páginas), nunca milisegundos.
- Log del daemon con ráfagas de errores `Error in Lookup ... context canceled`
  y URLs de children con `$skiptoken` distintas por Lookup (cada Lookup abrió
  su propio fetch paginado).
- `ss -tnp` durante la operación muestra conexiones nuevas constantes a IPs de
  Microsoft (churn de paginación), nunca una respuesta que termine.

## La config persistida de la cuenta puede envenenar el mount

- El mount efectivo se lee de `~/.config/onecloudriver/<cuenta>.json` → `mount` →
  `DefaultMountConfig` (cmd/onecloudriver/mount.go) y **se re-guarda en cada
  arranque**. Un flag `--cache-max-entries` pequeño usado en una sesión de
  benchmark quedó persistido (`cacheMaxEntries: 10`) y deshabilitó la caché de
  metadatos en montajes posteriores.
- Verificar el valor **efectivo** en runtime vía control socket:
  `curl -s --unix-socket ~/.cache/onecloudriver/<cuenta>/control.sock http://localhost/v1/info`
  (campos `config.cacheMaxEntries`, `pid`).
- Regla: los tunables pequeños que rompen la caché (maxEntries) no deberían
  persistir de sesiones puntuales (cf. issue #85 que hizo `--cache-dir`
  session-only). Subir el valor o borrar el campo del JSON revierte el síntoma,
  pero la garantía de fondo es el fix idle-aware de #152.

## El fix correcto (issue #152) en una frase

La evicción por capacidad debe ser **idle-aware** y la población debe contar
como actividad: (1) `BumpChildrenAccess()` tras poblar en `getChildren`;
(2) solo se evicta una carpeta que lleve `sizeEvictIdleGrace` (5 s) sin
actividad (`childrenLastAccess`); (3) si la de menor score está en uso, esa
pasada no evicta nada (degradación suave, reintenta al siguiente tick). Bajo el
cupo no cambia nada (sigue el TTL).

## Reproducir en un test automatizado (imprescindible)

Un test de regresión debe **fallar con el código pre-fix**:

- Escenario unitario (internal/fs/cache_eviction_test.go):
  `TestInodeCache_GetChildren_PopulationSurvivesSizeEviction` — `maxEntries=1`,
  dos carpetas idle de score alto, luego `GetChildren(X)` (miss) pobla X; un
  `ForceSweep()` NO debe evictar X (pre-fix lo evictaba: score 0, min del heap);
  el siguiente `GetChildren(X)` debe ser cache hit (contador del fetcher = 0).
- Usar reloj inyectable (`fakeClock`, `cache.now`) o envejecer
  `childrenLastAccess` directamente (NUNCA `time.Sleep`) para los tests de
  idle-grace. Las carpetas candidatas deben estar *idle* para ser evictables.
- **Probar que falla en el código viejo** antes de subir:
  `git worktree add -f /tmp/<x> <commit-pre-fix>` y ejecutar ahí el mismo
  escenario (esperar FAIL), o el guard no sirve. Ejemplo real de salida esperada
  en pre-fix: `--- FAIL: ... just-populated folder X evicted by the size sweep`.

## Verificación A/B contra la cuenta real (método)

1. `git worktree add -f /tmp/old <commit>` y compilar binario viejo; `go build`
   del binario nuevo.
2. Parar el servicio de la cuenta, **copiar** `inodes.db` a dos directorios
   (snapshot idéntico con el backlog de carpetas cacheadas), restaurar el
   servicio.
3. Montar cada binario en un mountpoint temporal con el **mismo valor buggy**
   (`--cache-dir <snapshot> --cache-max-entries 10 --pre-warm-depth 0`).
4. Secuencia cronometrada: `ls -1` → `stat` xN → `ls -la`. Pre-fix: stat ~3 s
   y `ls -la` cuelga; post-fix: stat ~ms y `ls -la` instantáneo.
5. **Limpiar**: desmontar, `git worktree remove --force`, borrar snapshots y
   binarios, y **restaurar la config de la cuenta** (`mount` la sobrescribe:
   mountpoint temporal, maxEntries, preWarmDepth). No volcar el email de la
   cuenta en issues/PRs.

## Proceso (reglas del repo)

Issue primero (en inglés, `Problem`/`Goal`/`Proposed changes`/`Files involved`
+ label), rama `issue-N-slug` desde `main`, commit Conventional Commits, PR con
`Closes #N` y plantilla `.github/PULL_REQUEST_TEMPLATE.md`. No commitear sin
issue. Para crear issues usa el skill `gh-issue-create` (nunca `--body` con
heredoc; usar `--body-file`).

## Enlaces

- Issue #152 (fix evicción idle-aware), #153 (singleflight por carpeta, el
  amplificador), #66 (diseño TTL/heap de evicción).
- Código: internal/fs/cache.go (`getChildren`, `sizeScore`, `sizeEvictable`,
  `popEvictableCandidate`, `evictChildrenBySizeLimit`), internal/fs/fs_ops.go
  (`readdirChildren`, `lookupChild`), internal/graph/children.go (paginación).
