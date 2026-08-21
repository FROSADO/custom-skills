---
name: onecloudriver-upload-pipeline
description: "Conocimiento acumulado del pipeline de subida/sincronización de onecloudriver (internal/fs + internal/graph): arquitectura del flujo QueueUpload→executeUpload→Graph, la distinción crítica overwrite-by-ID vs create-in-folder (y el bug 404 del #92), la política de conflictos 412 (local wins preservando el remoto como _conflict_<fecha>), el snapshot atómico por-inode y el zero-copy en disco (#64/#69), y cómo probar/provocar estos casos en local (deb, servicios systemd, logs, cache). Incluye los pitfalls reales: no reusar un *os.File entre requests HTTP, os.CreateTemp con dir explícito (nunca /tmp), los gotchas de gosec/errcheck, y el pitfall del heredoc anidado en git commit -m dentro de $(). Usa SIEMPRE que trabajes en internal/fs/upload_manager.go, upload_session.go, content_cache.go, delta.go o internal/graph/upload.go, o que haya que depurar una subida que falla (404, 412, subida vacía, snapshot corrupto)."
user-invocable: true
---

# onecloudriver — Pipeline de subida/sincronización (memoria de sesión)

> Conocimiento acumulado el 2026-08-16/17 trabajando en las issues #32, #16,
> #92, #64, #69 y #10. Foco: `internal/fs` (upload manager, cache, delta) y
> `internal/graph/upload.go`.

## 🗺️ Arquitectura del flujo de subida

```
FUSE write (WriteAt)  →  ContentCache (ficheros en disco)
        │
Flush/Fsync  →  DriveItemNode.Fsync/Flush  →  UploadManager.QueueUpload(id, parentID, name)
        │
        ├─ ContentCache.Snapshot(id)          # snapshot atómico en disco (issue #69)
        ├─ NewUploadSessionSnapshot(...)      # session con path+size, sin contenido en heap
        └─ um.queue <- session
        │
uploadLoop (ticker = uploadTickerInterval = 2s)
        │  enqueueSession (dedupe + persistir a BoltDB)
        │  processSessions → launchIfCapacity → executeUpload (goroutine)
        │
executeUpload  →  upload()  →  doUpload()  →  graph.Client
```

- `executeUpload` obtiene el **ETag** del inode (solo ficheros existentes/no-locales)
  y lo envía como `If-Match` (control de concurrencia optimista, #16).
- Al completar: `MoveID(localID, remoteID)` si se creó item nuevo, o actualiza
  ETag/Size/ModTime si se sobrescribió; invalida el `parentID` (children=nil).

### Métodos Graph (internal/graph/upload.go) — distinción CRÍTICA

| Método | Caso | URL |
|---|---|---|
| `UploadItem` / `UploadItemStream` | crear fichero **nuevo** en una carpeta | `items/<folderId>:/<name>:/content` (o `root:/<path>:/<name>:/content`) |
| `OverwriteItem` / `OverwriteItemStream` | sobrescribir fichero **existente por ID** | `items/<id>/content` |

> 🐛 **Bug #92 (pre-existente, destapado al probar #16):** editar un fichero
> existente construía `items/<fileId>:/<name>:/content`, que Graph interpreta
> como "el hijo `<name>` dentro de la carpeta `<fileId>`" → **404 itemNotFound**
> (un fichero no es carpeta). El endpoint correcto para sobrescribir es
> `items/<id>/content` (= `ContentPathByID`). `doUpload` decide: `isLocal`
> (ID `local-*`) → `UploadItem*`; fichero remoto existente → `OverwriteItem*`.

## ⚖️ Política de conflictos (HTTP 412)

- `ErrPreconditionFailed` = `graph.GraphError` con `errors.Is` (412).
- **Local wins, sin perder datos** (#16): si el remoto cambió (412), se renombra
  el remoto a `<nombre>_conflict_<fecha>` (formato OneDrive-safe
  `2006-01-02_15-04-05`, sin `:`) y se re-sube el contenido local como item
  nuevo bajo el nombre original → `MoveID` al nuevo ID.
- `conflictName(name, t)` inserta el sufijo **antes** de la extensión.
- ⚠️ Un 412 **solo** ocurre en una carrera real local↔remoto desde la misma base.

### Cómo provocar el 412 de forma determinista (probado en vivo)

1. Espera a ver `DeltaSync: delta cycle completed` (fija el ETag local).
2. Edita el fichero en **OneDrive web**.
3. **Inmediatamente** (antes del siguiente poll del delta, ventana = `deltaInterval`,
   por defecto **300s = 5min**) sobrescribe en el mount.
4. En ~2-4s verás `remote conflict preserved under suffix` y aparecerá el
   `_conflict_`.

> `tee fichero` (O_TRUNC) **sí** dispara el 412 (va con el ETag obsoleto).
> `echo >> fichero` (append) **materializa el contenido actual** para escribir,
> así que el delta-sync suele refrescar el ETag antes → **no** hay conflicto
> (y eso es correcto: estás editando la última versión, no una vieja).

## 🔒 Snapshot atómico + zero-copy (#64 + #69)

`internal/fs/content_cache.go`:

- **Lock per-inode** (`locks sync.Map id → *sync.Mutex`, helper `lockFor`):
  serializa lecturas de snapshot (`ReadAll`, `SumQuickXorHash`, `Snapshot`)
  contra escrituras (`WriteAt`, `Insert`, `InsertStream`). El map **nunca** se
  poda (borrar un mutex que otra goroutine puede estar usando es inseguro).
- **`Snapshot(id)`** → copia el contenido a `content/snapshots/` **bajo el
  lock per-inode**, devolviendo `(path, size, err)`. Es una copia independiente
  del fichero vivo: ediciones posteriores o eviction no la afectan.
- **`UploadSession`** tiene dos variantes: `Data []byte` (compat/tests) y
  `SnapshotPath + Size` (streaming, #69). Persiste a BoltDB **solo metadata**
  (no el contenido base64).
- **`OpenContent()`** devuelve un reader **fresco por intento** (nuevo FD del
  snapshot, o `byteReader` sobre `Data`).

### Pitfalls reales aprendidos

1. **NUNCA reusar un `*os.File` entre requests HTTP** (ni re-seek del mismo FD).
   El transport de Go puede **no consumir el body** ante una respuesta temprana
   (p. ej. 412), y `http.NewRequest` con `*os.File` lo trata como
   `io.ReadCloser` con `ContentLength=0` (→ chunked), de modo que el offset del
   fichero no avanza de forma fiable. Solución: **reader fresco por intento**
   (el path de conflicto re-abre el snapshot, no re-seekea).
2. **NUNCA streamear desde el FD compartido de `ContentCache.fds`**: su offset
   es mutable y lo comparten `ReadAll`/`InsertStream`/`SumQuickXorHash` con
   `Seek`. `Snapshot` abre un fichero **independiente**.
3. **`os.CreateTemp(dir, ...)` solo cae en `/tmp` si `dir == ""`.** Pasa siempre
   el directorio explícito. Los snapshots deben vivir en el espacio del usuario
   (`~/.cache/onecloudriver/<account>/content/snapshots/`) con permisos
   **`0600`** fichero / **`0700`** directorio (nunca en `/tmp` compartido).
4. **`finishSession`/dedupe/restore deben limpiar el snapshot** (`DiscardSnapshot`),
   si no quedan ficheros `snapshot-*` huérfanos.

## 🧪 Verificación local (flujo real)

### Instalar .deb + reiniciar servicios (probado muchas veces, 2026-08-17/18)

```bash
make deb                                  # genera onecloudriver_<versión>_amd64.deb en la raíz
ls -lht onecloudriver_*.deb | head -1     # confirmar el .deb MÁS NUEVO (quedan varios en la raíz)
pkexec dpkg -i "$(pwd)/onecloudriver_<versión>_amd64.deb"   # ¡ruta ABSOLUTA! (relativa falla bajo pkexec)
/usr/local/bin/onecloudriver --version    # confirmar la versión instalada
systemctl --user restart 'onecloudriver@<account>'...   # recargar TODAS las cuentas
systemctl --user is-active 'onecloudriver@<account>'...  # ambas deben quedar active
ls <mountpoint>                           # los mounts responden (listado real)
```

- `make deb` puede listar artefactos viejos: usar `ls -lht` y **no** instalar un
  .deb antiguo por error.
- Tras reiniciar, comprobar que el binario instalado tiene la feature nueva
  (p. ej. `onecloudriver sync --help`).

### Verificar `onecloudriver sync` en local (issue #73/#101)

El comando es **one-shot** y usa la caché de la cuenta (BoltDB read/write), así
que un mount activo lo bloquea (mensaje claro, no corrompe nada):

1. **Con el mount activo** → debe fallar con mensaje claro (tarda ~5 s por el
   lock timeout):
   ```bash
   onecloudriver sync -a '<account>'
   # WARN Tip: if a mount for this account is running ... Stop the mount or service first
   # Error: sync failed: BoltDB at ... is locked by another running instance (double mount?)...
   ```
2. **Sin mount** (parar el servicio) → baseline `OK Sync complete: 0 changes applied`.
3. **Cambio remoto real**: crear un fichero vía la CLI `upload` (ver quirks
   abajo), luego `sync` → `OK Sync complete: N changes applied`; verificar la
   persistencia en el DB con `strings inodes.db | grep <nombre>` y en el log
   con `creating inode from delta`.
4. **Cambios de nivel raíz** (fix #101): el log debe mostrar
   `"parentID":"root"` + `creating inode from delta` / `applying remote deletion`
   (antes del fix: `skipping delta, parent not in cache` con el ID real de la
   raíz `...!sea8cc...`). El ID real de la raíz se aprende del item raíz del
   delta o de un `GetItem(root)` perezoso único.
5. Borrar el fichero de prueba y **reiniciar el servicio** al terminar.

### Quirks de la CLI para pruebas (probados en vivo)

- `upload --path /` falla con `Resource not found for the segment 'root:'` —
  usar `upload --id <folderID> --file <local>` (con `--id` funciona).
- `rm --path` / `rm --id` **requieren `--force`** (si no, error "destructive
  operation"). Preferir `rm --id <id> -f`.
- El `sync` usa los mismos símbolos `printer` (`[R]`/`OK` en no-TTY).

- **Proyecto** vive en `/home/fernando/workspace/onecloudriver`.
- **Logs zerolog JSON**: `~/.config/onecloudriver/onecloudriver.log` (compartido
  por todas las cuentas). Journal: `journalctl --user -u 'onecloudriver@<account>'`.
- **Cache de contenido**: `~/.cache/onecloudriver/<account>/content/`
  (snapshots en `content/snapshots/`). `inodes.db` en `.../<account>/inodes.db`.
- **Config mounts**: `~/.config/onecloudriver/` (el `mount` tiene
  `deltaInterval` en ns; 300s = `300000000000`).
- El path multipart **no loguea por chunk**: una subida grande en curso parece
  "sin actividad" hasta el `UploadManager: upload completed` final. No lo
  confundas con un bloqueo.
- Tests del repo: `go test ./internal/fs/... -short -race`. Los tests de fs
  usan `httptest` + `mockTokenProvider` (definido en `internal/fs/cache_test.go`
  y `internal/graph/helpers_test.go`) y `NewUploadManager(&graph.Client{BaseURL,HTTPClient}, ...)`.

## 🗜️ Compactar `inodes.db` (BoltDB) — recuperar espacio

BoltDB **nunca devuelve páginas libres**: el fichero solo crece. Con el
comportamiento pre-#67 (reescritura del árbol completo en cada poll), los DB
se fragmentaban hasta el absurdo: fernando 168 MB (árbol real ~56 MB) y
paveryutu72 60 MB (árbol real **512 KB**, ¡99,2 % era fragmentación!).
`bolt.Compact` copia solo las páginas vivas a un fichero nuevo.

### Procedimiento (probado 2× en local, 2026-08-17)

1. **Parar el servicio** (¡sin escritores concurrentes!):
   ```bash
   systemctl --user stop 'onecloudriver@<account>'
   # verificar: systemctl --user is-active ... == inactive; mountpoint ... == no
   ```
2. **Compactar** con este mini-programa (`/tmp/compactdb.go`), ejecutado
   **desde la raíz del repo** para que `go.etcd.io/bbolt` (v1.5.0) se resuelva
   del `go.mod` local (sin red):
   ```bash
   cd /home/fernando/workspace/onecloudriver
   go run /tmp/compactdb.go \
     ~/.cache/onecloudriver/<account>/inodes.db \
     ~/.cache/onecloudriver/<account>/inodes.db.compact
   ```
   El programa hace `tx.Check()` (integridad) **antes** de compactar y
   `bolt.Compact(dst, src, 64*1024*1024)` (tx máx 64 MiB, recomendación bbolt
   para DBs pequeños). Código (crear en `/tmp/compactdb.go`, borrar después):
   ```go
   package main

   import (
       "fmt"
       "os"

       bolt "go.etcd.io/bbolt"
   )

   func main() {
       if len(os.Args) != 3 {
           fmt.Fprintln(os.Stderr, "usage: compactdb <src> <dst>")
           os.Exit(2)
       }
       srcPath, dstPath := os.Args[1], os.Args[2]
       src, err := bolt.Open(srcPath, 0o400, &bolt.Options{ReadOnly: true})
       if err != nil {
           fmt.Fprintln(os.Stderr, "open src:", err)
           os.Exit(1)
       }
       defer src.Close()
       var checkErr error
       if err := src.View(func(tx *bolt.Tx) error {
           for err := range tx.Check() { // v1.5.0: tx.Check() devuelve <-chan error
               checkErr = err
               break
           }
           return nil
       }); err != nil {
           fmt.Fprintln(os.Stderr, "tx.View:", err)
           os.Exit(1)
       }
       if checkErr != nil {
           fmt.Fprintln(os.Stderr, "tx.Check failed:", checkErr)
           os.Exit(1)
       }
       fmt.Println("tx.Check OK")
       _ = os.Remove(dstPath)
       dst, err := bolt.Open(dstPath, 0o600, nil)
       if err != nil {
           fmt.Fprintln(os.Stderr, "open dst:", err)
           os.Exit(1)
       }
       defer dst.Close()
       if err := bolt.Compact(dst, src, 64*1024*1024); err != nil {
           fmt.Fprintln(os.Stderr, "compact:", err)
           os.Exit(1)
       }
       si, _ := os.Stat(srcPath)
       di, _ := os.Stat(dstPath)
       fmt.Printf("src=%d bytes  dst=%d bytes  (%.1f%% reduction)\n",
           si.Size(), di.Size(), 100*(1-float64(di.Size())/float64(si.Size())))
   }
   ```
   ⚠️ **Pitfall**: en bbolt v1.5.0 `tx.Check()` devuelve **`<-chan error`**, no
   `error` (cambió en versiones nuevas) — hay que recorrer el canal, no
   `return tx.Check()`.
3. **Intercambiar y arrancar**:
   ```bash
   D=~/.cache/onecloudriver/<account>
   mv "$D/inodes.db" "$D/inodes.db.old"
   mv "$D/inodes.db.compact" "$D/inodes.db"
   chmod 600 "$D/inodes.db"
   systemctl --user start 'onecloudriver@<account>'
   ```
4. **Verificar antes de borrar el backup**: mountpoint OK, `ls` del mount,
   escribir+leer+borrar un fichero de prueba, y un ciclo de delta/SerializeDirty
   sin errores en el log. **Solo entonces** `rm inodes.db.old` (si no, no
   recuperas espacio).

### Notas

- Resultados reales: fernando 175.124.480 → 57.843.712 B (−67 %); paveryutu72
  62.423.040 → 524.288 B (−99,2 %). Permisos preservados `0600`/owner.
- **Con #67 activo ya no vuelve a fragmentarse**: los ciclos idle escriben 0
  y los de cambio solo lo sucio (páginas reutilizadas). Compactar es un
  one-shot para recuperar el espacio histórico, no un mantenimiento periódico.
- El `du` del directorio de cache no baja a cero: el grueso restante es el
  **content cache** (ficheros descargados), que es normal.

## 🐚 Git commit: heredoc dentro de `$()` (pitfall)

- `git commit -m "$(cat <<'EOF' ... EOF)"` es **frágil**: los heredocs anidados
  dentro de una sustitución de comandos pueden **comerse líneas** (p. ej. las que
  contienen `->`) o **interpretar backticks**, corrompiendo el mensaje del commit
  silenciosamente.
- **Síntomas**: tras el commit, `git log -1 --format='%B'` muestra el mensaje
  truncado/corrupto; a veces aparecen **ficheros basura sin seguimiento** en la
  raíz del repo (vimos un fichero `HTTP` y otro `file` con restos del heredoc).
- **Solución robusta**: escribir el mensaje en un fichero y usar `-F`
  (también vale para `--amend`):
  ```bash
  printf '%s\n' 'feat(fs): dirty inode tracking' '...' > /tmp/commit_msg.txt
  git commit -F /tmp/commit_msg.txt
  # o corregir un commit ya hecho:
  git commit --amend -F /tmp/commit_msg.txt
  ```
- Ocurrió **2 veces** (commits de #33 y #68) hasta adoptar `-F` sistemáticamente.
  ⚠️ Antes de pushear, verificar siempre `git log -1 --format='%B'`.

## 🔐 Gotchas de CI/seguridad (resumen — detalle en `onecloudriver-contributing`)

- `gosec` **G115** en conversiones/truncamientos de enteros (p. ej. hash):
  marcar con `//#nosec G115 -- <justificación>` o reestructurar.
- `.golangci-security.yml` activa `errcheck` con `check-type-assertions: true`:
  una aserción de tipo de un valor (`m.(*sync.Mutex)`) **falla** aunque pase
  `golangci-lint` normal. Usar la forma comma-ok (`mu, _ := m.(*sync.Mutex)`).
- Antes de pushear: `make build && make test-unit && make lint-all && make security-audit`
  (o `gosec -quiet -severity=high ./...` + `golangci-lint run --timeout=5m -c .golangci-security.yml --new-from-rev=HEAD~1 ./...`).

## 🗄️ Mapa rápido de ficheros

| Fichero | Responsabilidad |
|---|---|
| `internal/graph/upload.go` | `UploadItem`/`OverwriteItem`/`*Stream`, `putContent`, `uploadStream`, `ErrPreconditionFailed` (en `error.go`) |
| `internal/fs/upload_manager.go` | `QueueUpload`, `executeUpload`, `upload`, `uploadAfterConflict`, `doUpload`, `conflictName` |
| `internal/fs/upload_session.go` | `UploadSession` (Data vs SnapshotPath+Size), `NewUploadSession(Snapshot)`, `OpenContent`, `DiscardSnapshot` |
| `internal/fs/content_cache.go` | lock per-inode, `ReadAll`, `Snapshot`, `SumQuickXorHash`, eviction |
| `internal/fs/delta.go` | `applyDelta` (guarda `hasChanges`/uploads pendientes para no pisar cambios locales) |

## 🔗 Referencias

- Skill `onecloudriver-contributing` — convenciones + verificación local (gosec/security).
- Skill `onecloudriver-cli` — flags y comandos del binario.
- Skill `onecloudriver-coverage` — cómo interpretar la cobertura.
