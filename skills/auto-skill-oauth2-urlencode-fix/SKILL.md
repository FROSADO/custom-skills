---
name: auto-skill-oauth2-urlencode-fix
description: Diagnose and fix AADSTS70000 / invalid_grant errors in OAuth2 token exchange caused by missing URL-encoding of authorization codes or refresh tokens in POST bodies
source: auto-skill
extracted_at: '2026-06-27T20:41:15.392Z'
---

# OAuth2 URL-Encoding Fix for Token Exchange

## Symptoms

- OAuth2 token exchange fails with HTTP 400 and body containing `error=invalid_grant`, `AADSTS70000: The provided value for the 'code' parameter is not valid`.
- Authentication appears to work in the browser (user logs in, sees consent screen), but the final step of exchanging the authorization code for tokens fails.
- The same error may appear during token refresh (invalid `refresh_token`).

## Root Cause

A mismatch in the encoding/decoding pipeline for the authorization code (or refresh token):

1. The redirect URL from the OAuth2 provider contains the `code` parameter URL-encoded (e.g., `code=abc%2Bdef`).
2. Code that extracts the code uses a URL parser's query parameter accessor (e.g., Go's `url.Query().Get("code")`) which **decodes** the value → `abc+def`.
3. The decoded value is then inserted into the POST body for the token endpoint via raw string concatenation **without re-encoding** → `&code=abc+def`.
4. The server receives `application/x-www-form-urlencoded` data where `+` means space, so it sees `code=abc def` — a corrupted code → `invalid_grant`.

Tokens commonly contain base64 characters (`+`, `/`, `=`) which are exactly the characters that get corrupted.

## Fix Pattern (Go)

Replace raw string concatenation in POST bodies with `url.Values` + `.Encode()`, which properly URL-encodes all parameter values.

### Before (broken):

```go
postData := strings.NewReader("client_id=" + clientID +
    "&redirect_uri=" + redirectURL +
    "&code=" + authCode +
    "&grant_type=authorization_code")
resp, err := http.Post(tokenURL, "application/x-www-form-urlencoded", postData)
```

### After (fixed):

```go
data := url.Values{
    "client_id":    {clientID},
    "redirect_uri": {redirectURL},
    "code":         {authCode},
    "grant_type":   {"authorization_code"},
}
resp, err := http.Post(tokenURL, "application/x-www-form-urlencoded",
    strings.NewReader(data.Encode()))
```

## Additional Fix: Authorization URL

Ensure the `redirect_uri` in the authorization URL is also properly encoded:

```go
// Before
"&redirect_uri=" + redirectURL

// After
"&redirect_uri=" + url.QueryEscape(redirectURL)
```

## Checklist

- [ ] Fix the authorization-code-to-token exchange POST body (`grant_type=authorization_code`).
- [ ] Fix the refresh-token POST body (`grant_type=refresh_token`) — same encoding bug applies.
- [ ] Fix the `redirect_uri` in the authorization URL (`url.QueryEscape`).
- [ ] Rebuild and re-test the full OAuth2 login flow.
