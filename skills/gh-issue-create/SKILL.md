---
name: gh-issue-create
description: "Crea o edita issues de GitHub con cuerpos Markdown que contienen backticks (`), bloques de código, comillas, etc. Usa este skill SIEMPRE que vayas a crear o editar un issue de GitHub cuyo body contenga caracteres especiales de shell como backticks, comillas dobles, backslashes, o bloques de código. NUNCA uses --body con heredocs inline."
user-invocable: true
---

# gh issue create/edit — Método seguro para cuerpos Markdown

## 🌐 Idioma: toda la salida hacia GitHub en INGLÉS

**Toda la salida publicada en GitHub debe estar en inglés**: títulos y cuerpos de
issues, comentarios, PRs, descripciones de release, etc. Esto aplica tanto a
`gh issue create` como a `gh issue edit` y a cualquier otra interacción con la
API de GitHub.

- Título del issue → **inglés**
- Cuerpo del issue → **inglés**
- Comentarios y ediciones → **inglés**

Solo se puede usar otro idioma si el usuario lo solicita explícitamente para un
issue concreto. Ante la duda, inglés.

## ⚠️ Regla de oro

**NUNCA uses `gh issue create --body "$(cat <<'EOF' ... EOF)"` ni `gh issue edit --body "..."`.**

El shell (bash) aplica una segunda ronda de escapes sobre el resultado de `$(...)`
cuando se usa como argumento de un comando, incluso con heredocs quoted (`<<'EOF'`).
Esto corrompe:

- Backticks: `` ` `` → `\``
- Comillas dobles: `"` → `\"`
- Secuencias como `\n` (en bloques de código Go) → `\\n`

El resultado es que el Markdown se ve roto en GitHub con backslashes espurios.

## ✅ Método correcto: `--body-file`

Escribe el cuerpo en un archivo temporal y pásalo con `--body-file`:

```bash
# 1. Escribir el body a un archivo temporal
cat > /tmp/issue_body.md <<'BODYEOF'
## Problem

The pattern `foo` is duplicated in `bar.go`:

```go
fmt.Printf("hello\n")
```
BODYEOF

# 2. Crear o editar el issue con --body-file
gh issue create --title "Fix duplication" --body-file /tmp/issue_body.md
gh issue edit 42 --body-file /tmp/issue_body.md

# 3. Limpiar
rm /tmp/issue_body.md
```

Con `--body-file`, `gh` lee el archivo directamente sin que el shell lo manipule.
Cualquier carácter (backticks, comillas, `\n`, `$`, etc.) se preserva tal cual.

## Crear desde un agente (Buffy)

Cuando un agente necesite crear un issue de GitHub, el flujo es:

1. **`write_file`** → escribe el body Markdown en `/tmp/issue_<num>.md`
2. **`basher`** → ejecuta `gh issue create --title "..." --body-file /tmp/issue_<num>.md`
3. **`basher`** → `rm /tmp/issue_<num>.md`

Si el issue ya existe y hay que editarlo, usar `gh issue edit <num> --body-file`.

Nunca usar `gh issue create --body "..."` ni `$(cat <<'EOF' ... EOF)` para el
parámetro `--body` — el shell siempre lo escapará incorrectamente.

## Verificación post-creación

Después de crear/editar, verifica que los backticks y bloques de código se vean
correctamente:

```bash
gh issue view <num> --json body --jq '.body' | head -10
```

Un body correcto muestra `` `foo` `` (no `\`foo\``) y `\n` (no `\\n`).
