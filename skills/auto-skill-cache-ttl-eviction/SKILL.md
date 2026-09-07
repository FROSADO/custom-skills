---
name: auto-skill-cache-ttl-eviction
description: Add optional time-to-live (TTL) eviction for file-based content caches in Go — config-driven, background goroutine, mtime-based with open-file safety
source: auto-skill
extracted_at: '2026-06-28T00:30:00.000Z'
---

# Cache TTL Eviction for File-Based Content Caches

## When to use

When a project has a local file-based content cache (files stored under a directory by ID) and needs an optional, config-driven time-to-live (TTL) mechanism to automatically evict old entries.

## Pattern

### 1. Add a `time.Duration` field to the config struct

```go
type Config struct {
    CacheMaxAge time.Duration `yaml:"cacheMaxAge"`
    // ... other fields
}
```

Zero value means "disabled" — no goroutine, no eviction. The YAML unmarshaller parses strings like `"720h"`, `"24h"`, `"30m"`.

### 2. Add `SetCacheMaxAge()` to the cache struct

Rather than changing the constructor signature (which would break all call sites), add a separate setter:

```go
type Cache struct {
    content     *LoopbackCache
    cacheMaxAge time.Duration
    // ...
}

func (c *Cache) SetCacheMaxAge(maxAge time.Duration) {
    c.cacheMaxAge = maxAge
    if maxAge > 0 {
        go c.cacheCleanupLoop(10 * time.Minute)
    }
}
```

### 3. The cleanup goroutine

Scan content files periodically, check `mtime`, delete old ones. Skip files that are currently open (to avoid disrupting active reads/writes):

```go
func (c *Cache) cacheCleanupLoop(interval time.Duration) {
    log.Info().Dur("maxAge", c.cacheMaxAge).Msg("Starting cache cleanup loop.")
    for {
        time.Sleep(interval)
        entries, _ := os.ReadDir(c.content.directory)
        cutoff := time.Now().Add(-c.cacheMaxAge)
        for _, entry := range entries {
            info, err := entry.Info()
            if err != nil {
                continue
            }
            if info.ModTime().Before(cutoff) && !c.content.IsOpen(entry.Name()) {
                c.content.Delete(entry.Name())
            }
        }
    }
}
```

### 4. Call from main

```go
if config.CacheMaxAge > 0 {
    cache.SetCacheMaxAge(config.CacheMaxAge)
}
```

## Design decisions

- **mtime, not atime**: `ModTime()` reflects when content was written, not read. If files are frequently read, consider using the filesystem's `atime` (requires mount option `strictatime` or `relatime` — Linux default).
- **Open-file safety**: Check `IsOpen(id)` before deleting. A file that is currently being read/written must not be evicted.
- **Metadata stays**: Only content files are deleted. Metadata (DB entries) is preserved so the item still appears in listings and can be re-downloaded on next read. This is the correct semantics for a content cache.
- **SetMaxAge pattern vs constructor**: Adding a parameter to `NewCache()` would break all test call sites. The setter approach avoids that entirely — only `main.go` changes.

## Verification

```bash
make
go test ./...
```

Existing tests should pass unchanged (they don't set `CacheMaxAge`, so no eviction runs).
