#!/usr/bin/env bash
# Live introspection of an in-flight swebench run.
#
# Usage: scripts/watch.sh [orchestrator-workdir]
#
# With no arg: auto-discovers the most recently modified workdir under
# $TMPDIR/swebench-orch-* (macOS) or /tmp/swebench-orch-*.
#
# What it shows, refreshed every 3 seconds:
#   - Pi process status (alive? CPU%? rss?). High CPU = thinking/running
#     tools. ~0% = blocked waiting on the model API.
#   - Tail of trace.jsonl — the live Pi event stream (JSON-lines).
#   - git status + git diff in the worktree — files Pi is touching.

set -u

discover_workdir() {
  # macOS uses /var/folders/XX/YYYY/T/...   (two segments before T)
  # Linux typically uses /tmp/...
  # Note: bash globs don't cross `/`, so we need explicit depth.
  ls -dt \
    /var/folders/*/*/T/swebench-orch-*/pi-* \
    /tmp/swebench-orch-*/pi-* \
    2>/dev/null \
    | head -1
}

PI_WORKTREE=${1:-$(discover_workdir)}
if [ -z "$PI_WORKTREE" ] || [ ! -d "$PI_WORKTREE" ]; then
  echo "No active swebench worktree found." >&2
  echo "Pass the path explicitly: scripts/watch.sh <orchestrator-workdir>/pi-<instance>" >&2
  exit 1
fi

ORCH_WORKDIR=$(dirname "$PI_WORKTREE")
TRACE="$ORCH_WORKDIR/trace.jsonl"

find_pi_pid() {
  # After `npx exec`, the actual Pi process shows up as just `pi`. Prefer that.
  # Fall back to the npm wrapper if no real Pi is alive yet.
  pgrep -x pi 2>/dev/null | head -1 \
    || pgrep -f 'npm exec pi' 2>/dev/null | head -1
}

while true; do
  clear
  echo "=== $(date) ==="
  echo "Worktree: $PI_WORKTREE"
  echo "Trace:    $TRACE"
  if [ -f "$TRACE" ]; then
    echo "Trace size: $(wc -c < "$TRACE" | tr -d ' ') bytes"
  fi

  PI_PID=$(find_pi_pid)
  if [ -n "$PI_PID" ] && kill -0 "$PI_PID" 2>/dev/null; then
    ps -p "$PI_PID" -o pid,etime,%cpu,rss,state,command 2>/dev/null | head -2
    echo "(CPU ~0% = waiting on model API; spikes = thinking or running tools)"
  else
    echo "Pi process not running (it may have exited or not started yet)."
  fi

  echo ""
  echo "--- last 20 trace events ---"
  if [ -f "$TRACE" ]; then
    # Pretty-print the type+toolName+text fields if jq is available; otherwise
    # raw tail.
    if command -v jq >/dev/null 2>&1; then
      tail -n 20 "$TRACE" \
        | jq -rc 'select(type=="object") | [.type, (.toolName // .item.type // ""), ((.message.content // .item.text // "") | tostring[0:100])] | join(" | ")' \
        2>/dev/null \
        || tail -n 20 "$TRACE"
    else
      tail -n 20 "$TRACE"
    fi
  else
    echo "(no trace file yet — Pi hasn't started writing, or you're on a pre-streaming build)"
  fi

  echo ""
  echo "--- git status ---"
  git -C "$PI_WORKTREE" status --short 2>&1 | head -10

  echo ""
  echo "--- git diff vs base (last 30 lines) ---"
  git -C "$PI_WORKTREE" diff refs/swebench/base 2>&1 | tail -30

  sleep 3
done
