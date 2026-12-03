#!/bin/bash
# Checks scripts/perf (#45) without a running app: syntax, and the summary
# of a fixture with a known 15 MB/hour leak and a known CPU average. Runs in
# CI.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
bash -n "$here/measure.sh"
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
}
failed = [f"{k}: {v:.3f}, expected {want}" for k, (v, want) in checks.items() if abs(v - want) > 0.01]
if failed:
    sys.exit("perf summary wrong: " + "; ".join(failed))
print("perf summary OK")
PY
"$here/measure.sh" --summarise "$work/fixture.csv" 30 > /dev/null
