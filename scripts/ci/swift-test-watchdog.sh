#!/bin/bash
# Runs `swift test` (arguments are passed through) and fails it fast if it
# stops making progress. When the output has not grown for
# UNREALITY_TEST_STALL_SECONDS (default 240), it samples every test process
# with `sample` (all thread stacks, so the log shows where it is stuck),
# kills them and exits 124. A full run prints its last test line within
# about 15 seconds of starting the tests, so a stall this long is a hang.
#
# The samples show stack frames only (symbol names and offsets), never test
# data. Usage: scripts/ci/swift-test-watchdog.sh [swift test arguments]
set -uo pipefail

stall="${UNREALITY_TEST_STALL_SECONDS:-240}"
work="$(mktemp -d)"
log="$work/swift-test.log"
: >"$log"

swift test "$@" >"$log" 2>&1 &
test_pid=$!
tail -n +1 -f "$log" &
tail_pid=$!

last_size=-1
last_change=$SECONDS
stalled=0
while kill -0 "$test_pid" 2>/dev/null; do
    sleep 5
    size=$(wc -c <"$log")
    if [[ "$size" != "$last_size" ]]; then
        last_size=$size
        last_change=$SECONDS
    elif (( SECONDS - last_change >= stall )); then
        stalled=1
        break
    fi
done

if (( stalled )); then
    sleep 1
    echo "::error::swift test printed nothing for ${stall} s; sampling the test processes, then stopping them."
    for pid in $(pgrep -f 'swiftpm-testing-helper|xctest' || true); do
        echo "::group::sample of $(ps -o comm= -p "$pid" 2>/dev/null) (pid $pid)"
        sample "$pid" 3 -mayDie -file "$work/sample-$pid.txt" >/dev/null 2>&1 || true
        cat "$work/sample-$pid.txt" 2>/dev/null || echo "(sample failed)"
        echo "::endgroup::"
    done
    pkill -KILL -f 'swiftpm-testing-helper|xctest' 2>/dev/null || true
    kill -KILL "$test_pid" 2>/dev/null || true
    wait "$test_pid" 2>/dev/null
    kill "$tail_pid" 2>/dev/null
    exit 124
fi

wait "$test_pid"
status=$?
sleep 1
kill "$tail_pid" 2>/dev/null
wait "$tail_pid" 2>/dev/null
exit "$status"
