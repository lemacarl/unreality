#!/bin/bash
# Parsers for scripts/perf/measure.sh (#45), kept apart so that
# selftest.sh can check them against fixture lines in CI.

# `ps -o time=` ([[dd-]hh:]mm:ss.cc) on stdin -> seconds.
parse_cpu_time() {
    awk 'NF { n = split($1, d, "-"); days = (n == 2) ? d[1] : 0; rest = (n == 2) ? d[2] : d[1]
        m = split(rest, t, ":"); s = 0
        for (i = 1; i <= m; i++) s = s * 60 + t[i]
        printf "%.2f\n", days * 86400 + s }'
}

# One `top -stats mem,power` line on stdin ("102M+ 1.5") -> "MEM_MB,POWER".
# Fails, printing nothing, when the line is not of that form. `top` may add
# a + or - after the unit, which is dropped before the unit is read.
parse_top_line() {
    awk '$1 ~ /^[0-9.]+[BKMG][+-]?$/ && $2 ~ /^[0-9.]+$/ && NF == 2 {
        v = $1; sub(/[+-]$/, "", v); u = substr(v, length(v)); n = v + 0
        if (u == "K") n /= 1024; else if (u == "G") n *= 1024; else if (u == "B") n /= 1048576
        printf "%.1f,%s\n", n, $2 + 0; ok = 1 }
        END { exit ok ? 0 : 1 }'
}
