---
name: keyring-token-storage
description: Store OAuth2 refresh tokens in the system keyring instead of plaintext on disk, with backward compatibility for existing token files
source: auto-skill
extracted_at: '2026-06-28T00:15:00.000Z'
---

# Store OAuth2 Tokens in System Keyring

## Problem

OAuth2 token files (e.g., `auth_tokens.json`) store `refresh_token` and `access_token` in plaintext. Even with restrictive file permissions (`0600`), tokens are readable by:
- Any process running as the same user
- Disk/backup access (physical theft, backup compromise)
- Malware on the user's account

## Solution

Delegate `refresh_token` storage to the system keyring (GNOME Keyring, KWallet, macOS Keychain, Windows Credential Manager). The library `github.com/zalando/go-keyring` provides a cross-platform abstraction:

- `keyring.Set(service, key, secret)` — stores an encrypted secret
- `keyring.Get(service, key)` — retrieves it (keyring must be unlocked)

Only the `refresh_token` needs persistent secure storage — the `access_token` is short-lived and can be regenerated from the refresh token.

## Implementation Pattern (Go)

### `ToFile()` — write: keyring stores the secret, JSON holds the rest

```go
func (a *Auth) ToFile(file string) error {
    a.path = file

    // Store refresh token in system keyring instead of on disk
    if a.RefreshToken != "" {
        if err := keyring.Set("app-name", file, a.RefreshToken); err != nil {
            log.Warn().Err(err).Msg("Failed to store refresh token in keyring")
        }
    }

    // Write everything except the refresh token to JSON
    stored := *a
    stored.RefreshToken = ""
    byteData, _ := json.Marshal(stored)
    return os.WriteFile(file, byteData, 0600)
}
```

Key design points:
- Make a copy of the struct (`stored := *a`) to avoid mutating the in-memory Auth.
- Zero out `RefreshToken` on the copy before marshaling.
- Log a warning if keyring write fails — don't abort (system may not have a keyring).

### `FromFile()` — read: try keyring first, fall back to JSON

```go
func (a *Auth) FromFile(file string) error {
    contents, err := os.ReadFile(file)
    if err != nil {
        return err
    }
    a.path = file
    json.Unmarshal(contents, a)

    // Load refresh token from system keyring (fallback: keep JSON value)
    if token, err := keyring.Get("app-name", file); err == nil {
        a.RefreshToken = token
    }
    return a.applyDefaults()
}
```

Key design points:
- Read the JSON first (contains account, config, expiry, and possibly old refresh_token).
- Try keyring. If it succeeds, overwrite `a.RefreshToken`. If it fails, keep whatever the JSON had → **backward compatibility** with existing token files.
- Don't hard-fail if keyring is unavailable.

## Dependencies

```
go get github.com/zalando/go-keyring
```

Then `go mod tidy` to clean up indirect annotations.

## Edge Cases

| Scenario | Behavior |
|---|---|
| First login after fix | `RefreshToken` stored in keyring, JSON has none |
| Old `auth_tokens.json` already has token | `FromFile()` loads it from JSON (keyring empty), then `ToFile()` migrates it to keyring on next save |
| System without keyring daemon | `keyring.Set/Get` return errors; token lost at restart → reauth (acceptable) |
| Multiple mountpoints | Each `auth_tokens.json` path is a separate keyring key |

## Verification

```bash
make                    # builds with new dependency
go test ./...           # integration tests with real tokens
```

After a fresh login, inspect the JSON file — it should contain `"refresh_token":""` while the keyring holds the real token.
