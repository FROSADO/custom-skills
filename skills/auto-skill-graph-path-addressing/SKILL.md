---
name: auto-skill-graph-path-addressing
description: Build and debug Microsoft Graph item URLs that mix path-based (":") addressing with actions — the double-":/" bug (HTTP 400 "Resource not found for the segment 'root:'"), how to address a child file of an ItemPath/ItemID folder, and the escaping rules (url.PathEscape leaves "&" unescaped, escape per path segment)
source: auto-skill
extracted_at: '2026-09-05T00:00:00.000Z'
---

# Microsoft Graph path addressing: building child-item URLs (onecloudriver)

## When to use

Whenever you build or debug a onecloudriver Graph request URL that addresses an
item **by path** (`ItemPath`, `/me/drive/root:/...`) combined with an action
(`/content`, `/createUploadSession`, `/children`), or you see errors like:

```
graph error HTTP 400: [BadRequest] Resource not found for the segment 'root:'.
```

Real case: issue #142 (`onecloudriver upload --path /Documents` failed while
`--id` and `list/info/mkdir --path` worked).

## Core mental model (the whole lesson)

Microsoft Graph path-based addressing uses `:` as a **separator that closes an
address**. Two different operations must NOT be confused:

| What you want | Correct URL |
|---|---|
| Navigate an **action of a folder** you addressed by path | `/me/drive/root:/Documents:/children` (folder address, then `:/` + action) |
| Address a **child file** of that folder | `/me/drive/root:/Documents/photo.jpg` (child is a plain extra path segment) |
| Upload the child file's content | `/me/drive/root:/Documents/photo.jpg:/content` (child address, then `:/content`) |

The classic bug: taking `parent.ResourcePath()` (already `/me/drive/root:/Documents`)
and concatenating `+ ":/" + fileName`. That produces the **double** `:/`:
`/me/drive/root:/Documents:/photo.jpg`, which Graph parses as a bad segment and
rejects with HTTP 400 "Resource not found for the segment 'root:'".

`WithAction(resource, action)` (`internal/graph/client.go`) is safe to use on a
**folder** resource path (`/me/drive/root:/Docs:/children` is valid) — the bug
only appears when you try to smuggle a child *file name* into that concatenation.

## The correct pattern (what the fix looks like)

Build the child address per parent kind, then let `WithAction` append the action:

```go
// upload.go — helper extracted in issue #142.
func uploadItemResourcePath(parent Resource, fileName string) (string, error) {
	switch p := parent.(type) {
	case ItemID:
		// Legacy, works: /me/drive/items/<id>:/<file> (ID + ":/" + child)
		return ResourcePathByID(string(p)) + ":/" + url.PathEscape(fileName), nil
	case ItemPath:
		// folder path already ends in ":/..." → append the file as a plain
		// segment: /me/drive/root:/<folder>/<file>  (NOT folder + ":/" + file)
		return ResourcePathByPath(string(p) + "/" + fileName), nil
	default:
		return "", fmt.Errorf("unsupported parent resource type %T", parent)
	}
}

// caller:
resourcePath, err := uploadItemResourcePath(parent, fileName)
reqURL := cli.URL(WithAction(resourcePath, "content"), nil) // → ...photo.jpg:/content
```

- **Never** branch on `strings.Contains(resource, ":")` to guess the kind — an
  `ItemID` can legitimately contain `:`. Always `type switch` on `ItemID` vs
  `ItemPath`.
- Adding an `error` return for the `default` (unreachable) branch is good, but
  you must **cover it in tests** (a fake `Resource` that passes `validateResource`
  but is neither type) or the `if err != nil` lines in callers drop coverage.
- Keep the `ItemID` URL byte-identical when you refactor; it already works and
  has server-side meaning.

## Escaping rules (Go stdlib + onecloudriver helpers)

`internal/graph/client.go` helpers you should reuse instead of hand-rolling:
`ResourcePathByID`, `ResourcePathByPath`, `normalizePath`, `escapePathSegments`
(escapes each segment, preserving `/`), `WithAction`.

`url.PathEscape` behaviour (verified empirically):
- space → `%20`, parens → `%281%29`, non-ASCII/unicode → UTF-8 `%XX` sequences.
- `&` is **NOT escaped** (`a&b` stays `a&b`), and `/` IS escaped to `%2F`.
- Consequence: escape **per path segment**; never `PathEscape` a whole path or
  you will escape the `/` separators too.

## TDD / regression lessons from issue #142

1. Existing tests can **encode the bug** as expected behaviour. Before the fix,
   `internal/graph/upload_test.go` (`by Path` case) asserted the buggy URL
   `/me/drive/root:/Documentos:/archivo.txt:/content` — that's why CI was green.
   When fixing a URL-construction bug, **grep the test assertions** for the old
   pattern (`grep -rn ':/[^ "]*:/[^ "]*' internal/graph/*_test.go`) and run the
   **whole package** tests, not just your new ones.
2. Distinguish valid folder-action URLs in other tests
   (`root:/Docs:/children`, `root:/Docs:/content` for the *folder* — correct)
   from the invalid child-file double-`:/` you are removing. Only update the ones
   that actually concatenated a file name.
3. Regression tests should assert the **exact request path** on a mock server
   (e.g. `PUT /me/drive/root:/Documents/photo.jpg:/content`), mirroring the
   existing `ItemID` tests in `internal/graph/upload_download_test.go`.

## Verification / coverage

```bash
go test ./internal/graph/... -count=1 -race -short -timeout 120s
go test ./internal/graph/ -count=1 -coverprofile=/tmp/c.out && \
  go tool cover -func=/tmp/c.out | tail -1   # internal/graph stayed 91.0% → 91.4%
golangci-lint run ./...                        # make lint-all
golangci-lint run -c .golangci-security.yml --new-from-rev=HEAD~1 ./...  # Security job
gosec -quiet -severity=high ./... && govulncheck ./...
```

The 91.4% total was reached by covering every new branch: root path `ItemPath("/")`,
nested `/a/b`, per-segment escaping, unsupported-type `default`, and the two
caller error paths (`UploadItem`/`UploadItemStream` with a fake `Resource`).
