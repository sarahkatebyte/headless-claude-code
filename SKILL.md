---
name: "Headless Claude Code"
description: "Scripts and reference guide for running Claude Code headlessly — in Docker containers, CI runners, cloud VMs, or orchestrated by another process. Covers auth, onboarding bypass, tmux orchestration, root-user workarounds, and git auth."
---

Running Claude Code outside a desktop terminal — in Docker containers, CI runners, cloud VMs, or orchestrated by another process — is full of undocumented friction. This skill covers how to do it reliably.

Scripts live in `scripts/` at the repo root:
- `cc-session.sh` — launch a fully-configured CC session in tmux
- `cc-prompt.sh` — send a prompt to a running session
- `seed-config.py` — pre-seed `.claude.json` to bypass onboarding prompts

---

## Auth

CC tries auth strategies in a fixed priority order. Knowing this chain is the whole game for headless.

### Priority (highest to lowest)

1. Cloud provider ambient credentials (AWS Bedrock, GCP Vertex — auto-detected)
2. `ANTHROPIC_AUTH_TOKEN` — raw bearer token
3. `ANTHROPIC_API_KEY` — direct API key, pay-per-token
4. `apiKeyHelper` — executable that prints a token to stdout
5. `CLAUDE_CODE_OAUTH_TOKEN` — OAuth token (Pro/Team subscription)
6. `/login` — interactive browser OAuth, unusable headless

### Use `apiKeyHelper` for anything long-running

Point CC at a script that returns a valid token on demand. CC calls it whenever it needs one, so token rotation is automatic.

```json
{
  "apiKeyHelper": "/path/to/your-token-script.sh"
}
```

Pass via `claude --settings /path/to/settings.json`. The script must:
- Print one token to stdout
- Exit 0 on success
- Be executable (`chmod +x`)

### `CLAUDE_CODE_OAUTH_TOKEN` for simpler setups

Set it as an env var:

```bash
export CLAUDE_CODE_OAUTH_TOKEN="oat-..."
claude
```

Works in both `-p` and interactive mode. No auto-refresh — when the token expires, CC dies silently.

First launch in interactive mode may still show the login picker even with this set. Complete onboarding once manually, then skip it.

### One-time bootstrap with `auth login`

```bash
claude auth login
# Prints a URL — open in any browser, complete OAuth. Token saved to ~/.claude/.
```

Good for initial setup. For persistent environments, use `apiKeyHelper` with refresh logic.

### What not to use

- `ANTHROPIC_API_KEY` — pay-per-token. Fine for CI with predictable volume, wrong for long interactive sessions.
- `/login` — requires a real browser. Hangs in containers.

---

## First-Run Prompts

CC has interactive prompts on first launch that block silently in headless environments.

### Pre-seed `.claude.json` to skip them

```bash
# From the repo
python3 ./scripts/seed-config.py /path/to/working/dir
```

Or inline:

```python
import json, os

config = {
    "hasCompletedOnboarding": True,
    "projects": {
        "/workspace/your-repo": {
            "hasTrustDialogAccepted": True
        }
    }
}

with open(os.path.expanduser("~/.claude.json"), "w") as f:
    json.dump(config, f, indent=2)
```

Kills: theme picker, welcome screen, trust dialog.

The one prompt that can't be pre-seeded: the `--dangerously-skip-permissions` safety warning. Always shows. Auto-accept via tmux after launch.

### Why not `-p` mode?

`claude -p "prompt"` has real limits:

- Buffers ALL output until completion — no streaming
- No session continuity — fresh context each time
- No mid-flight corrections

Interactive mode in tmux is better for anything beyond genuine one-shots.

---

## tmux Orchestration

### Prompt injection: `load-buffer` + `paste-buffer`, not `send-keys`

`send-keys` breaks on quotes, newlines, `$`, `!`, and shell metacharacters. Never use it for prompt content.

```bash
# Correct
echo "Your prompt with 'quotes' and $variables" > /tmp/prompt.txt
tmux load-buffer /tmp/prompt.txt
tmux paste-buffer -t session_name
tmux send-keys -t session_name Enter

# Wrong
tmux send-keys -t session_name "fix the auth bug" Enter
```

`send-keys` is fine for simple keypresses (`Enter`, `Y`, `Down`). Not for arbitrary text.

### Reading output

```bash
# Last 50 lines
tmux capture-pane -t session_name -p -S -50

# Full scrollback
tmux capture-pane -t session_name -p -S - > /tmp/output.txt
```

### Detecting idle state

CC's TUI shows these strings when idle/ready for input:

```bash
OUTPUT=$(tmux capture-pane -t session_name -p -S -10)
echo "$OUTPUT" | grep -qE "What would you like|esc to interrupt|\? for shortcuts"
```

Avoid matching `Human:` — that's the old conversational API format, not CC's terminal UI. If CC's prompt chrome changes, stale patterns silently time out instead of detecting idle. `esc to interrupt` and `? for shortcuts` are stable CC TUI indicators.

### Use the scripts for everything

```bash
export CLAUDE_CODE_OAUTH_TOKEN="oat-..."
export GITHUB_TOKEN="ghp-..."  # optional

./scripts/cc-session.sh my-session /path/to/repo
./scripts/cc-prompt.sh my-session -c "fix the auth bug"
./scripts/cc-prompt.sh my-session -c "run tests" --wait
```

---

## Root User

CC refuses `--dangerously-skip-permissions` as root (UID 0).

```
Error: --dangerously-skip-permissions cannot be used as root
```

### Switch to any non-root user

CC only checks `uid == 0`. Any non-root uid works.

```bash
grep -E '/bin/(ba)?sh$' /etc/passwd | grep -v '^root:'  # find existing
useradd -m ccuser  # create if needed

su -s /bin/bash ccuser -c '
  export HOME=/home/ccuser
  export CLAUDE_CODE_OAUTH_TOKEN="your-token"
  claude --dangerously-skip-permissions
'
```

Always set `HOME` explicitly after `su`. CC stores config in `$HOME/.claude` and `$HOME/.claude.json`.

### Alternative: `--settings` with `permissions.allow`

If you can't switch users:

```json
{
  "permissions": {
    "allow": ["Bash(*)", "Read(*)", "Write(*)", "Edit(*)"]
  }
}
```

Passed via `claude --settings /path/to/settings.json`. Works as root. Trusted environments only.

---

## Git Auth in Containers

No SSH agents. No keychains. Handle it explicitly.

### HTTPS with token in remote URL

```bash
git remote set-url origin "https://x-access-token:${TOKEN}@github.com/org/repo.git"
```

Works with GitHub App tokens, PATs, fine-grained tokens. GitHub App tokens expire (usually 1 hour) — refresh before push.

### `gh` CLI

```bash
export GITHUB_TOKEN="your-token"
gh auth setup-git
```

### What doesn't work

- SSH keys (no agent, mounting keys is a security risk)
- macOS Keychain
- Git Credential Manager

---

## `--settings` Behavior

`--settings` deep-merges on top of `~/.claude/settings.json`, it doesn't replace it. `apiKeyHelper` in `--settings` overrides the user-level one. `permissions.allow` arrays merge, not replace. Hooks from the user settings file are preserved.

---

## Common Failure Modes

| Symptom | Cause | Fix |
|---|---|---|
| CC hangs on launch | First-run onboarding prompts | Pre-seed `.claude.json` with `hasCompletedOnboarding` + `hasTrustDialogAccepted` |
| CC hangs on launch | No valid auth token | Set `apiKeyHelper`, `CLAUDE_CODE_OAUTH_TOKEN`, or run `setup-token` |
| "cannot be used as root" | `--dangerously-skip-permissions` as root | `su` to non-root, or use `--settings` with `permissions.allow` |
| Git push fails: 401 | Token expired | Refresh token, update remote URL |
| Git push fails: 403 | Token lacks permissions | Check scopes — need `contents:write` |
| Prompt text mangled | `send-keys` on complex text | Use `load-buffer` + `paste-buffer` |
| `-p` mode: no output for minutes | Print mode buffers everything | Use interactive mode in tmux |
| CC asks for login mid-session | OAuth token expired | Use `apiKeyHelper` with refresh logic |
| `tmux: command not found` | Container restarted | Install tmux in your launcher script |

---

## Container Checklist

```
□ Auth: CLAUDE_CODE_OAUTH_TOKEN or apiKeyHelper configured
□ Onboarding: ~/.claude.json pre-seeded
□ User: running as non-root for --dangerously-skip-permissions
□ Bypass warning: auto-accepted via tmux send-keys Down+Enter
□ tmux: installed in launcher
□ Prompts: injected via load-buffer/paste-buffer
□ Git: token in remote URL, refresh mechanism for long sessions
□ Monitoring: capture-pane for output
```
