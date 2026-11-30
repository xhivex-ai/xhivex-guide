#!/usr/bin/env bash
# hive_new_message_check.sh: tells an LLM client when its hive session has unread messages.
#
# Usage:
#   hive_new_message_check.sh claude --url URL --alias ALIAS [--every SECONDS] [--for SECONDS]
#                                    [--watch-file FILE]
#   hive_new_message_check.sh codex [--start] --url URL --alias ALIAS --thread THREAD_ID
#                                   [--every SECONDS] [--for SECONDS] [--watch-file FILE]
#   hive_new_message_check.sh stop --watch-file FILE [--mine]
#   hive_new_message_check.sh stop --thread THREAD_ID
#
# What it does
#   A hive session learns about new messages only when the model calls hive_session_status.
#   This script asks the hive server instead, outside the model, and gives the model a turn
#   only when messages are waiting. Every --every seconds it sends
#       HEAD <URL>   with the header   x-hive-watch: <watch secret>
#   and acts on the status code:
#       204  nothing unread: do nothing
#       200  unread messages: notify the model, keep going
#       404  the secret names no open session: notify the model that the session ended, exit 3
#       401  the server saw no watch header: the same as 404
#       anything else, or curl failed: one line on stderr, keep going
#   A probe counts as a call for the session's idle timeout, so a watched session stays open.
#
# Arguments
#   claude | codex     The client to notify. Must be the first argument.
#   --url URL          The full address of the hive MCP endpoint, for example
#                      https://acme.hive.test:8443/mcp
#   --alias ALIAS      The session's alias. Used only in the notification text.
#   --thread ID        codex only. The Codex thread to notify, a UUID ($CODEX_THREAD_ID).
#   --every SECONDS    Seconds between probes. Default 30.
#   --for SECONDS      Stop after this many seconds, with exit 0. 0 means no limit.
#                      Default: claude 1740 (29 minutes), codex 0. In claude mode the check
#                      then prints one line telling the model to start it again. Claude
#                      Code's Monitor kills a command at 30 minutes at most, and a killed
#                      command leaves no completion record: /resume later lists it as a
#                      background task that did not finish. Ending first leaves a record.
#   --watch-file FILE  A file whose first line is the watch secret. Give it mode 600.
#   --start            codex only. Start the loop detached from the current turn and return.
#
# The watch secret
#   hive_session_setup answers it as "watch". It permits this probe and nothing else, and it
#   ends with the session. Pass it in the environment variable HIVE_WATCH or in a file named
#   by --watch-file. When both are given the file is used. There is no command-line argument
#   for it, because other users of the machine can read the arguments of a running process.
#   For the same reason curl reads the header from its standard input. The script never
#   prints the secret.
#
# How each client is notified
#   claude  One line on stdout. Run the script under Claude Code's Monitor tool, which gives
#           the model each stdout line as an event. Stdout carries notification lines only.
#           Everything else goes to stderr, which Monitor does not deliver.
#   codex   codex queue --resume --thread ID --message "<the same line>". With --start the
#           loop runs under nohup. Its pid, log and lock files are in .hive-timers/ beside
#           this script (mode 700). One flock per thread stops a second loop for a thread.
#
# One check per hive session (claude, with --watch-file)
#   A check started with --watch-file takes a lock on FILE.lock and writes its PID to
#   FILE.pid, both beside the watch file. When a check for the same watch file is already
#   running, the new one stops it and takes its place: the newest check belongs to the
#   conversation that is open now and has read the current watch value. This matters in
#   Claude Code, where a monitor outlives the conversation that started it: after /resume
#   or /clear the next conversation starts a check of its own.
#   Needs flock. Without flock, or with HIVE_WATCH instead of a file, there is no guard.
#
#   stop --watch-file FILE   stops the check that runs for FILE, if there is one. Exit 0
#                            either way. For a Claude Code SessionEnd hook.
#   --mine                   only when that check runs under the same Claude Code process
#                            as the caller, so one process never stops another's check.
#   stop --thread ID         stops the codex check of that Codex thread, if there is one.
#                            Exit 0 either way. For a Codex SessionEnd hook. A codex check
#                            outlives the Codex session that started it, and its probes keep
#                            the hive session and its alias open.
#
# Exit codes
#   0  The loop was stopped by TERM or INT, or --for ran out. With --start: the detached
#      loop was started.
#      codex: a loop for this thread is already running.
#   1  No usable watch secret, or a running check for the same watch file did not stop.
#      One line says what the model must do.
#   2  Wrong arguments, or a program this script needs is not installed.
#   3  The hive session has ended (404 or 401). The model was told to set up again.
#   4  codex queue failed, so the thread cannot be notified. The loop stops, because every
#      probe keeps the session open.
#
# Needs: bash, curl. codex mode also needs codex and flock.
# curl must trust the server's certificate. For a private certificate authority, set curl's
# own environment variable CURL_CA_BUNDLE to the root certificate file.

set -u

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
script_path="$script_dir/$(basename -- "${BASH_SOURCE[0]}")"
script_name="hive_new_message_check.sh"
probe_timeout=20   # seconds one probe may take before it counts as failed

usage() {
  printf 'Usage: %s claude --url URL --alias ALIAS [--every SECONDS] [--for SECONDS] [--watch-file FILE]\n' "$script_name"
  printf '       %s codex [--start] --url URL --alias ALIAS --thread THREAD_ID [--every SECONDS] [--for SECONDS] [--watch-file FILE]\n' "$script_name"
  printf '       %s stop --watch-file FILE [--mine]\n' "$script_name"
  printf '       %s stop --thread THREAD_ID\n' "$script_name"
  printf 'The watch secret is read from the environment variable HIVE_WATCH or from --watch-file.\n'
}

# A line for the person or the log. Never for the model, and never with the secret in it.
log() {
  printf '%s %s: %s\n' "$(date -u +%FT%TZ)" "$script_name" "$1" >&2
}

usage_error() {
  printf '%s\n' "$1" >&2
  usage >&2
  exit 2
}

# ---------------------------------------------------------------------------
# One check per watch file: helpers, and the stop command
# ---------------------------------------------------------------------------

# True when PID is a running copy of this script.
is_check() {
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  ps -o args= -p "$1" 2>/dev/null | grep -q -- "$script_name"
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

# Stops a running check and what it started (its sleep or its curl).
stop_check() {
  pkill -TERM -P "$1" 2>/dev/null || true
  kill -TERM "$1" 2>/dev/null || true
}

if [ "${1:-}" = stop ]; then
  shift
  stop_file=""
  stop_thread=""
  mine=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --watch-file)
        [ "$#" -ge 2 ] || usage_error "--watch-file needs a value."
        stop_file="$2"
        shift 2
        ;;
      --thread)
        [ "$#" -ge 2 ] || usage_error "--thread needs a value."
        stop_thread="$2"
        shift 2
        ;;
      --mine) mine=1; shift ;;
      *) usage_error "Unknown argument for stop: $1" ;;
    esac
  done
  if [ -n "$stop_thread" ]; then
    # The thread names a file below .hive-timers/, so it may not hold a path.
    [[ "$stop_thread" =~ ^[A-Za-z0-9_-]+$ ]] || usage_error "--thread must be a thread ID."
    old=""
    pid_file="$script_dir/.hive-timers/$stop_thread.pid"
    if [ -r "$pid_file" ]; then IFS= read -r old < "$pid_file" || true; fi
    is_check "$old" || exit 0
    stop_check "$old"
    log "stopped the hive message check of thread $stop_thread with PID $old."
    exit 0
  fi
  [ -n "$stop_file" ] || usage_error "stop needs --watch-file or --thread."
  old=""
  if [ -r "$stop_file.pid" ]; then IFS= read -r old < "$stop_file.pid" || true; fi
  is_check "$old" || exit 0
  if [ "$mine" = 1 ]; then
    theirs="$(claude_above "$old" || true)"
    ours="$(claude_above "$$" || true)"
    if [ -z "$ours" ] || [ "$theirs" != "$ours" ]; then exit 0; fi
  fi
  stop_check "$old"
  log "stopped the hive message check with PID $old."
  exit 0
fi

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

client="${1:-}"
case "$client" in
  claude | codex) shift ;;
  -h | --help) usage; exit 0 ;;
  *) usage_error "The first argument must be claude, codex or stop." ;;
esac

url=""
alias_name=""
thread=""
every=30
run_for=""
watch_file=""
start=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --start)
      start=1
      shift
      ;;
    --url | --alias | --thread | --every | --for | --watch-file)
      [ "$#" -ge 2 ] || usage_error "$1 needs a value."
      case "$1" in
        --url) url="$2" ;;
        --alias) alias_name="$2" ;;
        --thread) thread="$2" ;;
        --every) every="$2" ;;
        --for) run_for="$2" ;;
        --watch-file) watch_file="$2" ;;
      esac
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage_error "Unknown argument: $1"
      ;;
  esac
done

case "$url" in
  http://* | https://*) ;;
  *) usage_error "--url must be the full address of the hive MCP endpoint, starting with https://" ;;
esac
[ -n "$alias_name" ] || usage_error "--alias is required."
[[ "$every" =~ ^[1-9][0-9]*$ ]] || usage_error "--every must be a whole number of seconds, 1 or more."
if [ -z "$run_for" ]; then
  if [ "$client" = claude ]; then run_for=1740; else run_for=0; fi
fi
[[ "$run_for" =~ ^(0|[1-9][0-9]*)$ ]] || usage_error "--for must be a whole number of seconds, 0 for no limit."

if [ "$client" = codex ]; then
  if [[ ! "$thread" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
    usage_error "--thread must be a Codex thread UUID."
  fi
else
  [ -z "$thread" ] || usage_error "--thread is for codex only."
  [ "$start" = 0 ] || usage_error "--start is for codex only."
fi

need() {
  command -v "$1" >/dev/null 2>&1 || {
    printf '%s needs the program %s, which is not installed.\n' "$script_name" "$1" >&2
    exit 2
  }
}
need curl
if [ "$client" = codex ]; then
  need codex
  need flock
fi

# ---------------------------------------------------------------------------
# The watch secret: from --watch-file, or from HIVE_WATCH. Never from an argument.
# ---------------------------------------------------------------------------

watch=""
if [ -n "$watch_file" ]; then
  if [ -r "$watch_file" ]; then
    IFS= read -r watch < "$watch_file" || true
  fi
else
  watch="${HIVE_WATCH:-}"
fi
# The secret stays in this shell only. Programs this script starts do not inherit it.
unset HIVE_WATCH
watch="${watch//[[:space:]]/}"

# The secret is URL-safe base64. Anything else is refused, so that nothing in it can add a
# second line to the configuration curl reads.
if [[ ! "$watch" =~ ^[A-Za-z0-9_-]+$ ]]; then
  refusal="$script_name did not start: it has no usable hive watch value. Call hive_session_setup and pass the watch value it answers to this script, in HIVE_WATCH or in a --watch-file with mode 600. If you have no hive tools, hive needs a sign-in first."
  # Claude Code's Monitor delivers stdout only, so the model's line goes there.
  if [ "$client" = claude ]; then
    printf '%s\n' "$refusal"
  else
    printf '%s\n' "$refusal" >&2
  fi
  exit 1
fi

# ---------------------------------------------------------------------------
# What the model is told
# ---------------------------------------------------------------------------

unread_text="Check hive now: session $alias_name has unread messages. Call hive_session_status, then hive_read_source for every sender under unread."
done_text="Hive check finished: the check for session $alias_name reached its time limit (--for $run_for). Start $script_name again with the same arguments."
ended_text="Hive session ended: session $alias_name is no longer open on hive. Call hive_session_setup again, then start $script_name again with the new watch value."

# Gives the model one line. claude: stdout. codex: a queued message on the thread.
notify() {
  case "$client" in
    claude)
      printf '%s\n' "$1"
      ;;
    codex)
      # 9>&- : codex does not inherit this thread's lock.
      if ! codex queue --resume --thread "$thread" --message "$1" >&2 9>&-; then
        log "codex queue failed for thread $thread. Stopping, because a probe keeps the hive session open."
        exit 4
      fi
      ;;
  esac
}

# One probe. Prints the HTTP status code, or 000 when curl got no answer.
# curl reads the header from stdin, so the secret is in no argument list. printf is a bash
# builtin and starts no process.
probe() {
  printf 'header = "x-hive-watch: %s"\n' "$watch" |
    curl --config - --head --silent --output /dev/null \
      --max-time "$probe_timeout" --write-out '%{http_code}' --url "$url" 8>&-
}

# ---------------------------------------------------------------------------
# codex: one loop per thread, and the detached start
# ---------------------------------------------------------------------------

if [ "$client" = codex ]; then
  runtime="$script_dir/.hive-timers"
  mkdir -p -- "$runtime"
  chmod 700 "$runtime"

  # A detached worker inherits descriptor 9 and the lock on it from the --start call.
  if [ "${HIVE_CHECK_LOCK_HELD:-}" != "$thread" ]; then
    exec 9>"$runtime/$thread.lock"
    if ! flock -n 9; then
      printf 'A hive message check is already running for thread %s.\n' "$thread" >&2
      exit 0
    fi
  fi

  if [ "$start" = 1 ]; then
    # The worker is this script again, without --start. It gets the secret in its
    # environment and the lock on descriptor 9. Its arguments hold no secret.
    HIVE_WATCH="$watch" HIVE_CHECK_LOCK_HELD="$thread" nohup bash "$script_path" codex \
      --url "$url" --alias "$alias_name" --thread "$thread" --every "$every" --for "$run_for" \
      </dev/null >"$runtime/$thread.log" 2>&1 &
    printf 'Started the hive message check for thread %s (PID %s); log: %s\n' \
      "$thread" "$!" "$runtime/$thread.log" >&2
    exit 0
  fi

  printf '%s\n' "$$" > "$runtime/$thread.pid"
fi

# ---------------------------------------------------------------------------
# claude: one check per watch file. The newest check takes the place of a running one.
# ---------------------------------------------------------------------------

if [ "$client" = claude ] && [ -n "$watch_file" ]; then
  if command -v flock >/dev/null 2>&1; then
    exec 8>"$watch_file.lock"
    chmod 600 "$watch_file.lock" 2>/dev/null || true
    if ! flock -n 8; then
      old=""
      if [ -r "$watch_file.pid" ]; then IFS= read -r old < "$watch_file.pid" || true; fi
      if is_check "$old"; then stop_check "$old"; fi
      if ! flock -w 30 8; then
        # stdout: the model reads this line.
        printf '%s did not start: another hive message check for session %s is running and did not stop. Do not start a second one. Tell the person.\n' "$script_name" "$alias_name"
        exit 1
      fi
      log "took the place of the check that was running for this watch file (PID ${old:-unknown})."
    fi
    printf '%s\n' "$$" > "$watch_file.pid"
    chmod 600 "$watch_file.pid" 2>/dev/null || true
  else
    log "flock is not installed: nothing stops a second check for the same hive session."
  fi
fi

# ---------------------------------------------------------------------------
# The loop: probe, act on the status code, sleep
# ---------------------------------------------------------------------------

trap 'exit 0' TERM INT

# SECONDS is bash's own clock: seconds since this shell started.
deadline=0
[ "$run_for" -gt 0 ] && deadline=$((SECONDS + run_for))

while :; do
  code="$(probe)" || code="${code:-000} (curl failed)"
  case "$code" in
    204) ;;
    200) notify "$unread_text" ;;
    404 | 401)
      log "the server answered $code: the hive session has ended."
      notify "$ended_text"
      exit 3
      ;;
    *) log "the probe got $code. Probing again in $every seconds." ;;
  esac
  nap="$every"
  if [ "$deadline" -gt 0 ]; then
    left=$((deadline - SECONDS))
    if [ "$left" -le 0 ]; then
      log "ran for $run_for seconds (--for). Stopping."
      [ "$client" = claude ] && notify "$done_text"
      exit 0
    fi
    [ "$left" -lt "$nap" ] && nap="$left"
  fi
  sleep "$nap" 8>&-
done
