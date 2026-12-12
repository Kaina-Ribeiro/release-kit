#!/usr/bin/env bash
# The turn of the heavy jobs. Every runner of this PC, of every repository, shares one memory budget:
# a heavy job says how many GB it needs and starts only when they are free, so jobs that fit run
# together and jobs that do not wait. A job that is not on the list is light and never waits.
#
#   turn.sh take    the runner calls it before a job's first step (ACTIONS_RUNNER_HOOK_JOB_STARTED)
#   turn.sh give    and after its last one (ACTIONS_RUNNER_HOOK_JOB_COMPLETED)
#
# One lock file per GB, in a volume all runners share. A small process keeps the job's locks: when
# the job ends, is cancelled, or the container dies, that process dies and Linux frees the GB. There
# is nothing to clean by hand. Whoever is collecting GB holds the door, so a big job is not passed
# over forever by small ones that fit.
#
#   CI_MEMORY_GB   the budget (docker-compose.yml)
#   CI_HEAVY_JOBS  "<job>:<GB>" or "<repo>/<job>:<GB>" (wins), separated by spaces; <job> is its id
#                  in the workflow's `jobs:`
set -euo pipefail

turns=${TURNS_DIR:-/turns}
mine=${TURN_STATE:-/tmp/turn}
budget=${CI_MEMORY_GB:-6}
diag=${RUNNER_DIAG:-/home/runner/_diag}
repo=${GITHUB_REPOSITORY:-}
repo=${repo##*/}
job=${GITHUB_JOB:-}

weight() {
  local entry gb=0
  for entry in ${CI_HEAVY_JOBS:-}; do
    case "${entry%:*}" in
      "$repo/$job") gb=${entry##*:}; break ;;
      "$job") gb=${entry##*:} ;;
    esac
  done
  # More than the budget would wait forever: it runs alone instead.
  [ "$gb" -le "$budget" ] || gb=$budget
  echo "$gb"
}

# GitHub cancels a job (a newer push, its timeout) by telling the runner, and the runner lets a hook go
# on. Its log says it: without this, a replaced CI would keep its place in the line, and its runner.
leave_if_cancelled() {
  local log
  log=$(ls -t "$diag"/Worker_*.log 2>/dev/null | head -n 1 || true)
  if [ -n "$log" ] && grep -qF 'Cancellation/Shutdown message received' "$log"; then
    echo "Cancelled while waiting for a turn."
    exit 1
  fi
}

give() {
  [ -f "$mine" ] || return 0
  kill "$(cat "$mine")" 2>/dev/null || true
  rm -f "$mine"
}

# A name counts only while its GB is locked: the name files stay behind when a job ends.
holders() {
  local n
  for ((n = 1; n <= budget; n++)); do
    flock -n "$turns/gb-$n" true || cat "$turns/gb-$n.who" 2>/dev/null || true
  done | sort | uniq -c | awk '{printf "%s%s (%s GB)", s, $2, $1; s = ", "}'
}

take() {
  give
  local gb
  gb=$(weight)
  if [ "$gb" -eq 0 ]; then
    echo "$repo/$job is a light job: no turn needed."
    return 0
  fi
  local start=$SECONDS told=-60 got=0 n fd door
  exec {door}>>"$turns/door"
  until flock -n "$door"; do
    if ((SECONDS - told >= 60)); then echo "Waiting for a turn. Running now: $(holders)"; told=$SECONDS; fi
    leave_if_cancelled
    flock -w 5 "$door" && break
  done
  declare -A have=()
  while ((got < gb)); do
    for ((n = 1; n <= budget && got < gb; n++)); do
      [ -z "${have[$n]:-}" ] || continue
      exec {fd}>>"$turns/gb-$n"
      if flock -n "$fd"; then
        have[$n]=$fd
        got=$((got + 1))
        echo "$repo/$job" >"$turns/gb-$n.who"
      else
        exec {fd}>&-
      fi
    done
    ((got < gb)) || break
    if ((SECONDS - told >= 60)); then echo "Waiting for $gb GB ($got free). Running now: $(holders)"; told=$SECONDS; fi
    leave_if_cancelled
    sleep 2
  done
  # The keeper inherits the open locks, not the door, and none of the runner's pipes.
  exec {door}>&-
  sleep infinity </dev/null >/dev/null 2>&1 &
  echo $! >"$mine"
  echo "Turn taken: $gb of $budget GB, after $((SECONDS - start)) s."
}

case "${1:-}" in
  take) take ;;
  give) give ;;
  *) echo "usage: turn.sh take|give" >&2; exit 2 ;;
esac
