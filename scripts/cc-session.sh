#!/bin/bash
# cc-session <name> <working-dir> [-- claude-args...]
#
# Launch a Claude Code session in tmux with zero manual steps.
# Handles: auth, non-root user, onboarding bypass, git token, bypass-permissions warning.
#
# Usage:
#   ./scripts/cc-session.sh my-session /path/to/repo
#   ./scripts/cc-session.sh my-session /path/to/repo -- --model claude-opus-4-5
#
# Required env vars:
#   CLAUDE_CODE_OAUTH_TOKEN  — or configure apiKeyHelper in settings.json instead
#   GITHUB_TOKEN             — optional, used for git auth if set
#
set -euo pipefail

SESSION_NAME="${1:?Usage: cc-session <name> <working-dir>}"
WORK_DIR="${2:?Usage: cc-session <name> <working-dir>}"
shift 2

# Collect any extra args after --
CLAUDE_ARGS="--dangerously-skip-permissions"
if [ "${1:-}" = "--" ]; then
  shift
  CLAUDE_ARGS="$CLAUDE_ARGS $*"
fi

# Install tmux if missing (containers lose it on restart)
if ! command -v tmux &>/dev/null; then
  echo "[cc-session] tmux not found, installing..."
  apt-get install -y -qq tmux 2>/dev/null || brew install tmux 2>/dev/null || {
    echo "[cc-session] ERROR: could not install tmux"
    exit 1
  }
fi

# Find or create a non-root user (CC refuses --dangerously-skip-permissions as root)
CC_USER=""
if [ "$(id -u)" -eq 0 ]; then
  CC_USER=$(grep -E '/bin/(ba)?sh$' /etc/passwd | grep -v '^root:' | head -1 | cut -d: -f1 || true)
  if [ -z "$CC_USER" ]; then
    echo "[cc-session] No non-root user found, creating ccuser..."
    useradd -m ccuser
    CC_USER="ccuser"
  fi
  CC_HOME=$(eval echo "~$CC_USER")
else
  CC_USER="$(whoami)"
  CC_HOME="$HOME"
fi

echo "[cc-session] Running as: $CC_USER (home: $CC_HOME)"

# Pre-seed .claude.json to bypass onboarding prompts
mkdir -p "$CC_HOME"
python3 - "$CC_HOME" "$WORK_DIR" << 'PYEOF'
import json, sys, os
home, work_dir = sys.argv[1], sys.argv[2]
config_path = os.path.join(home, ".claude.json")
config = {}
if os.path.exists(config_path):
    try:
        with open(config_path) as f:
            config = json.load(f)
    except Exception:
        pass
config["hasCompletedOnboarding"] = True
config.setdefault("projects", {})[work_dir] = {"hasTrustDialogAccepted": True}
with open(config_path, "w") as f:
    json.dump(config, f, indent=2)
print(f"[cc-session] Seeded {config_path}")
PYEOF

if [ "$(id -u)" -eq 0 ]; then
  chown -R "$CC_USER:$CC_USER" "$CC_HOME/.claude.json" 2>/dev/null || true
  [ -d "$CC_HOME/.claude" ] && chown -R "$CC_USER:$CC_USER" "$CC_HOME/.claude" 2>/dev/null || true
fi

# Write launcher script (keeps token out of tmux scrollback)
LAUNCHER=$(mktemp /tmp/.cc-launch-XXXXXX.sh)
cat > "$LAUNCHER" << EOF
#!/bin/bash
export HOME=$CC_HOME
export PATH="\${PATH}"
${CLAUDE_CODE_OAUTH_TOKEN:+export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN"}
${GITHUB_TOKEN:+export GITHUB_TOKEN="$GITHUB_TOKEN"}
${GITHUB_TOKEN:+git -C "$WORK_DIR" remote set-url origin "https://x-access-token:${GITHUB_TOKEN}@github.com/\$(git -C "$WORK_DIR" remote get-url origin | sed 's|.*github.com[:/]||')" 2>/dev/null || true}
cd "$WORK_DIR"
exec claude $CLAUDE_ARGS
EOF
chmod +x "$LAUNCHER"

# Kill existing session with the same name if it exists
tmux kill-session -t "$SESSION_NAME" 2>/dev/null || true

# Create session
tmux new-session -d -s "$SESSION_NAME" -c "$WORK_DIR"
sleep 0.5

# Launch CC (switch user if we're root)
if [ "$(id -u)" -eq 0 ]; then
  tmux send-keys -t "$SESSION_NAME" "su -s /bin/bash $CC_USER -c $LAUNCHER" Enter
else
  tmux send-keys -t "$SESSION_NAME" "$LAUNCHER" Enter
fi

echo "[cc-session] Waiting for CC to start..."

# Poll for bypass-permissions warning and auto-accept
for i in $(seq 1 30); do
  OUTPUT=$(tmux capture-pane -t "$SESSION_NAME" -p 2>/dev/null || true)
  if echo "$OUTPUT" | grep -q "Yes, I accept\|I accept responsibility"; then
    sleep 0.5
    tmux send-keys -t "$SESSION_NAME" Down
    sleep 0.3
    tmux send-keys -t "$SESSION_NAME" Enter
    echo "[cc-session] Accepted bypass-permissions warning"
    break
  fi
  sleep 1
done

# Poll for ready state (CC is at the prompt)
READY=false
for i in $(seq 1 30); do
  OUTPUT=$(tmux capture-pane -t "$SESSION_NAME" -p 2>/dev/null || true)
  if echo "$OUTPUT" | grep -qE "bypass permissions|What would you like|>"; then
    READY=true
    break
  fi
  sleep 1
done

rm -f "$LAUNCHER"

if [ "$READY" = true ]; then
  echo "[cc-session] Session '$SESSION_NAME' ready at $WORK_DIR"
  echo "[cc-session] Attach: tmux attach -t $SESSION_NAME"
  echo "[cc-session] Send prompt: ./scripts/cc-prompt.sh $SESSION_NAME -c 'your prompt'"
else
  echo "[cc-session] WARNING: session may not be fully ready — check: tmux attach -t $SESSION_NAME"
fi
