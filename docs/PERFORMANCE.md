# Performance budget (#45)

Unreality runs all day in the background, so it must be light on CPU, memory, battery and disk. This page sets the budget a release must meet and how to measure it. The figures are targets set before the first measurement. Raise or lower them in the PR that records a measurement, with the reason. A release that misses the budget needs a fix or a recorded decision before it ships.

## Workload
Measure with the default settings: screenshots every 30 s with on-device OCR (`.fast` level), duplicate frames skipped (#24), idle polling every 5 s, retention every 15 minutes, the content window 30 days, AI summaries off. The presence check (#31) is not wired in yet. When it is, add its own row. Use a typical working session: switching between an editor, a browser on sites switched on in Browser sites, and a chat or mail app. Each kept screenshot adds a thumbnail of at most 400 px and 200 KB (`FilteredCapture`) and its OCR text.

## Budget
Measured on an Apple silicon Mac, with a Release build signed with a real identity (ad-hoc Debug builds are slower and do not get the hardened runtime), after the first 5 minutes of a run.

| State | CPU (one core) | Memory (resident) | Energy | Other |
|---|---|---|---|---|
| Capturing, user active, 30 min | Average ≤ 2% | ≤ 150 MB | Activity Monitor "Energy Impact" average ≤ 2, never "High" | Each capture tick (capture, duplicate check, OCR, store) finishes within 5 s |
| Paused, idle, locked or Low Power Mode, 30 min | Average ≤ 0.3% | ≤ 150 MB | Average ≤ 0.5 | No screenshot or OCR work |
| Long run, 2 hours capturing | as above | Growth ≤ 10 MB/hour after the first 30 minutes (no leak) | as above | |
| Disk | | | | Data folder grows ≤ 100 MB per 8-hour working day at the defaults |
| Main thread | | | | No hang over 250 ms during normal use (Instruments "Hangs") |

Why these figures: a background tracker should not show up among the apps using significant energy, and Activity Monitor's "Avg Energy Impact" column is what users see. `top`'s POWER figure, which `measure.sh` reports, is close to but not the same as Activity Monitor's, so check the budget in Activity Monitor (Energy tab, Avg Energy Impact, after the run) and use `top` for trends. 2% of one core is about one second of CPU per 30-second capture tick, which leaves room for OCR. 150 MB is in line with other menu-bar utilities. ADR 0001 chose native Swift partly for this.

## How to measure
1. Build Release signed with your identity (`Config/Local.xcconfig`, see CONTRIBUTING "Local development"), quit other instances, open the app, and let capture run for 5 minutes.
2. Run `scripts/perf/measure.sh 30 10 capture.csv` while you work as described under Workload. It samples the app's CPU time, resident memory and `top`'s energy figure every 10 s and prints averages, peaks, memory growth per hour and the data folder's growth. It reads only process statistics and folder sizes, never activity data.
3. Pause capture and run `scripts/perf/measure.sh 30 10 paused.csv`. Then run it once more with the Mac idle (no input for longer than the idle threshold).
4. For the long run, `scripts/perf/measure.sh 120 30 long.csv`.
5. Profile the capturing state in Instruments for 10 minutes with the Time Profiler, Allocations (leaks), Hangs and Energy Log templates. Record the top five call stacks by CPU.
6. Record the results (Mac model, macOS version, `measure.sh` output and the Instruments top stacks, with no window titles, screenshots or other personal data) in a comment on #45, or on the release's manual-test issue.

## Where to look first
These are the parts most likely to cost CPU, from the architecture:
- **OCR and image work per tick:** ScreenCaptureKit capture, duplicate-frame hashing, Vision OCR and thumbnail encoding every 30 s. Duplicate frames should skip OCR entirely; check that they do.
- **Main-thread calls:** the capture gate's WindowServer, lock and power reads (twice per captured tick), Accessibility calls for titles (0.25 s timeout each), and Apple Events for browser URLs (0.25 s each).
- **Storage:** inserts, retention every 15 minutes, and write-ahead-log truncation after deletes (`secure_delete` makes deletes write zeros).
- **Timers:** the idle monitor's 5-second poll. It must not keep the Mac awake or cause many wakeups while paused.

A fix must not weaken a privacy rule (docs/PRIVACY.md): for example, skipping the re-check of the blocklist before a capture to save time is not allowed.
