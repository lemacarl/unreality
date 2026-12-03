#!/bin/bash
# Checks scripts/perf (#45) without a running app: syntax, the ps and top
# parsers, and the summary
# of a fixture with a known 15 MB/hour leak and a known CPU average. Runs in
# CI.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
bash -n "$here/measure.sh"
bash -n "$here/parse.sh"
. "$here/parse.sh"

# The parsers, on the forms `ps` and `top` print.
expect() { [[ "$2" == "$3" ]] || { echo "parse $1: got '$2', expected '$3'" >&2; exit 1; }; }
for case in "0:01.23=1.23" "285:12.34=17112.34" "1:02:03.00=3723.00" "1-02:03:04=93784.00"; do
    expect "${case%%=*}" "$(parse_cpu_time <<<"${case%%=*}")" "${case#*=}"
done
for case in "102M+ 1.5=102.0,1.5" "5848K+ 0.0=5.7,0" "1.1G- 2.3=1126.4,2.3" "2048B 0=0.0,0" "150M 12.4=150.0,12.4"; do
    expect "${case%%=*}" "$(parse_top_line <<<"${case%%=*}")" "${case#*=}"
done
for bad in "" "MEM POWER" "102M+" "102M+ n/a" "102X 1.0"; do
    if parse_top_line <<<"$bad" > /dev/null; then echo "parse '$bad' should fail" >&2; exit 1; fi
done
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Two hours, one sample a minute: CPU 0.6 s a minute (1%), memory 100 MB
# plus 15 MB/hour after a 30-minute warm-up spike, POWER 1.5.
python3 - "$work/fixture.csv" <<'PY'
import sys
with open(sys.argv[1], "w") as out:
    out.write("elapsed_s,cpu_s,mem_mb,power,db_kb,raw_kb\n")
    out.write("0,10.00,0,0,1024,0\n")
    for minute in range(1, 121):
        mem = 100 + 15 * minute / 60 + (20 if minute < 30 else 0)
        out.write(f"{minute * 60},{10 + 0.6 * minute:.2f},{mem:.3f},1.5,{1024 + minute * 10},{minute * 100}\n")
PY

python3 - "$here" "$work/fixture.csv" <<'PY'
import csv, sys
sys.path.insert(0, sys.argv[1])
from summarise import summarise
s = summarise(list(csv.DictReader(open(sys.argv[2]))), warmup_minutes=30)
checks = {
    "cpu_average": (s["cpu_average"], 1.0),
    "mem_growth_per_hour": (s["mem_growth_per_hour"], 15.0),
    "power_average": (s["power_average"], 1.5),
    "minutes": (s["minutes"], 120.0),
    "cpu_peak": (s["cpu_peak"], 1.0),
    "mem_peak": (s["mem_peak"], 130.0),
    "db_mb": (s["db_mb"], 1200 / 1024),
    "raw_mb": (s["raw_mb"], 12000 / 1024),
}
failed = [f"{k}: {v:.3f}, expected {want}" for k, (v, want) in checks.items() if abs(v - want) > 0.01]
if failed:
    sys.exit("perf summary wrong: " + "; ".join(failed))
print("perf summary OK")
PY
"$here/measure.sh" --summarise "$work/fixture.csv" 30 > /dev/null
