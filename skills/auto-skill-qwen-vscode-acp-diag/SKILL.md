---
name: auto-skill-qwen-vscode-acp-diag
description: Diagnose and fix Qwen Code VS Code Companion plugin failures — ACP process exits with Electron/Chromium stderr warnings, ELECTRON_RUN_AS_NODE scrub bug, model/provider/auth mismatches
source: auto-skill
extracted_at: '2026-07-17T00:30:00.000Z'
---

# Diagnose & Fix Qwen Code VS Code Companion Plugin Failures

## When to use

When the Qwen Code VS Code sidebar shows:

```
Failed to connect to Qwen agent: Qwen ACP process exited unexpectedly (exit code: 0, signal: null)
CLI stderr: Warning: 'acp' is not in the list of known options, but still passed to Electron/Chromium.
Warning: 'channel' is not in the list of known options, but still passed to Electron/Chromium.
You can still use the chat UI, but messages won't be sent to AI.
```

## Root cause (primary)

The VS Code extension spawns the ACP agent using `process.execPath`, which in the VS Code extension host resolves to **`/usr/share/code/code`** — the VS Code Electron binary, not Node.js. The extension correctly sets `ELECTRON_RUN_AS_NODE=1` in the child's environment so Electron acts as Node.js. **However**, the bundled CLI (`chunks/gemini-TEFJZCIZ.js`) contains code that **prematurely deletes `ELECTRON_RUN_AS_NODE`** from `process.env` when `QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE=1` is present:

```javascript
// In gemini-TEFJZCIZ.js (bundled, both in extension and standalone CLI):
if ((argv.acp || argv.experimentalAcp) && process.env["QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE"] === "1") {
    delete process.env["ELECTRON_RUN_AS_NODE"];
    delete process.env["QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE"];
}
```

This runs **before** `cli-entry.js` spawns the actual ACP child process via `spawnSync(process.execPath, ...)`. Since `ELECTRON_RUN_AS_NODE` was deleted from `process.env`, the child process (another Electron binary) does not receive it, interprets `--acp` and `--channel` as Chromium flags, prints warnings, and exits immediately.

**Why this works from terminal:** When you run `qwen --acp` from the terminal, `process.execPath` is the bundled Node.js (`~/.local/lib/qwen-code/node/bin/node`), not an Electron binary. No `ELECTRON_RUN_AS_NODE` scrub is needed or harmful.

## Fix: remove the premature ELECTRON_RUN_AS_NODE scrub

Apply this fix to **both** locations:

### Location 1 — Extension's bundled CLI
```bash
# File: ~/.vscode/extensions/qwenlm.qwen-code-vscode-ide-companion-*/dist/qwen-cli/chunks/gemini-TEFJZCIZ.js
```

### Location 2 — Standalone CLI (if installed)
```bash
# File: ~/.local/lib/qwen-code/lib/chunks/gemini-TEFJZCIZ.js
```

**Python patching script** (creates `.backup` automatically):

```python
import shutil

filepath = '/path/to/gemini-TEFJZCIZ.js'
backup_path = filepath + '.backup'
shutil.copy2(filepath, backup_path)

with open(filepath, 'rb') as f:
    content = f.read()

old = (
    b'if ((argv.acp || argv.experimentalAcp) && '
    b'process.env["QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE"] === "1") {\n'
    b'    delete process.env["ELECTRON_RUN_AS_NODE"];\n'
    b'    delete process.env["QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE"];\n'
    b'  }'
)
new = b'// ELECTRON_RUN_AS_NODE scrub removed - needed for ACP child process'

content = content.replace(old, new, 1)
with open(filepath, 'wb') as f:
    f.write(content)
```

### Verify the fix

```bash
export ELECTRON_RUN_AS_NODE=1
export QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE=1
timeout 5 /usr/share/code/code /path/to/extension/dist/qwen-cli/cli.js --acp --channel=VSCode 2>/tmp/acp_test_stderr.txt
cat /tmp/acp_test_stderr.txt  # must be empty (no warnings)
```

**Expected:** stderr is empty, process stays alive until killed by timeout.

### After applying: reload VS Code

`Ctrl+Shift+P` → `Developer: Reload Window`

## Secondary diagnostics (if fix above doesn't resolve)

### Check VS Code Developer Tools console

`Help > Toggle Developer Tools` → Console tab. Look for the actual spawn command:

```
[ACP] Spawning command: /usr/share/code/code /path/to/cli.js --acp --channel=VSCode
```

Confirm `ELECTRON_RUN_AS_NODE` is in the environment by looking for `o.ELECTRON_RUN_AS_NODE="1"` in the extension code around the spawn call. The extension's `extension.cjs` sets it via comma operator in an `if` condition:

```javascript
if(o.ELECTRON_RUN_AS_NODE="1",o.QWEN_CODE_SCRUB_ELECTRON_RUN_AS_NODE="1",r.find(...))
```

### Validate API keys

```bash
# DeepSeek
curl -s -w "\n%{http_code}" https://api.deepseek.com/v1/models \
  -H "Authorization: Bearer $DEEPSEEK_API_KEY"

# Alibaba / ModelStudio Coding Plan
curl -s -w "\n%{http_code}" https://dashscope.aliyuncs.com/compatible-mode/v1/models \
  -H "Authorization: Bearer $BAILIAN_CODING_PLAN_API_KEY"
```

### Check `settings.json` model/provider alignment

- `model.name` must match a configured model in `modelProviders.openai[]`
- That model's `envKey` must have a corresponding entry in `env` with a valid API key
- `security.auth.selectedType` should be `"openai"` for BYOK providers

### Version alignment

Extension version: `cat ~/.vscode/extensions/qwenlm.qwen-code-vscode-ide-companion-*/package.json | grep '"version"'`

CLI version: `~/.local/lib/qwen-code/package.json` or `~/.local/lib/qwen-code.old/package.json`

Versions should match (e.g., both `0.19.11`).

## Symptom → cause quick reference

| Symptom | Likely cause |
|---------|-------------|
| `--acp` / `--channel` warnings in VS Code, stderr empty from terminal with `ELECTRON_RUN_AS_NODE=1` | **ELECTRON_RUN_AS_NODE scrub bug** — apply fix above |
| Same warnings **in terminal** even with `ELECTRON_RUN_AS_NODE=1` | Broken CLI or leftover Electron AppImage binaries |
| ACP process exits with code 0, no Electron warnings | Auth failure or model/provider mismatch |
| Extension version ≠ CLI version | Update both to match |
| CLI works from terminal but not from VS Code (different symptoms) | Check `settings.json` model/provider alignment |
