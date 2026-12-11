#!/usr/bin/env bash
# runner/turn.sh: the memory budget the runners of one PC share. Needs bash, flock and setsid (Linux).
# Each "runner" here is a TURN_STATE of its own; the budget is a throwaway folder.
set -uo pipefail
turn=$(cd "$(dirname "$0")/.." && pwd)/runner/turn.sh
tmp=$(mktemp -d)
export TURNS_DIR=$tmp/turns CI_MEMORY_GB=6 CI_HEAVY_JOBS='e2e:4 test:2 crm/e2e:5 huge:40'
mkdir "$TURNS_DIR"
failures=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; failures=$((failures + 1)); fi; }
# run <runner> <repo> <job> [seconds to wait for the turn]
run() { GITHUB_REPOSITORY="me/$2" GITHUB_JOB=$3 TURN_STATE=$tmp/$1 RUNNER_DIAG=$tmp/diag-$1 timeout "${4:-5}" bash "$turn" take >"$tmp/$1.log" 2>&1; }
give() { TURN_STATE=$tmp/$1 bash "$turn" give; }
trap 'for s in "$tmp"/r?; do [ -f "$s" ] && kill "$(cat "$s")" 2>/dev/null; done; rm -rf "$tmp"' EXIT

check 'a heavy job starts at once on a free PC' 'run r1 shop e2e'
check 'what fits beside it starts too' 'run r2 shop test'
check 'a light job never waits' 'run r3 crm lint && grep -q "light job" "$tmp/r3.log"'
check 'what does not fit waits, and says for whom' '! run r4 crm e2e 4 && grep -q "shop/e2e (4 GB), shop/test (2 GB)" "$tmp/r4.log"'
give r1
check 'a job given up while waiting keeps nothing: 4 GB are free again' 'run r1 shop e2e'
give r1; give r2
check "a repository's own number wins: crm/e2e takes 5 of the 6 GB" 'run r4 crm e2e && ! run r2 shop test 4'
kill -9 "$(cat "$tmp/r4")"
check 'a runner that dies frees its GB by itself' 'run r1 shop e2e'
give r1
check 'a job bigger than the budget runs alone instead of waiting forever' 'run r1 shop huge && ! run r2 shop test 4'
(run r2 crm e2e 30; date +%s%N >"$tmp/big") &
sleep 1
(run r3 shop test 30; date +%s%N >"$tmp/small") &
sleep 1
give r1
wait
give r2
check 'a big job is not passed over by a small one that came later' '[ "$(cat "$tmp/big")" -lt "$(cat "$tmp/small" 2>/dev/null || echo 99999999999999999999)" ]'
run r1 shop e2e
mkdir "$tmp/diag-r4"
(sleep 2; echo '[2026-12-11 INFO Worker] Cancellation/Shutdown message received.' >"$tmp/diag-r4/Worker_1.log") &
check 'a job cancelled while waiting leaves the line at once' '! run r4 crm e2e 30 && grep -q Cancelled "$tmp/r4.log"'
check '... and its place is free' 'run r2 shop test'
give r1; give r2
[ "$failures" -eq 0 ] && echo 'turn.sh: all passed'
exit "$failures"
