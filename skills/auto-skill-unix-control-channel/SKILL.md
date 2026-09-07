---
name: auto-skill-unix-control-channel
description: Implement a local IPC control channel between a long-running process (daemon/mount) and a CLI or future UI over a Unix domain socket in Go — HTTP/JSON over net/http, socket mode 0600 inside a 0700 dir, why UDS beats TCP loopback and signals, the http.Server field-capture data race on Close, errors.As/syscall errno mapping in the client (never string matching), and the "compiles but never wired" review trap
source: auto-skill
extracted_at: '2026-09-06T00:00:00.000Z'
---

# Local control channel over a Unix socket (HTTP/JSON) — Go

## When to use

When one process owns a resource exclusively (e.g. a FUSE mount holds a
BoltDB single-writer lock, caches, background loops) and a *second process*
(CLI, TUI/GUI, scripts) must query it or ask it to act — but must NOT open
the same resource. Pattern applied in onecloudriver issue #147
(`/v1/info` over `<cacheDir>/control.sock`).

## Transport decision (evaluate these three first)

| Option | Verdict |
|---|---|
| **HTTP over Unix socket** (`net.Listen("unix", path)` + `http.Server.Serve(ln)`) | **Choose**. Reuses net/http routing/JSON/timeouts; clients: Go (`http.Transport{DialContext}` unix) or `curl --unix-socket`. |
| Raw JSON-lines / length-prefixed over `net.Unix` | Avoid: reinvents framing/timeouts/routing. |
| gRPC over UDS | Avoid for a small local JSON API (codegen + deps). |
| TCP loopback (e.g. an existing `--debug` HTTP server) | **Security**: a loopback TCP port is reachable by *every local user*, not just the owner. A Unix socket file with mode `0600` in a `0700` dir confines access to the owning user. Never expose control over TCP without token auth. |
| Signal (SIGUSR2) to the PID | Fine as a one-shot fire-and-forget trigger (needs pidfile/systemd MainPID + PID-reuse care), but no payload/response → cannot be the base for a UI that queries state. |

## Server design

```go
// Remove a stale socket left by a crash BEFORE binding: binding over an
// existing file (even a regular file) fails with EADDRINUSE.
_ = os.Remove(sockPath)

ln, err := net.Listen("unix", sockPath)
if err != nil { return err }

// The socket inherits the process umask on bind → force 0600 explicitly.
if err := os.Chmod(sockPath, 0o600); err != nil { _ = ln.Close(); return err }

srv := &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}

// Capture the server in a LOCAL variable. If the goroutine read s.httpSrv
// and Close() sets the field to nil, you get a data race + nil deref
// (http.Server.Serve on nil).
go func() { _ = srv.Serve(ln) }() // ErrServerClosed is a normal stop
```

### Close must be idempotent AND unlink the socket

```go
func (s *Server) Close() error {
    if s == nil { return nil }          // disabled-server nil-safety
    s.mu.Lock(); defer s.mu.Unlock()
    if s.httpSrv == nil { return nil }  // already closed
    ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
    defer cancel()
    err := s.httpSrv.Shutdown(ctx)      // ErrServerClosed only comes from Serve
    s.httpSrv = nil
    _ = os.Remove(s.sockPath)           // always unlink on close
    return err
}
```

- **Lifecycle**: bind only when the process is really up; close on every exit
  path. If a path ends in `os.Exit` (e.g. a signal handler), defers DO NOT run
  — close explicitly there too. `defer` covers the normal return path only.
- **Ownership of runtime fields**: the server should overwrite pid/startedAt/
  goVersion from the process itself; never trust a provider with them.

## Client design — map errors with errors.As, never string matching

`http.Client` wraps dial failures (`*url.Error` → `*net.OpError` → `*os.SyscallError`
→ `syscall.Errno`). Detect "no server listening" from the errno:

```go
func isNotRunning(err error) bool {
    if os.IsNotExist(err) { return true }
    var opErr *net.OpError
    if !errors.As(err, &opErr) { return false }
    for e := error(opErr.Err); e != nil; {
        if se, ok := e.(syscall.Errno); ok {
            return errors.Is(se, syscall.ENOENT) ||    // no socket file
                errors.Is(se, syscall.ECONNREFUSED) || // stale socket, no listener
                errors.Is(se, syscall.ENOTSOCK)
        }
        e = errors.Unwrap(e)
    }
    return false
}
```

Return typed sentinels (`ErrNotRunning`/`ErrNotFound`/`ErrMethodNotAllowed`);
assert with `errors.Is` in tests, never `==`.

## HTTP/JSON routing gotchas

- Register paths without HTTP method (`HandleFunc("/v1/info", ...)`) and check
  the method inside the handler. If you register `"GET /v1/info"` AND a
  catch-all `"/"`, a non-GET request to `/v1/info` matches the catch-all first
  and returns **404, not 405** — breaking your documented error contract.
- Method-based mux patterns only yield an automatic 405 when *no other
  non-method pattern matches the path*.
- Return JSON errors as `{"error":{"message":...}}` with the right status;
  `json.Marshal` into a buffer first, then `WriteHeader` + `Write`.

## Tests without sleeps

The listener is already bound when `NewServer` returns, but the accept
goroutine may not have scheduled. Replace `time.Sleep(50ms)` with a dial-poll:

```go
deadline := time.Now().Add(2 * time.Second)
for {
    c, err := net.DialTimeout("unix", sock, 100*time.Millisecond)
    if err == nil { _ = c.Close(); return }
    if time.Now().After(deadline) { t.Fatal(...) }
    time.Sleep(10 * time.Millisecond)
}
```

Run with `-race` and `-count=5` to shake out the serve-goroutine/Close race.

## The "compiles but never wired" review trap

A feature can build, pass its own unit tests and still be dead: in #147 the
new `internal/control` package compiled and tested, but NOTHING started the
server and nothing consumed the new config field — and the docs described the
non-existent behaviour. Review checklist before accepting such a change:

- `grep` every new exported constructor/config across the repo (non-test) and
  confirm a real caller exists and the config default is set.
- Confirm the lifecycle covers **all** exit paths (incl. `os.Exit`).
- Run the CI gates locally: `gofmt -l`, `golangci-lint`, and `gosec
  -severity=high` (G115 on `int64→uint64` conversions shows up here; guard the
  conversion or `//#nosec G115` with justification).
- Kill dead helpers that only tests reference — they are what trips lint/gosec.
- Test the feature end-to-end against a real instance, not only against a
  fake provider.

## End-to-end validation notes (onecloudriver)

- Validate with a REAL mount using a **temp mountpoint + temp `--cache-dir`**
  (never the account's live cache), then:
  `curl --unix-socket <cache>/control.sock http://localhost/v1/info`,
  check socket `stat -c '%a %F'` → `600 socket`, expect `404` on unknown
  routes, then `kill -INT <pid>` and confirm the socket file is gone and the
  mountpoint is released.
- Side effect gotcha: `onecloudriver mount` persists `defaultMountpoint` in
  the account JSON (`~/.config/onecloudriver/<safe>.json`) BEFORE the FUSE
  call. A test mount with a temp mountpoint **overwrites** the user's real
  default — restore it afterwards.
- An older installed binary (e.g. `/usr/local/bin/onecloudriver`) running its
  own mounts has no control socket; don't mistake its absence for a bug in the
  new build.
