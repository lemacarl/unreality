# Performance budget (#45)

Unreality runs all day in the background, so it must be light on CPU, memory, battery and disk. This page sets the budget a release must meet and says how to measure it. The figures are targets set before the first measurement. Change them in the PR that records a measurement, and give the reason. A release that misses the budget needs a fix or a recorded decision before it ships.

## Workload
Measure with the default settings:
- a screenshot every 30 s, with on-device OCR at the `.fast` level;
- duplicate frames skipped before OCR (#24);
- each kept screenshot stores a thumbnail (at most 400 px and 200 KB), its OCR text and **a full-size JPEG** (native resolution, quality 0.8, often a few MB) in `RawCaptures.noindex/`, kept for 24 hours (`settings_rawCaptureRetentionHours`);
- idle polling every 5 s, retention every 15 minutes, a content window of 30 days, AI summaries off.

The presence check (#31) is not wired in yet. When it is, give it its own row. Use a typical working session: switching between an editor, a browser on sites switched on in Browser sites, and a chat or mail app.

## Budget
Measured on an Apple silicon Mac, with a Release build signed with a real identity, after a warm-up (see How to measure). Record the Mac model and display resolution with every result, because energy and disk figures differ between them.

| State | CPU (one core, Unreality's process) | Memory footprint | Energy (`top` POWER, run average) | Other |
|---|---|---|---|---|
| Capturing, user active, 30 min | Average ≤ 2% | ≤ 150 MB | ≤ 2 | Each capture tick (capture, duplicate check, OCR, store) ends within 5 s (Time Profiler) |
| Paused, idle, locked or Low Power Mode, 30 min each | Average ≤ 0.3% | ≤ 150 MB | ≤ 0.5 | No screenshot or OCR work (Time Profiler shows no `SCScreenshotManager` or `VNRecognizeTextRequest` frames) |
| Long run, 2 hours capturing | as above | Growth ≤ 10 MB/hour after the first 30 minutes (no leak) | as above | |
| Disk | | | | Database grows ≤ 50 MB per 8-hour working day; `RawCaptures.noindex` stays ≤ 3 GB once the 24-hour window is full |
| Main thread | | | | No hang over 250 ms during normal use (Instruments Hangs) |

Why these figures:
- **CPU.** 2% of one core is 0.6 s of CPU per 30-second capture tick, which leaves room for OCR.
- **Memory.** 150 MB is in line with other menu-bar utilities. ADR 0001 chose native Swift partly to stay this light.
- **Disk.** The database figure covers thumbnails, OCR text and activity. The full-size screenshots dominate disk use. They are bounded by the 24-hour window, not by the day, so they get a ceiling instead of a daily rate. A ceiling above 3 GB is a reason to lower the JPEG quality or the default window.
- **Energy.** The budget is judged on `top`'s POWER averaged over the run, which `measure.sh` reports. Activity Monitor's "Avg Energy Impact" column averages the last 12 hours (or since startup), so it cannot separate one state from another. Use Activity Monitor's live "Energy Impact" column only as a cross-check. Column names can change between macOS releases, so note the ones you used.

Unreality's own figures leave out work done for it elsewhere. ScreenCaptureKit's capture runs largely in `replayd` and WindowServer, and Vision may use the Neural Engine. For the capturing state, also note `replayd`'s CPU in Activity Monitor during the run, or take a system-wide `sudo powermetrics --samplers tasks -i 10000 -n 30` reading.

## How to measure
1. **Build Release** signed with your identity (set your team in `Config/Local.xcconfig`, see CONTRIBUTING "Local development"), and install it where the other manual checks expect it, so the permission grants hold:
   ```sh
   xcodegen generate
   xcodebuild -scheme Unreality -configuration Release -destination 'platform=macOS' -derivedDataPath DerivedData build
   rm -rf /Applications/Unreality.app && cp -R DerivedData/Build/Products/Release/Unreality.app /Applications/
   ```
   Quit other instances, open `/Applications/Unreality.app`, and let capture run for 5 minutes.
2. **Capturing:** `scripts/perf/measure.sh 30 10 capture.csv` while you work as described under Workload. Every 10 s it records Unreality's cumulative CPU time, its memory footprint and POWER from `top` (averaged over the whole interval), and the sizes of the database and the full-size screenshot folder. Samples go to the CSV as they come. Ctrl-C stops early and still prints a summary. It reads only process statistics and folder sizes, never activity data.
3. **Not capturing:** run `scripts/perf/measure.sh 30 10 paused.csv` while paused. Repeat with the Mac idle past the idle threshold, with the screen locked, and with Low Power Mode on. For the idle and locked runs, use `caffeinate -i scripts/perf/measure.sh …` so the Mac does not go to sleep.
4. **Long run:** `scripts/perf/measure.sh 120 30 long.csv 30`. The last argument skips the first 30 minutes when it computes memory growth (a least-squares slope per hour).
5. **Disk:** after an 8-hour working day, note the database growth from a full-day run, or scale a shorter run's database figure, which is noisy because of retention deletions and write-ahead-log truncation. Note the size of `~/Library/Application Support/com.lemacarl.unreality/RawCaptures.noindex` after more than 24 hours of use (`du -sh`).
6. **Instruments, capturing state, 10 minutes each:**
   - Time Profiler: note the top five call stacks by CPU. Filter to `SCScreenshotManager` and `VNRecognizeTextRequest` to see how long a capture tick takes, and check that a paused run has none.
   - Leaks and Allocations.
   - Hangs.
   Check the template names in your Xcode version.
7. **Record the results** in a comment on #45, or on the release's manual-test issue: Mac model, display resolution, macOS version, `measure.sh` output and the Instruments top stacks. Do not include window titles, screenshots, `.trace` files or any other personal data.

`scripts/perf/measure.sh --summarise FILE.csv [WARMUP]` prints the summary of an earlier run again. `scripts/perf/selftest.sh` checks the summary against a fixture with a known leak; CI runs it.

## Where to look first
These are the parts most likely to cost CPU or energy, taken from the architecture:
- **The App Nap opt-out.** `CaptureServices` holds a `ProcessInfo` activity (`userInitiatedAllowingIdleSystemSleep`) from start to stop, also while paused. It turns off App Nap's timer throttling, so it is the first suspect for the paused and idle energy rows.
- **Per-tick work:** ScreenCaptureKit capture, including an `SCShareableContent` fetch on every tick, duplicate-frame hashing, Vision OCR and thumbnail encoding. Duplicate frames skip OCR (`CaptureRuntime` returns before the recorder).
- **Full-size JPEG encoding and file writes** happen while the single database writer is held (ARCHITECTURE "Threading").
- **Timers.** The 30-second capture timer keeps firing while idle, locked or in Low Power Mode. Each tick only checks the gate, but it still wakes the app. Only pausing cancels it. Add to that the idle monitor's 5-second poll and retention every 15 minutes.
- **Main-thread calls:** the capture gate's WindowServer, lock and power reads (twice per captured tick), Accessibility calls for titles (0.25 s timeout each) and Apple Events for browser URLs (0.25 s each).
- **Storage:** inserts, and the write-ahead-log truncation after deletes (`secure_delete` makes deletes write zeros).

A fix must not weaken a privacy rule (docs/PRIVACY.md). For example, skipping the blocklist re-check before a capture to save time is not allowed.
