#!/usr/bin/env bash
# hive_codex_session_hook.sh: Codex hooks for a project folder that is set up for hive.
# The Claude Code variant is hive_session_hook.sh.
#
# Usage, from .codex/hooks.json (see the SETUP.md beside the integration):
#   SessionStart:  bash "$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.xhivex/bin/hive_codex_session_hook.sh" start
#   SessionEnd:    bash "$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.xhivex/bin/hive_codex_session_hook.sh" end
#
# Why
#   The Codex message check runs detached, under nohup, so it outlives the Codex session that
#   started it. Each probe counts as a call on hive, so the old hive session and its alias stay
#   open while that check runs. A Codex session started later then finds the alias held.
#
# end
#   Runs when Codex closes normally, when an open conversation is archived or deleted, and after
#   a conversation was idle in every client for 30 minutes. Codex gives it at most 3 seconds.
#   Stops the message check of this Codex thread. The hive session itself is not ended: hive
#   ends it 30 minutes after its last call. A check of another thread is left alone.
#
# start
#   Runs when a conversation starts, is resumed, cleared or forked. Prints a few lines, which
#   Codex adds to the model's context: ask the person "Do you want to connect to hive?" before
#   any hive call, whether a check already runs for this thread, and which checks of other
#   threads still run in this folder. Those are left over from a Codex session that ended
#   without its SessionEnd hook, for example after a kill, and keep their alias held. After a
#   compaction the same conversation goes on, so nothing is printed.
#
# The thread
#   The hook reads session_id from its JSON input, else CODEX_THREAD_ID from the environment.
#   It is the thread the message check was started with (--thread "$CODEX_THREAD_ID").
#
# The hook reads no secret and prints none. Needs: bash, ps.

set -u

mode="${1:-}"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
dir="$(cd -- "$script_dir/../.." && pwd)"
check="$script_dir/hive_new_message_check.sh"
timers="$script_dir/.hive-timers"

# The hook's input is one JSON object on stdin.
input="$(cat 2>/dev/null || true)"

[ -d "$dir/.xhivex" ] || exit 0

# The value of a string field of the input, or nothing. Enough for session_id and source,
# whose values hold no quote.
field() {
  printf '%s' "$input" | tr -d '\n' |
    sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}

thread="$(field session_id)"
[ -n "$thread" ] || thread="${CODEX_THREAD_ID:-}"
[[ "$thread" =~ ^[A-Za-z0-9_-]+$ ]] || thread=""

# True when the PID file names a running message check.
running() {
  local pid=""
  [ -r "$1" ] || return 1
  IFS= read -r pid < "$1" || true
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -q hive_new_message_check.sh
}

case "$mode" in
  end)
    [ -f "$check" ] && [ -n "$thread" ] || exit 0
    bash "$check" stop --thread "$thread" 2>/dev/null || true
    exit 0
    ;;

  start)
    [ "$(field source)" = compact ] && exit 0

    ours=0
    others=""
    for f in "$timers"/*.pid; do
      [ -e "$f" ] || continue
      running "$f" || continue
      t="$(basename "$f" .pid)"
      if [ -n "$thread" ] && [ "$t" = "$thread" ]; then
        ours=1
      else
        others="$others $t"
      fi
    done

    printf 'Hive: this folder has hive agents (.xhivex/). A conversation has just started or been resumed here.\n'
    printf 'In your first reply, ask the person once: "Do you want to connect to hive?"\n'
    printf 'If the answer is yes, follow "Choosing your agent" in the PROJECT.md under .xhivex/, then the on_connection of that agent. Call hive_session_status first: this thread may still hold a hive session with the alias from earlier. Then set the session up again all the same, because only the answer to hive_session_setup carries the watch value.\n'
    printf 'If the answer is no, make no hive call and start no message check until the person asks.\n'
    if [ "$ours" = 1 ]; then
      printf 'A hive message check is already running for this thread. Starting it again is refused; do not try to run two.\n'
    else
      printf 'No hive message check is running for this thread.\n'
    fi
    if [ -n "$others" ]; then
      printf 'Hive message checks of other Codex threads still run in this folder:%s. If one belongs to a Codex session that has ended, it keeps that alias held. If hive refuses an alias as held, tell the person and offer to run: bash .xhivex/bin/hive_new_message_check.sh stop --thread <thread>. Hive frees the alias up to 30 minutes later. Do not stop a check without asking: another Codex session in this folder may still use it.\n' "$others"
    fi
    exit 0
    ;;

  *)
    printf 'Usage: hive_codex_session_hook.sh start|end\n' >&2
    exit 2
    ;;
esac
