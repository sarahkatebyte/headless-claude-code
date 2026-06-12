# Headless Claude Code

Running Claude Code outside a desktop terminal — in Docker containers, CI runners, cloud VMs, or orchestrated by another process — is full of undocumented friction. This skill covers how to do it reliably.

Scripts referenced throughout this guide live in `scripts/` in this repo:
- `scripts/cc-session.sh` — launch a fully-configured CC session in tmux
- `scripts/cc-prompt.sh` — send a prompt to a running session
- `scripts/seed-config.py` — pre-seed `.claude.json` to bypass onboarding prompts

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

```bash
#!/bin/bash
# Example: reads from a vault CLI
your-vault-cli get anthropic-oauth-token
```

### `CLAUDE_CODE_OAUTH_TOKEN` for simpler setups

Set it as an env var and CC picks it up:

```bash
export CLAUDE_CODE_OAUTH_TOKEN="oat-..."
claude
```

Works in both `-p` and interactive mode. Main limitation: no auto-refresh. When the token expires, CC dies silently.

Caveat: first launch in interactive mode may still show the login method picker even with this set. Complete onboarding once manually, then subsequent launches skip it.

### One-time bootstrap with `setup-token`

If you have a browser somewhere (your laptop, a jump host):

```bash
# On the headless machine
claude setup-token
# Prints a URL. Open it in any browser, complete OAuth. Token saved to ~/.claude/.
```

Good for initial setup. For anything persistent, use `apiKeyHelper` with refresh logic.

### What not to use

- `ANTHROPIC_API_KEY` — works but bills per-token. Fine for CI with predictable volume, wrong for long interactive sessions.
- `/login` — requires a real browser. Hangs or errors in containers.

---

## First-Run Prompts

CC has several interactive prompts on first launch. In headless environments they block silently and the process just hangs.

### Pre-seed `.claude.json` to skip them

CC stores onboarding state in `$HOME/.claude.json`. Pre-populate it before launching:

```bash
python3 scripts/seed-config.py /path/to/working/dir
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

This kills: theme picker, welcome screen, trust dialog.

The one prompt that can't be pre-seeded: the `--dangerously-skip-permissions` safety warning. Always shows. Auto-accept it via tmux after launch (see Section 3).

### Why not `-p` mode?

`claude -p "prompt"` looks ideal for headless but has real limits:

- Buffers ALL output until completion — no streaming, no visibility into progress
- No session continuity — each invocation is a fresh context
- No mid-flight corrections

Interactive mode in tmux gives you streaming output, persistent session, and the ability to inject follow-up prompts. Use `-p` only for genuine one-shots.

---

## tmux Orchestration

For persistent headless sessions, tmux is the right primitive.

### Prompt injection: `load-buffer` + `paste-buffer`, not `send-keys`

This is the most important pattern. `send-keys` breaks on quotes, newlines, `$`, `!`, and shell metacharacters. Don't use it for arbitrary text.

```bash
# Correct — works with any content
echo "Your prompt with 'quotes' and $variables" > /tmp/prompt.txt
tmux load-buffer /tmp/prompt.txt
tmux paste-buffer -t session_name
tmux send-keys -t session_name Enter

# Wrong — breaks on anything non-trivial
tmux send-keys -t session_name "fix the auth bug in api.py" Enter
```

`send-keys` is fine for simple keypresses (`Enter`, `Y`, `Down`). Not for prompt content.

### Reading output: `capture-pane`

```bash
# Last 50 lines
tmux capture-pane -t session_name -p -S -50

# Full scrollback to file
tmux capture-pane -t session_name -p -S - > /tmp/output.txt
```

### Session lifecycle

```bash
# Create detached session
tmux new-session -d -s my-session -c /path/to/repo

# Kill when done
tmux kill-session -t my-session

# List sessions
tmux list-sessions
```

### Use `scripts/cc-session.sh` for everything

The launcher script handles: auth, non-root user, onboarding bypass, git token setup, and auto-accepting the bypass-permissions warning. Zero manual steps.

```bash
./scripts/cc-session.sh <session-name> <working-dir>
```

And `scripts/cc-prompt.sh` for sending prompts:

```bash
./scripts/cc-prompt.sh <session-name> -c "fix the bug in auth.py"
./scripts/cc-prompt.sh <session-name> path/to/prompt-file.txt
```

---

## Root User

Containers often run as root. CC refuses `--dangerously-skip-permissions` as root (UID 0). This is intentional.

```
Error: --dangerously-skip-permissions cannot be used as root
```

### Switch to any non-root user

CC only checks `uid == 0`. Any non-root uid works, regardless of username or whether the user has a home directory set up.

```bash
# Find existing non-root users
grep -E '/bin/(ba)?sh$' /etc/passwd | grep -v '^root:'

# Create one if none exist
useradd -m ccuser

# Switch and launch
su -s /bin/bash ccuser -c '
  export PATH="/path/to/node-or-bun/bin:$PATH"
  export HOME=/home/ccuser
  export CLAUDE_CODE_OAUTH_TOKEN="your-token"
  claude --dangerously-skip-permissions
'
```

Always set `HOME` explicitly after `su`. Some containers default it wrong, and CC stores config in `$HOME/.claude` and `$HOME/.claude.json`.

### Alternative: `--settings` with `permissions.allow`

If you can't switch users, pre-approve tools in a settings file:

```json
{
  "permissions": {
    "allow": ["Bash(*)", "Read(*)", "Write(*)", "Edit(*)"]
  }
}
```

Pass via `claude --settings /path/to/settings.json`. Functionally equivalent to skip-permissions, works as root. Only in trusted environments.

---

## Git Auth in Containers

No SSH agents. No keychains. Handle it explicitly.

### HTTPS with token in remote URL

```bash
git remote set-url origin "https://x-access-token:${TOKEN}@github.com/org/repo.git"
```

Works with GitHub App tokens, PATs, and fine-grained tokens.

### Refresh before push

GitHub App tokens expire (usually 1 hour). For long sessions:

```bash
TOKEN=$(your-refresh-command)
git remote set-url origin "https://x-access-token:${TOKEN}@github.com/org/repo.git"
git push origin HEAD
```

Build the refresh into your launcher or run it before CC tries to push.

### `gh` CLI auth

If `gh` is installed:

```bash
export GITHUB_TOKEN="your-token"
gh auth setup-git  # configures git credential helper
```

### What doesn't work

- SSH keys — no `ssh-agent` in most containers, mounting keys is a security risk
- macOS Keychain — not available
- Git Credential Manager — no backing store
- `git credential-store` — writes plaintext to disk

---

## `--settings` Behavior

`--settings` deep-merges on top of `~/.claude/settings.json`, it does not replace it.

This means:
- Your `apiKeyHelper` in `--settings` overrides the one in the user settings file
- Hooks from `~/.claude/settings.json` are preserved
- `permissions.allow` arrays are merged, not replaced

Useful pattern: keep repo-level config in `~/.claude/settings.json` (hooks, tool configs), overlay auth-only settings via `--settings` at launch time.

---

## Common Failure Modes

| Symptom | Cause | Fix |
|---|---|---|
| CC hangs on launch | First-run onboarding prompts | Pre-seed `.claude.json` with `hasCompletedOnboarding` + `hasTrustDialogAccepted` |
| CC hangs on launch | No valid auth token | Set `apiKeyHelper`, `CLAUDE_CODE_OAUTH_TOKEN`, or run `setup-token` |
| "cannot be used as root" | `--dangerously-skip-permissions` as root | `su` to any non-root user, or use `--settings` with `permissions.allow` |
| Git push fails: 401 | Token expired | Refresh token and update remote URL |
| Git push fails: 403 | Token lacks permissions | Check scopes — need `contents:write` |
| Prompt text mangled | `send-keys` on complex text | Use `load-buffer` + `paste-buffer` |
| `-p` mode: no output for minutes | Print mode buffers everything | Use interactive mode in tmux |
| CC asks for login mid-session | OAuth token expired | Use `apiKeyHelper` with refresh logic |
| `tmux: command not found` | Container restarted | Install tmux in your launcher script |

---

## Container Checklist

```
□ Auth: CLAUDE_CODE_OAUTH_TOKEN or apiKeyHelper configured
□ Onboarding: ~/.claude.json pre-seeded (hasCompletedOnboarding + hasTrustDialogAccepted)
□ User: running as non-root for --dangerously-skip-permissions
□ Bypass warning: auto-accepted via tmux send-keys Down+Enter after launch
□ tmux: installed in launcher (won't persist across restarts)
□ Prompts: injected via load-buffer/paste-buffer, not send-keys
□ Git: token in remote URL, refresh mechanism in place for long sessions
□ Monitoring: capture-pane for output
```
