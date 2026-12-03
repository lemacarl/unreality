#!/bin/bash
# Runs `swift test` (arguments are passed through) and fails it fast if it
# stops making progress (#225). When the output has not grown for
# UNREALITY_TEST_STALL_SECONDS (default 240), it samples this run's test
# processes with `sample` (all thread stacks, so the log shows where it is
# stuck), kills them and exits 124. The clock also covers building the test
# targets, which prints progress as it goes; the tests themselves take
# about 6 seconds, so a stall this long is a hang.
#
# Test output is buffered, so the last lines before a hang may be missing;
# the stacks are what matter. The samples show stack frames only (symbol
# names and offsets), never test data.
#
# Usage: scripts/ci/swift-test-watchdog.sh [swift test arguments]
set -uo pipefail

stall="${UNREALITY_TEST_STALL_SECONDS:-240}"
work="$(mktemp -d)"
log="$work/swift-test.log"
: >"$log"
pipeline_pid=""

# This run's processes: everything below this script. The list also holds
# the short-lived subshells that run this function; they have exited by the
# time anything uses it.
descendants() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null); do
        echo "$child"
        descendants "$child"
    done
}

cleanup() {
    local pids
    pids="$(descendants $$)"
    # shellcheck disable=SC2086
    [[ -n "$pids" ]] && kill -KILL $pids 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# `tee` shows the output live. The subshell makes the background job one
# process whose exit status is the pipeline's (pipefail keeps `swift test`'s,
# including 128+n when a signal kills it); waiting on a bare background
# pipeline would report only `tee`'s.
( swift test "$@" 2>&1 | tee "$log" ) &
pipeline_pid=$!

last_size=-1
last_change=$SECONDS
while kill -0 "$pipeline_pid" 2>/dev/null; do
    sleep 5
    size=$(wc -c <"$log")
    if [[ "$size" != "$last_size" ]]; then
        last_size=$size
        last_change=$SECONDS
    elif (( SECONDS - last_change >= stall )); then
        echo
        echo "::error::swift test printed nothing for ${stall} s; sampling the test processes, then stopping them."
        sampled=0
        for pid in $(descendants $$); do
            name="$(ps -o comm= -p "$pid" 2>/dev/null)"
            # The test processes, or SwiftPM itself if it hung before them.
            case "$name" in
                *swiftpm-testing-helper* | *xctest* | *swift-test* | *swift-build*) ;;
                *) continue ;;
            esac
            sampled=$((sampled + 1))
            echo "::group::sample of $name (pid $pid)"
            sample "$pid" 3 -mayDie -file "$work/sample-$pid.txt" >/dev/null 2>&1 || true
            cat "$work/sample-$pid.txt" 2>/dev/null || echo "(sample failed)"
            echo "::endgroup::"
        done
        (( sampled )) || echo "No test or SwiftPM process was found to sample."
        exit 124
    fi
done

wait "$pipeline_pid"
