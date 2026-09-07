---
name: auto-skill-cgo-security-review
description: Review C code in Go+CGo projects for memory safety bugs — specifically heap buffer overflows from off-by-one malloc and uninitialized pointers used as snprintf targets
source: auto-skill
extracted_at: '2026-06-27T22:03:09.986Z'
---

# CGo Security Review: Memory Safety in C Helper Code

## When to use

When a Go project has C helper files (`.c`, `.h`) compiled via CGo, especially:
- After making changes to the C code
- When debugging crashes, hangs, or corrupted output that only occur with CGO enabled
- As a pre-PR safety check on any modified `.c` file in the repo

## Two classic bugs to look for

### 1. Heap buffer overflow from off-by-one malloc

**Pattern:** `malloc(len)` followed by writing the null terminator at position `len`:

```c
// ❌ Bug: allocates len bytes, writes null at position len (off by one)
char *host = malloc(len);
strncpy(host, src, len);
host[len] = '\0';   // writes past the allocated buffer!
```

**Why it's wrong:** An array of `len` bytes has valid indices `0..len-1`. Writing `host[len]` corrupts the heap. This is a classic off-by-one heap overflow.

**Fix:** Always allocate `+1` for the null terminator:

```c
// ✅ Fixed
char *host = malloc(len + 1);
strncpy(host, src, len);
host[len] = '\0';   // now writes inside the buffer
```

### 2. Uninitialized pointer used as snprintf target

**Pattern:** Declaring `char *ptr;` without allocating memory, then using it as the write target of `snprintf` (or `sprintf`, `strcpy`):

```c
// ❌ Bug: reason points to garbage
char *reason;
switch (errors) {
case SOME_CASE:
    reason = "literal string";  // OK for literals
    break;
default:
    snprintf(reason, 256, ...); // writes to garbage address → UB!
}
```

**Why it's wrong:** `char *reason;` on the stack contains whatever bytes happen to be there. When execution hits the `default` case, `snprintf` writes 256 bytes to that random address. This is undefined behavior — could crash, corrupt memory, or be exploitable.

**Fix:** Use a stack-allocated array and `snprintf` for all cases:

```c
// ✅ Fixed: stack buffer always writable
char reason[256];
switch (errors) {
case SOME_CASE:
    snprintf(reason, sizeof(reason), "literal string");
    break;
default:
    snprintf(reason, sizeof(reason), "Multiple failures (%d)", errors);
}
```

**Alternative minimal fix (user preference):** When most cases use string literals and only the `default` case needs `snprintf`, keep the original `char *reason` for literal cases and use a `static` buffer inside the `default` block only:

```c
// ✅ Minimal fix: char *reason stays, only default case gets a buffer
char *reason;
switch (errors) {
case SOME_CASE:
    reason = "literal string";
    break;
default: {
    static char buf[256];
    snprintf(buf, sizeof(buf), "Multiple failures (%d) - ...", errors);
    reason = buf;
    break;
}
}
```

The `static` buffer lives for the entire program execution, so the pointer remains valid after the block exits. This preserves diagnostic `snprintf` output with only 3 extra lines.

**Consistency rule:** When converting from `char *` literals to `snprintf`, convert ALL case arms uniformly. Never mix `x = "str"` (literal assignment) with `snprintf(x, ...)` on the same variable — it obscures which paths use which approach.

## Verification

After fixing:

```bash
make                    # builds with CGO enabled
go test ./...           # if integration tests exist
```

For the specific project `onedriver`: `go test ./fs/graph/ -v -count=1` (requires `.auth_tokens.json` with valid tokens).
