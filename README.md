# headless-claude-code

Scripts and a reference guide for running Claude Code headlessly — in Docker containers, CI runners, cloud VMs, or orchestrated by another process.

Claude Code has a lot of undocumented friction in headless environments. This repo covers auth, onboarding bypass, tmux orchestration, root-user workarounds, and git auth without SSH agents or keychains.

## Scripts

### `scripts/cc-session.sh` — launch a session

```bash
./scripts/cc-session.sh <session-name> <working-dir>
```

Handles everything automatically:
- Finds or creates a non-root user (required for `--dangerously-skip-permissions`)
- Pre-seeds `.claude.json` to skip onboarding prompts
- Writes a launcher script (keeps token out of tmux scrollback)
- Creates the tmux session and launches CC
- Polls for and auto-accepts the bypass-permissions warning
- Waits until CC is at the prompt before returning

```bash
# Required
export CLAUDE_CODE_OAUTH_TOKEN="oat-..."

# Optional — wires git auth if set
export GITHUB_TOKEN="ghp-..."

./scripts/cc-session.sh my-session /path/to/repo
```

### `scripts/cc-prompt.sh` — send a prompt

```bash
# Inline text
./scripts/cc-prompt.sh my-session -c "fix the auth bug in api.py"

# From a file
./scripts/cc-prompt.sh my-session path/to/prompt.txt

# Wait for CC to finish before returning
./scripts/cc-prompt.sh my-session -c "run the test suite" --wait
```

Always uses `load-buffer`/`paste-buffer` — never `send-keys`. This is the critical difference. `send-keys` breaks on quotes, newlines, `$`, `!`, and shell metacharacters. `load-buffer`/`paste-buffer` treats content as raw text.

### `scripts/seed-config.py` — pre-seed `.claude.json`

```bash
# Seed for cwd
python3 scripts/seed-config.py

# Seed for a specific directory
python3 scripts/seed-config.py /path/to/repo

# Seed for a specific user's home
python3 scripts/seed-config.py /path/to/repo --home /home/ccuser
```

Merges into existing config — won't clobber other settings.

## Auth

CC checks auth in this order:

1. Cloud provider ambient credentials (AWS Bedrock, GCP Vertex)
2. `ANTHROPIC_AUTH_TOKEN`
3. `ANTHROPIC_API_KEY` (pay-per-token, no subscription features)
4. `apiKeyHelper` — executable that prints a token to stdout
5. `CLAUDE_CODE_OAUTH_TOKEN`
6. `/login` — interactive browser flow, unusable headless

For anything long-running, use `apiKeyHelper` with a refresh mechanism. For simpler setups, `CLAUDE_CODE_OAUTH_TOKEN` works until it expires.

## Container quick-start

```bash
export CLAUDE_CODE_OAUTH_TOKEN="oat-..."
export GITHUB_TOKEN="ghp-..."  # optional

./scripts/cc-session.sh my-session /workspace/my-repo
./scripts/cc-prompt.sh my-session -c "add tests for the auth module"

# Attach to watch
tmux attach -t my-session
```

## As an Astrid Skill

`SKILL.md` in this repo is structured to be loaded as an Astrid skill. Copy `SKILL.md` into your Astrid workspace skills directory to give Astrid headless CC knowledge.

## License

MIT
