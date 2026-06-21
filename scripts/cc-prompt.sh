#!/bin/bash
# cc-prompt <session> <file>      — send file contents as a prompt
# cc-prompt <session> -c "text"   — send inline text as a prompt
# cc-prompt <session> --wait      — wait for CC to finish before returning
#
# Always uses load-buffer/paste-buffer, never send-keys.
# send-keys breaks on quotes, newlines, $, and shell metacharacters.
#
# Optional env vars:
#   CC_WAIT_TIMEOUT   — seconds to wait in --wait mode (default: 120)
#   CC_WAIT_INTERVAL  — polling interval in seconds (default: 2)
#
set -euo pipefail

SESSION_NAME="${1:?Usage: cc-prompt <session> (-c 'text' | file) [--wait]}"
shift

CC_WAIT_TIMEOUT="${CC_WAIT_TIMEOUT:-120}"
CC_WAIT_INTERVAL="${CC_WAIT_INTERVAL:-2}"

WAIT=false
PROMPT_FILE=""
CLEANUP=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wait)
      WAIT=true
      shift
      ;;
    -c)
      shift
      PROMPT_FILE=$(mktemp /tmp/.cc-prompt-XXXXXX.txt)
      printf '%s' "$1" > "$PROMPT_FILE"
      CLEANUP=true
      shift
      ;;
    *)
      PROMPT_FILE="$1"
      shift
      ;;
  esac
done

if [ -z "$PROMPT_FILE" ]; then
  echo "ERROR: no prompt provided" >&2
  exit 1
fi

if [ ! -f "$PROMPT_FILE" ]; then
  echo "ERROR: file not found: $PROMPT_FILE" >&2
  exit 1
fi

# Verify session exists
if ! tmux has-session -t "$SESSION_NAME" 2>/dev/null; then
  echo "ERROR: no tmux session named '$SESSION_NAME'" >&2
  echo "Start one with: ./scripts/cc-session.sh $SESSION_NAME /path/to/repo" >&2
  exit 1
fi

# Inject prompt via load-buffer/paste-buffer (safe for any content)
tmux load-buffer "$PROMPT_FILE"
tmux paste-buffer -t "$SESSION_NAME"
sleep 0.3
tmux send-keys -t "$SESSION_NAME" Enter

[ "$CLEANUP" = true ] && rm -f "$PROMPT_FILE"

if [ "$WAIT" = true ]; then
  echo "[cc-prompt] Prompt sent. Waiting for CC to finish (timeout: ${CC_WAIT_TIMEOUT}s)..."

  MAX_POLLS=$(( CC_WAIT_TIMEOUT / CC_WAIT_INTERVAL ))
  DONE=false

  for i in $(seq 1 "$MAX_POLLS"); do
    OUTPUT=$(tmux capture-pane -t "$SESSION_NAME" -p -S -10 2>/dev/null || true)

    # CC is idle when it shows its prompt indicators without active work signals
    IS_IDLE=false
    IS_BUSY=false

    echo "$OUTPUT" | grep -qE "What would you like|esc to interrupt|\? for shortcuts|bypass permissions" && IS_IDLE=true
    echo "$OUTPUT" | grep -qE "Thinking|Running|\.\.\.|\bworking\b" && IS_BUSY=true

    if [ "$IS_IDLE" = true ] && [ "$IS_BUSY" = false ]; then
      DONE=true
      break
    fi

    sleep "$CC_WAIT_INTERVAL"
  done

  if [ "$DONE" = true ]; then
    echo "[cc-prompt] Done."
  else
    echo "[cc-prompt] WARNING: CC did not reach idle state after ${CC_WAIT_TIMEOUT}s"
    echo "[cc-prompt] Tip: set CC_WAIT_TIMEOUT=300 for long-running tasks"
  fi
fi
