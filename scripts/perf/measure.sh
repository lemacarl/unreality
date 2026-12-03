#!/bin/bash
# Measures a running Unreality against the performance budget (#45,
# docs/PERFORMANCE.md). Samples the app's CPU time, resident memory and
# energy impact every INTERVAL seconds for MINUTES minutes, then prints the
# averages, peaks and memory growth, and the change in size of the data
# folder. Reads only process statistics and folder sizes: no activity data.
#
# Usage: scripts/perf/measure.sh [MINUTES] [INTERVAL] [CSV]
#   MINUTES   how long to measure (default 30)
#   INTERVAL  seconds between samples (default 10)
#   CSV       optional file for the raw samples
set -euo pipefail

minutes="${1:-30}"
interval="${2:-10}"
csv="${3:-}"
[[ "$minutes" =~ ^[0-9]+$ && "$minutes" -gt 0 ]] || { echo "MINUTES must be a positive number" >&2; exit 1; }
[[ "$interval" =~ ^[0-9]+$ && "$interval" -gt 0 ]] || { echo "INTERVAL must be a positive number" >&2; exit 1; }

pid="$(pgrep -x Unreality | head -1 || true)"
[[ -n "$pid" ]] || { echo "Unreality is not running" >&2; exit 1; }
data="$HOME/Library/Application Support/com.lemacarl.unreality"

# Cumulative CPU time of the process in seconds ([[dd-]hh:]mm:ss.cc).
cpu_seconds() {
    ps -o time= -p "$pid" | awk '{
        n = split($1, d, "-"); days = (n == 2) ? d[1] : 0; rest = (n == 2) ? d[2] : d[1]
        m = split(rest, t, ":"); s = 0
        for (i = 1; i <= m; i++) s = s * 60 + t[i]
        print days * 86400 + s }'
}
rss_mb() { ps -o rss= -p "$pid" | awk '{ printf "%.1f", $1 / 1024 }'; }
# Energy impact as top reports it (the POWER column), averaged over one second.
power() { top -l 2 -s 1 -pid "$pid" -stats power | tail -1 | awk '{ print $1 + 0 }'; }
folder_kb() { if [[ -d "$data" ]]; then du -sk "$data" | awk '{ print $1 }'; else echo 0; fi; }

samples="$(mktemp)"
trap 'rm -f "$samples"' EXIT
start_kb="$(folder_kb)"
start_time="$(date +%s)"
end_time=$((start_time + minutes * 60))
last_cpu="$(cpu_seconds)"
last_time="$start_time"
echo "Measuring Unreality (pid $pid) for $minutes min, every $interval s. Keep using the Mac as usual."
echo "elapsed_s,cpu_percent,rss_mb,power" > "$samples"
while [[ "$(date +%s)" -lt "$end_time" ]]; do
    sleep "$interval"
    kill -0 "$pid" 2>/dev/null || { echo "Unreality quit during the measurement" >&2; exit 1; }
    now="$(date +%s)"
    cpu="$(cpu_seconds)"
    percent="$(awk -v a="$last_cpu" -v b="$cpu" -v t=$((now - last_time)) 'BEGIN { printf "%.2f", (b - a) / t * 100 }')"
    echo "$((now - start_time)),$percent,$(rss_mb),$(power)" >> "$samples"
    last_cpu="$cpu"
    last_time="$now"
done
end_kb="$(folder_kb)"
[[ -z "$csv" ]] || cp "$samples" "$csv"

python3 - "$samples" "$start_kb" "$end_kb" "$minutes" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
if not rows:
    sys.exit("no samples")
cpu = [float(r["cpu_percent"]) for r in rows]
rss = [float(r["rss_mb"]) for r in rows]
power = [float(r["power"]) for r in rows]
third = max(1, len(rss) // 3)
growth = (sum(rss[-third:]) / third - sum(rss[:third]) / third) / (int(sys.argv[4]) / 60)
folder = (int(sys.argv[3]) - int(sys.argv[2])) / 1024
print(f"samples: {len(rows)}")
print(f"CPU %:   average {sum(cpu) / len(cpu):.2f}, peak sample {max(cpu):.2f}")
print(f"memory:  average {sum(rss) / len(rss):.1f} MB, peak {max(rss):.1f} MB, growth {growth:+.1f} MB/hour")
print(f"energy:  average {sum(power) / len(power):.2f}, peak {max(power):.2f} (top POWER)")
print(f"data folder: {folder:+.1f} MB in {sys.argv[4]} min")
PY
