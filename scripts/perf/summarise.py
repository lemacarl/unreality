"""Summarises a measure.sh CSV (#45, docs/PERFORMANCE.md).

Usage: python3 scripts/perf/summarise.py CSV [WARMUP_MINUTES]

CPU % is the cumulative CPU time over the elapsed time (exact, not an
average of samples). Memory growth is the least-squares slope of the
footprint after the warm-up, per hour. The first row is the starting point
and has no memory or energy reading.
"""
import csv
import sys


def summarise(rows, warmup_minutes=0.0):
    if len(rows) < 2:
        raise ValueError("need at least two samples")
    t = [float(r["elapsed_s"]) for r in rows]
    cpu = [float(r["cpu_s"]) for r in rows]
    elapsed = t[-1] - t[0]
    steps = [(cpu[i] - cpu[i - 1]) / (t[i] - t[i - 1]) * 100 for i in range(1, len(rows)) if t[i] > t[i - 1]]
    measured = rows[1:]
    mem = [float(r["mem_mb"]) for r in measured]
    power = [float(r["power"]) for r in measured]
    late = [(float(r["elapsed_s"]), float(r["mem_mb"])) for r in measured
            if float(r["elapsed_s"]) >= warmup_minutes * 60]
    growth = None
    if len(late) >= 2:
        mean_x = sum(x for x, _ in late) / len(late)
        mean_y = sum(y for _, y in late) / len(late)
        var = sum((x - mean_x) ** 2 for x, _ in late)
        if var > 0:
            growth = sum((x - mean_x) * (y - mean_y) for x, y in late) / var * 3600
    return {
        "minutes": elapsed / 60,
        "cpu_average": (cpu[-1] - cpu[0]) / elapsed * 100 if elapsed > 0 else 0.0,
        "cpu_peak": max(steps) if steps else 0.0,
        "mem_average": sum(mem) / len(mem),
        "mem_peak": max(mem),
        "mem_growth_per_hour": growth,
        "power_average": sum(power) / len(power),
        "power_peak": max(power),
        "db_mb": (int(rows[-1]["db_kb"]) - int(rows[0]["db_kb"])) / 1024,
        "raw_mb": (int(rows[-1]["raw_kb"]) - int(rows[0]["raw_kb"])) / 1024,
    }


def main():
    rows = list(csv.DictReader(open(sys.argv[1])))
    warmup = float(sys.argv[2]) if len(sys.argv) > 2 else 0.0
    try:
        s = summarise(rows, warmup)
    except ValueError as error:
        sys.exit(f"cannot summarise: {error}")
    growth = "n/a" if s["mem_growth_per_hour"] is None else f"{s['mem_growth_per_hour']:+.1f} MB/hour"
    print(f"measured: {s['minutes']:.1f} min, {len(rows) - 1} samples")
    print(f"CPU %:    average {s['cpu_average']:.2f}, peak interval {s['cpu_peak']:.2f}")
    print(f"memory:   average {s['mem_average']:.1f} MB, peak {s['mem_peak']:.1f} MB, "
          f"growth {growth} (after {warmup:g} min)")
    print(f"energy:   average {s['power_average']:.2f}, peak {s['power_peak']:.2f} (top POWER)")
    print(f"database: {s['db_mb']:+.1f} MB; full-size screenshots: {s['raw_mb']:+.1f} MB")


if __name__ == "__main__":
    main()
