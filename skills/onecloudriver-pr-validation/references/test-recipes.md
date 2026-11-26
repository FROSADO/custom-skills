# Recetas de tests de regresión (onecloudriver)

> Patrones usados en #153/PR #156. Todos herméticos: `httptest` local, sin
> cuentas reales ni red externa.

## 1. Unitario: N llamadas concurrentes → 1 fetch

Punto clave: un fetcher que **se bloquea** hasta que todos los llamadores han
entrado, y contador atómico. Así el test es determinista, sin `time.Sleep`.

```go
var calls atomic.Int64
started := make(chan struct{})
release := make(chan struct{})
var once sync.Once
fetch := func(ctx context.Context, _ string) ([]graph.DriveItem, error) {
    calls.Add(1)
    once.Do(func() { close(started) })
    <-release
    if err := ctx.Err(); err != nil { // evita unparam: el error no es siempre nil
        return nil, err
    }
    return []graph.DriveItem{{ID: "file1", Name: "a.txt"}}, nil
}

const num = 20
// lanza num goroutines que llaman a GetChildren(ctx, "parent1", fetch)
// ...
<-started        // el líder está dentro del fetch
close(release)   // libera a todos
// wg.Wait()
// asserts: calls.Load()==1, todos sin error y con el hijo,
// y una llamada posterior sigue siendo cache hit (calls sigue 1).
```

## 2. Cancelación

- **Waiter cancelado**: un llamador con `ctx` cancelable debe volver con
  `context.Canceled` sin bloquearse hasta que termine el fetch compartido.
  Usa `time.After` para fallar el test si se bloquea.
- **Líder cancelado**: el fetcher debe respetar el `ctx` que recibe (detached);
  cancela al líder y comprueba que el waiter recibe el resultado, no el error.
  Pre-fix, `singleflight.Do` comparte el `ctx` del líder y todos fallan.
- **Persistencia**: si `PrefetchChildren` (no dirty) gana la carrera, un
  `GetChildren` que se une debe marcar los inodos dirty igualmente.

## 3. Proof pre-fix (obligatorio)

```bash
# worktree del código SIN el fix
git worktree add -f .dsh/wt-main origin/main
cp internal/fs/<test_nuevo>.go .dsh/wt-main/internal/fs/
# si el test usa helpers de otro _test.go, cópialo también
(cd .dsh/wt-main && GOCACHE=$PWD/../gocache go test ./internal/fs/ -run '<TestNuevo>' -count=1 -v)
# esperado: FAIL (p. ej. "got 100 pages, want 1"; "16 requests, want 2")
git worktree remove --force .dsh/wt-main && git worktree prune
```

Si el test **pasa** pre-fix, no regresiona el bug: refuerza el escenario
(concurrencia real, carpeta fría, paginación, request counting).

## 4. Integración FUSE hermética

Usa `mountTestFS(t, handler)` (en `internal/fs/integration_test.go`): monta un
FUSE real sobre un `httptest` que simula Graph.

```go
handler := func(w http.ResponseWriter, r *http.Request) {
    if r.URL.Path != "/me/drive/root/children" { w.WriteHeader(404); return }
    listingRequests.Add(1)
    w.Header().Set("Content-Type", "application/json")
    if r.URL.Query().Get("$skiptoken") == "" {
        pageOneOnce.Do(func() { close(pageOneInFlight) })
        <-releasePageOne // mantiene el fetch en vuelo mientras arrancan los stat
        next := "http://" + r.Host + "/me/drive/root/children?$skiptoken=p2"
        fmt.Fprintf(w, `{"value":%s,"@odata.nextLink":%q}`, childrenJSON(0, 3), next)
        return
    }
    fmt.Fprintf(w, `{"value":%s}`, childrenJSON(3, 6))
}
```

Escenario:
- `os.ReadDir(mountpoint)` + un `os.Stat(mountpoint/fileN)` por entrada,
  lanzados juntos (barrera `start`).
- La página 1 se bloquea; espera a que llegue y `time.Sleep(200ms)` para que el
  kernel despache los Lookups; luego libera.
- Asserts: N entradas, N `Stat` correctos, y **exactamente 2 peticiones**
  (un listado paginado).

```bash
go test -tags=integration -race -run 'TestIntegration_<nuevo>' ./internal/fs/ -count=3
```

- En el sandbox DSH, `/dev/fuse` no existe: ejecuta con
  `sandbox_permissions: "danger-full-access"` (requiere aprobación).
- **`ls -la` a secas puede no reproducir el stampede**: READDIRPLUS sirve los
  `stat` desde atributos y no lanza Lookups concurrentes. Fuerza ReadDir +
  Stats concurrentes.

## 5. A/B manual con cuenta real (solo si lo piden)

No lo uses para un test automatizado. Si se pide expresamente:

- Aísla `XDG_CONFIG_HOME`, `--cache-dir` y mountpoint temporales; copia solo el
  JSON de cuenta necesario; `--pre-warm-depth 0`, `--delta-interval 1h`.
- Para el servicio: `systemctl --user stop 'onecloudriver@<cuenta>.service'` y
  restáuralo al terminar; verifica mounts y hash del JSON.
- Mide con 100 `stat` concurrentes sobre una carpeta fría
  (`seq 1 100 | xargs -P 100 -I{} stat ...`) y cuenta en el log
  `Graph pagination page fetched`. No publiques cuenta ni correo.
- Limpia binarios, cachés, worktrees y restaura el servicio **siempre**.
