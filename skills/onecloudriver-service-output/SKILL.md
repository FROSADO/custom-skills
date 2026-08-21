---
name: onecloudriver-service-output
description: "Cómo funciona la salida estructurada del comando `service` de onecloudriver (flag persistente `-o/--output text|json|yaml`): el contrato stdout/stderr y códigos de salida, los modelos de datos (ActionResult, InstanceInfo, UnitStatus), el serializador genérico `formatStructuredValue` y `validateOutputFormat` separados de la interfaz Formatter de DriveItem, las operaciones data-oriented de `internal/service/results.go`, y los pitfalls (contaminación de stdout, resolución de cuenta que imprime, el gotcha `+logPath+` en scripts falsos de systemctl, JSON sin newline final). Usa SIEMPRE que trabajes en la salida de `service`, en `cmd/onecloudriver/output.go`/`service.go` o en `internal/service/results.go`/`status.go`, o que haya que añadir/modificar/debuggear un formato de salida de los servicios."
user-invocable: true
---

# onecloudriver — Salida estructurada del comando `service`

> Verificado empíricamente el 2026-08-20 (issue #43) contra el binario real.
> Documento largo: `docs/service-output.md` (EN) y `docs/service-output.es.md` (ES).

## Idea central

Cada subcomando de `service` acepta un flag **persistente** `-o/--output` con
valores `text` (default), `json` o `yaml`. En modo estructurado, stdout lleva
**exactamente un** documento serializado; los diagnósticos van a stderr. El
modo texto no cambia.

```
serviceCmd.PersistentFlags().StringP("output", "o", "text", "Output format: text, json, yaml")
```

## Dónde vive todo

| Fichero | Qué contiene |
|---|---|
| `cmd/onecloudriver/output.go` | `validateOutputFormat(name)`, `formatStructuredValue(format, v)`. La interfaz `Formatter` y `getFormatter` quedan **intactas** (siguen ligadas a `graph.DriveItem`) |
| `cmd/onecloudriver/service.go` | flag persistente, `resolveServiceOutput`, `writeServiceStructured`, `resolveServiceAccount`, `installAllStructured`, `stopAllStructured` |
| `internal/service/results.go` | `ActionResult` + operaciones que devuelven datos sin imprimir: `InstallServiceResult`, `UninstallServiceResult`, `StartServiceResult`, `StopServiceResult`, `EnableUnitQuiet` |
| `internal/service/status.go` | `UnitStatus`, `QueryUnitStatus` (expone el error del journal por separado), `runSystemCommand` (runner capturando stdout/stderr) |
| `internal/service/instances.go` | `InstanceInfo`, `ListInstances` |

## Regla de diseño: NO ampliar la interfaz `Formatter`

`Formatter` (`FormatDriveItems`/`FormatDriveItem`) está ligada a
`graph.DriveItem`. La serialización JSON/YAML es **idéntica para cualquier
tipo**, solo difiere el render de texto, así que se añadió un helper genérico
en vez de meter métodos de `service` en esa interfaz (evita conflictos de
nombre con `list`/`info` y con el `-o` de `download`, que es ruta de salida).

```go
func validateOutputFormat(name string) error      // "unsupported format: %q (valid: text, json, yaml)"
func formatStructuredValue(format string, v any) (string, error)  // json → MarshalIndent; yaml → Marshal; text → error
```

`getFormatter` ahora delega en `validateOutputFormat` (mismo mensaje canónico).

## Formas de resultado (contrato)

| Invocación | Resultado |
|---|---|
| `service list` | `[]InstanceInfo` (vacío → `[]`) |
| `service status` (sin cuenta) | `[]InstanceInfo` (misma fuente que `list`) |
| `service status CUENTA` | `UnitStatus` (con `journal_tail` cuando aplica) |
| `install`/`uninstall`/`start`/`stop` | `ActionResult` |
| `... --all` | un `ActionResult` con `affected_accounts` ordenado |

Códigos de salida:

- Estado fallido/detenido **consultado bien** → exit 0 (es dato, no error).
- Fallo real de systemd/consulta → no-cero, diagnóstico en stderr, **sin** documento parcial.
- Acción que falla → un `ActionResult` con `ok:false` + `error` **y** exit no-cero (el documento se emite igual).

## Modelos (tags snake_case estables)

- `ActionResult`: `action`, `ok`, `account`, `affected_accounts`, `service_file`, `mountpoint`, `warning`, `message`, `error`.
- `InstanceInfo`: `unit`, `account`, `enabled`, `active_state`, `sub_state`, `state`, `mountpoint`.
- `UnitStatus`: añade `pid`, `journal_tail` a lo anterior.

`ok` = la operación se completó (un no-op cuenta); **no** significa "corriendo".

## Pitfalls verificados

1. **Contaminación de stdout**: `internal/service` no debe `fmt.Print` en modo
   estructurado. Las funciones `*Result` usan `runSystemCommand` (captura) y
   `unmountQuiet`. Las funciones de texto (`InstallService`, `Systemctl`, ...)
   se conservan solo para el modo texto.
2. **La resolución de cuenta imprime**: `resolveAccountName` /
   `resolveInstallMountpoint` escriben "Using ...". En modo estructurado:
   `resolveServiceAccount(cmd, mgr, quiet=true)` y `resolveInstallMountpoint(..., w)`
   con `w = cmd.ErrOrStderr()` (o nil).
3. **`install` sin `-a`**: usaba el flag vacío como cuenta. Usar `acc.Name`.
4. **Gotcha `+logPath+` en tests**: al fabricar scripts falsos de `systemctl`
   que redirigen a un log, usar concatenación Go explícita
   (`"... >> \"" + logPath + "\""`). Un literal único `"...\"\"+logPath+\"\"..."`
   escribe en un fichero llamado literalmente `+logPath+` (deja basura en el repo).
5. **Newline final normalizado**: `formatStructuredValue` termina SIEMPRE con
   un único `\n` (JSON no lo emitía, YAML sí — se normaliza con
   `strings.TrimRight(out, "\n") + "\n"`). Los formateadores de DriveItem
   (`list`/`info`) NO se tocan.

## Cómo probar (sin sesión systemd real)

- `internal/service/results_test.go`: fake `systemctl`/`mount` en `PATH` via
  `writeScript` (helper en `systemd_test.go`), `XDG_CONFIG_HOME`/`HOME` en
  `t.TempDir()`, y comprobar `ActionResult` + orden de `affected_accounts`.
- `cmd/onecloudriver/output_test.go` y `service_test.go`: round-trip JSON/YAML,
  `[]` para lista vacía, rechazo de `text`/desconocido, flag persistente.
- Contra el binario real (verificar pureza de stdout):
  ```bash
  make build
  ./onecloudriver service list -o json 2>/dev/null | jq -e .
  ./onecloudriver service status <cuenta> -o yaml
  ./onecloudriver service list -o xml   # exit 1, error en stderr
  ```
- ⚠️ `install`/`uninstall`/`stop` tienen efectos reales en systemd. Hacer
  backup de `~/.config/systemd/user/onecloudriver@.service` antes, y restaurar
  (`cp` + `systemctl --user daemon-reload` + `enable --now ...`).

## Añadir formato o comando nuevo

1. Nuevo formato → añadir case en `formatStructuredValue` y en
   `validateOutputFormat` (y el mensaje de error).
2. Nuevo subcomando de `service` → registrar en `registerServiceCmd`; en su
   `RunE`, llamar `resolveServiceOutput(cmd)` ANTES de cualquier efecto,
   ramificar `text` (comportamiento actual) vs `writeServiceStructured`.
3. Nueva operación de acción → añadir `XResult` en `results.go` que devuelva
   `ActionResult` **sin imprimir**, y un wrapper de texto si hace falta.

## Referencias

- `docs/service-output.md` / `docs/service-output.es.md` — detalle completo.
- `docs/api/service.md` — API regenerada (`make docs`) con `ActionResult` y `*Result`.
- `docs/MANUAL.md` / `docs/MANUAL.es.md` → sección "Machine-readable output".
- Skills relacionados: `onecloudriver-cli` (flags de la CLI), `onecloudriver-contributing` (reglas).
