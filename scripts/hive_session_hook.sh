#!/usr/bin/env bash
# hive_session_hook.sh: Claude Code hooks for a project folder that is set up for hive.
#
# Usage, from .claude/settings.json (see the SETUP.md beside the integration):
#   SessionStart:  bash "$CLAUDE_PROJECT_DIR/.xhivex/bin/hive_session_hook.sh" start
#   SessionEnd:    bash "$CLAUDE_PROJECT_DIR/.xhivex/bin/hive_session_hook.sh" end
#
# Why
#   In Claude Code a conversation, the hive session and the message check have three
#   different lifetimes. /resume and /clear change the conversation. The hive session
#   belongs to the Claude Code process and stays. So does a check started with the Monitor
#   tool: it goes on running and gives its lines to whatever conversation is open.
#
# end
#   Runs when a conversation ends: exit, /clear, or a switch with /resume. Stops the message
#   checks of this folder that run under this same Claude Code process. A check of another
#   Claude Code process is left alone. The hive session itself is not ended: hive ends it
#   after 30 minutes without a call.
#
# start
#   Runs when a conversation starts or is resumed. Prints a few lines, which Claude Code adds
#   to the model's context: ask the person "Do you want to connect to hive?" before any hive
#   call, and whether a message check is already running. After a compaction the same
#   conversation goes on, so nothing is asked again.
#
# The hook reads no secret and prints none. Needs: bash, ps, find.

set -u

mode="${1:-}"
dir="${CLAUDE_PROJECT_DIR:-$PWD}"
check="$dir/.xhivex/bin/hive_new_message_check.sh"

# The hook's input is one JSON object on stdin. Only "source" is used, by start.
input="$(cat 2>/dev/null || true)"

[ -d "$dir/.xhivex" ] || exit 0

# Every watch file of this folder: .xhivex/scout/<alias>/watch, .xhivex/org/<code>/<alias>/watch.
watch_files() {
  find "$dir/.xhivex" -mindepth 2 -maxdepth 5 -type f -name watch 2>/dev/null
}

# The PID of the nearest Claude Code process above PID, or nothing.
claude_above() {
  local p="$1" n=0
  while [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 1 ] && [ "$n" -lt 32 ]; do
    if [ "$(ps -o comm= -p "$p" 2>/dev/null)" = claude ]; then
      printf '%s\n' "$p"
      return 0
    fi
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    n=$((n + 1))
  done
  return 1
}

case "$mode" in
  end)
    [ -f "$check" ] || exit 0
    while IFS= read -r f; do
      bash "$check" stop --watch-file "$f" --mine 2>/dev/null || true
    done < <(watch_files)
    exit 0
    ;;

  start)
    case "$input" in
      *'"source":"compact"'* | *'"source": "compact"'*) exit 0 ;;
    esac

    # Aliases whose check runs under this Claude Code process.
    ours="$(claude_above "$$" || true)"
    running=""
    while IFS= read -r f; do
      pid=""
      if [ -r "$f.pid" ]; then IFS= read -r pid < "$f.pid" || true; fi
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      ps -o args= -p "$pid" 2>/dev/null | grep -q hive_new_message_check.sh || continue
      [ -n "$ours" ] && [ "$(claude_above "$pid" || true)" = "$ours" ] || continue
      running="$running $(basename "$(dirname "$f")")"
    done < <(watch_files)

    printf 'Hive: this folder has hive agents (.xhivex/). A conversation has just started or been resumed here.\n'
    printf 'In your first reply, ask the person once: "Do you want to connect to hive?"\n'
    printf 'If the answer is yes, follow "Choosing your agent" in the PROJECT.md under .xhivex/, then the on_connection of that agent. Call hive_session_status first: this Claude Code process may still hold a hive session with the alias from an earlier conversation. Then set the session up again all the same, because only the answer to hive_session_setup carries the watch value.\n'
    printf 'If the answer is no, make no hive call and start no message check until the person asks.\n'
    if [ -n "$running" ]; then
      printf 'A hive message check is already running under this Claude Code process for:%s. Its lines arrive in this conversation. Starting the check again replaces it; do not try to run two.\n' "$running"
    else
      printf 'No hive message check is running under this Claude Code process.\n'
    fi
    exit 0
    ;;

  *)
    printf 'Usage: hive_session_hook.sh start|end\n' >&2
    exit 2
    ;;
esac
