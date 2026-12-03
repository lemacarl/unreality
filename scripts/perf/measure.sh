#!/bin/bash
# Measures a running Unreality against the performance budget (#45,
# docs/PERFORMANCE.md). Every INTERVAL seconds for MINUTES minutes it
# records the app's cumulative CPU time, its memory footprint and energy
# impact as `top` reports them (MEM and POWER, averaged over the interval),
# and the sizes of the database and of the full-size screenshot folder.
# It then prints the averages, peaks, memory growth (least-squares slope
# after WARMUP minutes) and folder growth. Reads only process statistics and
# folder sizes: no activity data. Samples are written to CSV as they come,
# so an interrupted run (Ctrl-C) keeps them and prints a partial summary.
#
# Usage: scripts/perf/measure.sh [MINUTES] [INTERVAL] [CSV] [WARMUP]
#          MINUTES 30, INTERVAL 10 s, CSV perf-<time>.csv, WARMUP 0 min
#        scripts/perf/measure.sh --summarise CSV [WARMUP]
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
if [[ "${1:-}" == "--summarise" ]]; then
    exec python3 "$here/summarise.py" "${2:?usage: --summarise CSV [WARMUP]}" "${3:-0}"
fi

minutes="${1:-30}"
interval="${2:-10}"
csv="${3:-perf-$(date +%Y%m%d-%H%M%S).csv}"
warmup="${4:-0}"
for value in "$minutes" "$interval"; do
    [[ "$value" =~ ^[0-9]+$ && "$value" -gt 0 ]] || { echo "MINUTES and INTERVAL must be positive numbers" >&2; exit 1; }
done
[[ "$warmup" =~ ^[0-9]+$ ]] || { echo "WARMUP must be a number of minutes" >&2; exit 1; }

pids="$(pgrep -x Unreality || true)"
[[ -n "$pids" ]] || { echo "Unreality is not running" >&2; exit 1; }
[[ "$(grep -c . <<<"$pids")" -eq 1 ]] || { echo "more than one Unreality is running; quit the others" >&2; exit 1; }
pid="$pids"
data="$HOME/Library/Application Support/com.lemacarl.unreality"

# Cumulative CPU time of the process in seconds ([[dd-]hh:]mm:ss.cc).
cpu_seconds() {
    ps -o time= -p "$pid" 2>/dev/null | awk '{
        n = split($1, d, "-"); days = (n == 2) ? d[1] : 0; rest = (n == 2) ? d[2] : d[1]
        m = split(rest, t, ":"); s = 0
        for (i = 1; i <= m; i++) s = s * 60 + t[i]
        printf "%.2f\n", days * 86400 + s }'
}
# Size in KB; tolerates files that retention deletes during the walk.
size_kb() { du -sk "$@" 2>/dev/null | awk '{ total += $1 } END { print total + 0 }'; }
db_kb() { size_kb "$data"/unreality.sqlite*; }
raw_kb() { size_kb "$data/RawCaptures.noindex"; }

summarise() { echo; python3 "$here/summarise.py" "$csv" "$warmup"; }
trap 'summarise; exit 130' INT

echo "elapsed_s,cpu_s,mem_mb,power,db_kb,raw_kb" > "$csv"
start="$(date +%s)"
end=$((start + minutes * 60))
echo "Measuring Unreality (pid $pid) for $minutes min, every $interval s, into $csv."
echo "$((0)),$(cpu_seconds),0,0,$(db_kb),$(raw_kb)" >> "$csv"
while [[ "$(date +%s)" -lt "$end" ]]; do
    # POWER and MEM over the whole interval: the second sample of `top -l 2`.
    line="$(top -l 2 -s "$interval" -pid "$pid" -stats mem,power 2>/dev/null | tail -1)"
    cpu="$(cpu_seconds)"
    if [[ -z "$cpu" ]] || ! kill -0 "$pid" 2>/dev/null; then
        echo "Unreality quit during the measurement" >&2
        summarise
        exit 1
    fi
    mem="$(awk '{ v = $1; u = substr(v, length(v)); n = v + 0
        if (u == "K") n /= 1024; else if (u == "G") n *= 1024; else if (u == "B") n /= 1048576
        printf "%.1f", n }' <<<"$line")"
    power="$(awk '{ print $2 + 0 }' <<<"$line")"
    echo "$(($(date +%s) - start)),$cpu,$mem,$power,$(db_kb),$(raw_kb)" >> "$csv"
done
summarise
