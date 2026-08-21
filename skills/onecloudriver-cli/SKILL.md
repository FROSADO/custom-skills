---
name: onecloudriver-cli
description: "Referencia completa de la CLI de onecloudriver (sistema de archivos nativo para OneDrive en Linux). Documenta los 11 comandos de aplicación (account, mount, list, info, download, mkdir, rm, rename, mv, copy, upload) más los auto-generados completion/help, con TODOS sus flags: nombre, shorthand, tipo, valor por defecto, si es requerido, y validaciones mutuamente excluyentes. Usa cuando necesites ejecutar, explicar, testear o modificar el binario onecloudriver (o su código cobra en cmd/onecloudriver/)."
user-invocable: true
---

# onecloudriver CLI — Referencia de comandos y argumentos

> Fuente de verdad: `cmd/onecloudriver/*.go` (framework `spf13/cobra`).
> Si modificas flags, actualiza este documento y ejecuta `go build -o onecloudriver ./cmd/onecloudriver/`.

## Uso general

```bash
./onecloudriver <comando> [flags]
./onecloudriver --help          # ayuda global
./onecloudriver <comando> --help # ayuda por comando
```

El binario se compila con `go build -o onecloudriver ./cmd/onecloudriver/`.
Todos los comandos ejecutan un `PersistentPreRun` que inicializa el logging
(`auth.InitLogging()`) y el gestor de cuentas (`auth.NewManager()`).

### Convenciones comunes

- **`-a, --account`**: presente en casi todos los comandos. Nombre de la cuenta
  (p.ej. `user@outlook.com`). Casi siempre requerido.
- **`--id` vs `--path`**: para referenciar un item de OneDrive, se debe usar
  **exactamente uno** de los dos (nunca ambos, nunca ninguno).
- **`-o, --output`**: en `list`/`info` es el formato de salida `text` (default)
  o `json`. ⚠️ **Excepción:** en `download`, `-o/--output` es la **ruta local**
  del archivo de salida (no un formato). Ver cada sección.

---

## Comandos

| Comando | Uso | Descripción |
|---|---|---|
| `account` | `account [add\|list\|remove]` | Gestionar cuentas de Microsoft configuradas |
| `service` | `service [install\|uninstall\|list\|status\|start\|stop]` | Servicio systemd de usuario para automontaje al login |
| `mount` | `mount [punto_de_montaje]` | Montar OneDrive como filesystem FUSE (bloqueante) |
| `list` | `list` | Listar archivos en la raíz de OneDrive |
| `info` | `info` | Metadatos detallados de un archivo/carpeta |
| `download` | `download` | Descargar un archivo al disco local (streaming por rangos) |
| `mkdir` | `mkdir` | Crear una carpeta en OneDrive |
| `rm` | `rm` | Eliminar un archivo/carpeta (requiere `--force`) |
| `rename` | `rename` | Renombrar un archivo/carpeta |
| `mv` | `mv` | Mover un archivo/carpeta a otra ubicación |
| `copy` | `copy` | Copiar un archivo/carpeta (asíncrono, devuelve URL de monitorización) |
| `upload` | `upload` | Subir un archivo local a OneDrive |
| `completion` | `completion [bash\|zsh\|fish\|powershell]` | Generar script de autocompletado (generado automáticamente por cobra) |
| `help` | `help [comando]` | Ayuda de cualquier comando (generado automáticamente por cobra) |
| `-h, --help` | flag global | Ayuda del comando raíz o del subcomando |

> `completion` y `help` los genera automáticamente cobra (`rootCmd`): no tienen
> flags propios aparte de `-h/--help`. No definirlos manualmente en `main.go`.

---

## service — Servicio systemd (automontaje)

**Uso:** `onecloudriver service <install|uninstall|list|status|start|stop>`

Gestiona el servicio systemd **de usuario** (plantilla `onecloudriver@.service`
en `~/.config/systemd/user/`). Cada instancia monta en `<mountpoint>/<cuenta>`
(`%i` en el mountpoint es el placeholder de la cuenta).

| Subcomando | Uso | Descripción |
|---|---|---|
| `install` | `service install [--mountpoint <ruta>] [-a <cuenta>] [--enable] [--all]` | Crea la plantilla y recarga systemd. El mountpoint se resuelve: flag explícito → `defaultMountpoint` del JSON solo si contiene `%i` → fallback `~/OneDrive/%i` (expandido a ruta absoluta del home). Una ruta concreta guardada por `mount` se ignora con un aviso para evitar colisiones. `--enable` activa y arranca al instante. |
| `uninstall` | `service uninstall [--all]` | Detiene/desactiva instancias y borra la plantilla |
| `list` | `service list` | Lista todas las instancias instaladas, incluidas las deshabilitadas, detenidas o nunca iniciadas |
| `status` | `service status [<cuenta>]` | Estado de todas las instancias o resumen estructurado de una cuenta; las unidades no activas incluyen las últimas 10 líneas del journal |
| `start` | `service start <cuenta>` | Arranca la instancia; si falla, imprime hint de diagnóstico |
| `stop` | `service stop [<cuenta>] [--all]` | Desmonta (fusermount3 -uz) y detiene la instancia |

Flags: `--mountpoint` (base path con `%i`), `-a/--account`, `--enable`, `--all`,
y `-o/--output` (formato: `text` [default], `json` o `yaml`; flag persistente,
heredado por todos los subcomandos). `service status` acepta como máximo una
cuenta.

El estado de una cuenta muestra `running`, `stopped`, `failed`, `starting` o
`restarting`, junto con el estado systemd original, PID y mountpoint. Una unidad
consultada correctamente en estado `failed` devuelve código 0; los errores de
consulta de systemd devuelven un código distinto de cero.

En `json`/`yaml`, stdout lleva **exactamente un** documento serializado (sin
símbolos del printer ni salida cruda de `systemctl`); los diagnósticos van a
stderr. Formas estructuradas: `service list` → `[]InstanceInfo`;
`service status` → `[]InstanceInfo`; `service status CUENTA` → `UnitStatus`;
`install`/`uninstall`/`start`/`stop` → `ActionResult`. Un formato desconocido se
rechaza antes de cualquier efecto secundario (`unsupported format: "xml"
(valid: text, json, yaml)`).

> ⚠️ La unit generada **nunca contiene `~`** (systemd no lo expande en
> `ExecStart`): se normaliza a `%h` o a la ruta absoluta del home, e incluye
> `StandardOutput/Error=journal`. Además, `service install` crea el directorio
> del mountpoint si no existe (informando al usuario).

---

## account — Gestionar cuentas

Subcomandos:

| Subcomando | Uso | Descripción |
|---|---|---|
| `add` | `account add` | Añadir una nueva cuenta de Microsoft (flujo OAuth interactivo) |
| `list` | `account list` | Listar cuentas configuradas |
| `remove` | `account remove [nombre_de_cuenta]` | Eliminar una cuenta configurada (1 argumento posicional obligatorio) |

Sin flags adicionales. `account add` lanza el flujo OAuth: abre un servidor
local de callback y/o pide un código de validación. El token se guarda en el
keyring del SO y los metadatos en `~/.config/onecloudriver/`.

---

## mount — Montar el filesystem FUSE

**Uso:** `onecloudriver mount [punto_de_montaje]` — exactamente 1 argumento posicional.

**Comportamiento:** comando **bloqueante**. Monta OneDrive en el directorio
dado. Ctrl+C / SIGTERM / SIGHUP desmontan de forma segura (persistiendo la
caché a BoltDB). Si el desmontaje normal falla (recurso ocupado), intenta
lazy-unmount con `fusermount3 -u -z`.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta a montar (ej: `user@outlook.com`) |
| `--cache-dir` | — | string | `""` | No | Directorio raíz de caché. Default real: `~/.cache/onecloudriver/<cuenta>` (se usa si no se pasa) |
| `--cache-ttl` | — | duration | `60s` | No | TTL base de metadatos cacheados (ej: `60s`, `5m`) |
| `--cache-max-entries` | — | int | `2000` | No | Máximo de carpetas con hijos cacheados en memoria |
| `--cache-max-size` | — | string | `"0"` | No | Tamaño máximo del ContentCache en disco (ej: `1GB`, `500MB`). `0` = sin límite. Se parsea con `go-humanize` |

```bash
./onecloudriver mount /mnt/od -a user@outlook.com
./onecloudriver mount /tmp/od -a user@outlook.com --cache-dir /tmp/cache --cache-ttl 5m --cache-max-size 1GB
```

> Nota de montaje en background (tests): usa `setsid nohup ... < /dev/null & disown`
> para que sobreviva al shell; un `pkill -f 'onecloudriver mount'` en el mismo
> comando que lanza matará al propio shell (su command line contiene el patrón).

---

## list — Listar la raíz

**Uso:** `onecloudriver list` — sin argumentos posicionales.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta a consultar |
| `--output` | `-o` | string | `text` | No | Formato de salida: `text`, `json` |

```bash
./onecloudriver list -a user@outlook.com
./onecloudriver list -a user@outlook.com -o json
```

---

## info — Metadatos de un item

**Uso:** `onecloudriver info` — sin argumentos posicionales.

**Validación:** exactamente uno de `--id` o `--path`.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del DriveItem |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del DriveItem (ej: `/Documentos/foto.jpg`) |
| `--output` | `-o` | string | `text` | No | Formato de salida: `text`, `json` |

```bash
./onecloudriver info -a user@mail.com --id 01BYE5RZ...
./onecloudriver info -a user@mail.com --path /Documentos/foto.jpg -o json
```

---

## download — Descargar archivo

**Uso:** `onecloudriver download` — sin argumentos posicionales.

**Validaciones:**
- Exactamente uno de `--id` o `--path` (origen).
- Exactamente uno de `--output` o `--output-dir` (destino).

**Comportamiento:** streaming con Range requests para archivos grandes (>10 MB).
Con `--output-dir` obtiene el nombre original del item; valida que sea un nombre
de archivo seguro (`filepath.IsLocal`) antes de escribir (anti path-traversal).

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del DriveItem a descargar |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del DriveItem (ej: `/Documentos/foto.jpg`) |
| `--output` | `-o` | string | `""` | Uno de `--output`/`--output-dir` | Ruta local donde guardar el archivo |
| `--output-dir` | `-d` | string | `""` | Uno de `--output`/`--output-dir` | Directorio destino (usa el nombre original) |

```bash
./onecloudriver download -a user@mail.com --id 01BYE5RZ... --output ./archivo.pdf
./onecloudriver download -a user@mail.com --path /Documentos/foto.jpg -o ./foto.jpg
./onecloudriver download -a user@mail.com --id 01BYE5RZ... --output-dir ./descargas
```

---

## mkdir — Crear carpeta

**Uso:** `onecloudriver mkdir` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id` o `--path` (carpeta padre);
`--name` obligatorio.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID de la carpeta padre |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta de la carpeta padre (ej: `/Documentos`) |
| `--name` | `-n` | string | `""` | ✅ Sí | Nombre de la nueva carpeta |

```bash
./onecloudriver mkdir -a user@mail.com --id 01BYE5RZ... --name "Nueva Carpeta"
./onecloudriver mkdir -a user@mail.com --path /Documentos --name "Fotos"
```

---

## rm — Eliminar item

**Uso:** `onecloudriver rm` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id` o `--path`; `--force` obligatorio
(operación destructiva permanente, no va a la papelera).

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del item a eliminar |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del item (ej: `/Documentos/foto.jpg`) |
| `--force` | `-f` | bool | `false` | ✅ Sí (para ejecutar) | Confirmar la eliminación |
| `--etag` | — | string | `""` | No | ETag del item para control de concurrencia |

```bash
./onecloudriver rm -a user@mail.com --id 01BYE5RZ... --force
./onecloudriver rm -a user@mail.com --path /Documentos/foto.jpg -f --etag "..."
```

---

## rename — Renombrar item

**Uso:** `onecloudriver rename` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id` o `--path`; `--name` obligatorio.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del item a renombrar |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del item (ej: `/Documentos/viejo.txt`) |
| `--name` | `-n` | string | `""` | ✅ Sí | Nuevo nombre del item |
| `--etag` | — | string | `""` | No | ETag del item para control de concurrencia |

```bash
./onecloudriver rename -a user@mail.com --id 01BYE5RZ... --name "nuevo-nombre.pdf"
./onecloudriver rename -a user@mail.com --path /Documentos/viejo.txt --name "nuevo.txt"
```

---

## mv — Mover item

**Uso:** `onecloudriver mv` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id`/`--path` para el **origen**, y
exactamente uno de `--dest-id`/`--dest-path` para el **destino** (combinables
en cruz: origen por ID + destino por ruta, etc.).

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del item a mover (origen) |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del item a mover (ej: `/Docs/viejo.txt`) |
| `--dest-id` | — | string | `""` | Uno de `--dest-id`/`--dest-path` | ID de la carpeta destino |
| `--dest-path` | — | string | `""` | Uno de `--dest-id`/`--dest-path` | Ruta de la carpeta destino (ej: `/Archivo`) |
| `--etag` | — | string | `""` | No | ETag del item para control de concurrencia |

```bash
./onecloudriver mv -a user@mail.com --id 01BYE5RZ... --dest-id FOLDER456
./onecloudriver mv -a user@mail.com --path /Docs/viejo.txt --dest-path /Archivo
./onecloudriver mv -a user@mail.com --id 01BYE5RZ... --dest-path /Archivo
```

---

## copy — Copiar item

**Uso:** `onecloudriver copy` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id`/`--path` para el origen; al menos
uno de `--name` o `--dest-id`/`--dest-path`; `--dest-id` y `--dest-path` son
mutuamente excluyentes.

**Comportamiento:** operación **asíncrona** en OneDrive. Imprime una URL para
monitorizar el progreso de la copia.

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID del item a copiar (origen) |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta del item (ej: `/Documentos/foto.jpg`) |
| `--name` | `-n` | string | `""` | Al menos `--name` o `--dest-*` | Nuevo nombre para la copia |
| `--dest-id` | — | string | `""` | Ver `--name` | ID de la carpeta destino |
| `--dest-path` | — | string | `""` | Ver `--name` | Ruta de la carpeta destino (ej: `/Backup`) |

```bash
./onecloudriver copy -a user@mail.com --id 01BYE5RZ... --name "copia.pdf"
./onecloudriver copy -a user@mail.com --path /Docs/foto.jpg --dest-path /Backup
```

---

## upload — Subir archivo

**Uso:** `onecloudriver upload` — sin argumentos posicionales.

**Validaciones:** exactamente uno de `--id`/`--path` (carpeta destino);
`--file` obligatorio.

**Comportamiento:**
- Archivos ≤ 4 MB → petición PUT simple (`UploadItem`).
- Archivos > 4 MB → upload session con chunks de 320 KiB (`UploadItemStream`).

| Flag | Shorthand | Tipo | Default | Requerido | Descripción |
|---|---|---|---|---|---|
| `--account` | `-a` | string | `""` | ✅ Sí | Nombre de la cuenta (requerido) |
| `--id` | — | string | `""` | Uno de `--id`/`--path` | ID de la carpeta destino |
| `--path` | — | string | `""` | Uno de `--id`/`--path` | Ruta de la carpeta destino (ej: `/Documentos`) |
| `--file` | `-f` | string | `""` | ✅ Sí | Ruta del archivo local a subir |

```bash
./onecloudriver upload -a user@mail.com --id FOLDER123 --file ./foto.jpg
./onecloudriver upload -a user@mail.com --path /Documentos --file ./documento.pdf
```

---

## Validaciones transversales (resumen)

| Regla | Comandos |
|---|---|
| `--id` y `--path` son **mutuamente excluyentes** (exactamente uno) | info, download, mkdir, rm, rename, mv (origen), copy (origen), upload |
| `--dest-id` y `--dest-path` son **mutuamente excluyentes** | mv (destino), copy (destino) |
| `--output` y `--output-dir` son **mutuamente excluyentes** | download |
| Requiere `--force` para ejecutarse | rm |
| Al menos `--name` o `--dest-*` | copy |
| Argumento posicional obligatorio | mount (1: punto de montaje), account remove (1: nombre) |
| `-a/--account` requerido | todos salvo account |
| `-o/--output` valores: `text` o `json` (formato) | list, info |
| `-o/--output` valores: `text`, `json` o `yaml` (formato, persistente) | service (todos los subcomandos) |

---

## Rutas y variables de entorno relevantes

| Elemento | Ruta / var |
|---|---|
| Binario | `./onecloudriver` (compilar: `go build -o onecloudriver ./cmd/onecloudriver/`) |
| Metadatos de cuentas (JSON, sin tokens) | `~/.config/onecloudriver/` |
| Refresh token | keyring del SO, servicio `onecloudriver`, clave `<cuenta>` |
| Access token (para arranque offline) | keyring del SO, clave `onecloudriver:access:<cuenta>` |
| Caché por defecto | `~/.cache/onecloudriver/<cuenta>/` (`inodes.db` + `content/`) |
| Log | `~/.config/onecloudriver/onecloudriver.log` (zerolog JSON) |
| `HTTPS_PROXY` / `HTTP_PROXY` | Probar modo offline (proxy roto: `http://127.0.0.1:1`) |

> Para probar el modo offline real, montar con red caída:
> `setsid env HTTPS_PROXY=http://127.0.0.1:1 HTTP_PROXY=http://127.0.0.1:1 nohup ./onecloudriver mount <punto> -a <cuenta> >/tmp/od_offline.log 2>&1 < /dev/null & disown`
> Ver `docs/modo-offline.md` para el detalle completo.

---

## Referencias de código

| Comando | Archivo |
|---|---|
| Flags globales y registro de comandos | `cmd/onecloudriver/main.go` |
| account | `cmd/onecloudriver/account.go` |
| mount | `cmd/onecloudriver/mount.go` + `internal/fs/mount.go` |
| list | `cmd/onecloudriver/list.go` |
| info | `cmd/onecloudriver/info.go` |
| download | `cmd/onecloudriver/download.go` |
| mkdir | `cmd/onecloudriver/mkdir.go` |
| rm | `cmd/onecloudriver/rm.go` |
| rename | `cmd/onecloudriver/rename.go` |
| mv | `cmd/onecloudriver/mv.go` |
| copy | `cmd/onecloudriver/copy.go` |
| upload | `cmd/onecloudriver/upload.go` |
| Formateadores de salida | `cmd/onecloudriver/output.go` |
