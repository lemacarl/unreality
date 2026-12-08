# Build log

## 2026-10-20 — Phase 0 bootstrap
- Labels and milestones M1–M7 created; repo was empty, so one bootstrap commit (README, .gitignore) went directly to `main` (unavoidable on an empty repo; everything since goes via PR).
- Stack spike (#1): three researchers evaluated native Swift, Tauri/Electron + Swift sidecars, and Screenpipe/ActivityWatch. Decision: native Swift (ADR 0001); dependencies ADR 0002.
- Next: merge docs skeleton, create epics/issues, scaffold + CI.

## 2026-10-20 to 2026-10-22 — Cycle 1: M1 foundations and the start of M2
**Merged** (all squash-merged after independent review; privacy-labelled PRs also had a privacy/security review):
- #2 docs, ADRs 0001-0002 (native Swift; GRDB, XcodeGen, SwiftLint), templates, agent roles
- #51 SwiftPM core/platform packages and XcodeGen app shell (#10)
- #52 menu-bar status popover (#12)
- #53 Keychain secret store (#14)
- #55 CI: build, tests, SwiftLint and guard scripts, including a compiler-based backstop for the core import rule (#11)
- #57 clock/scheduler abstractions and the global pause hotkey (#15)
- #58 SQLite storage with GRDB, migrations and WAL-truncating retention hooks (#16)
- #63 settings window and settings store (#13)
- #64 activity source: frontmost app and window title via Accessibility (#17)
- #65 privacy filter, drop-before-storage and URL redaction (#20)
- #69 launch at login (#56)
- #70 session aggregation with anonymous exclusion boundaries (#21)

**In review:** #71 browser URL capture with site exclusion (#19).

**What review caught** (CI did not catch any of these): `blob:`/`view-source:` and percent-encoded hosts bypassing the site exclusion (#65), deleted data lingering in the SQLite WAL (#58), a midnight split that is wrong in time zones where DST starts at midnight and idle time that could be stored inside paused time (#70), a dangling Apple Event pointer (#71, still open), and several unverified claims in docs.

**Process notes:** branch protection on `main` is enabled by the PM (required check `ci`, 0 required approvals because reviewers share the owner's GitHub account; see #50). Rate limits interrupted several agents; work resumed from the saved worktrees or branches. Several PRs exceeded the ~400-line guideline; reviewers of #57, #58, #65, #69 and #71 judged them cohesive.

**Blocked / waiting on the owner:** licence choice and a second reviewer account (#50); M1 manual test session (to be filed); Apple Developer and Anthropic credentials later (M5/M7).

**Next:** rebase #71 onto `main`, re-review, then merge; idle detection (#18); timeline view (#22); wire the pipeline into the app; M3 screen capture. Open follow-ups: #54, #59, #60, #61, #62, #66, #67, #68, #72.

## 2026-12-02 — M1 review follow-up chores
**Merged** (squash, after independent code and functional reviews; #79 also had a privacy/security review):
- #81 compiler import backstop extended to `Tests/UnrealityCoreTests` (#60)
- #75 hotkey/scheduler follow-ups: main-thread check in the Carbon registrar's `deinit`, fake registrar matches the real one on a failed re-registration, timer test polls to a deadline (#62)
- #74 CI hardening: strict tool-versions loader for `$GITHUB_ENV`, HTTPS-only downloads, Dependabot for GitHub Actions (#61)
- #79 SecretStore follow-ups: one retry on a concurrent first write (`errSecDuplicateItem`), docs on blocking Keychain prompts and debugger visibility (#54)

**What review caught:** the tool-versions loader used a bash 4 construct that failed on the runner's bash 3.2 (CI caught it before review); the self-test ran the loader with whatever `bash` was on `PATH`; a failed retry reported "not found" instead of the duplicate; LLDB `p`/`expression` also show a `SecretValue`'s plaintext.

**Process notes:** `pull_request` runs are not being created on this repo, so each head was checked with a dispatched `ci` run on its exact SHA before merging. All four PRs added a CHANGELOG line at the same spot, so each merge needed `main` merged back into the others and a fresh run.

**Waiting on the owner:** three Actions settings from #61 (full-SHA pins, GitHub-owned actions only, fork-PR approval), added to #50; the real-Keychain suite for #79 (`needs-manual-test`).

**Follow-ups filed:** #85 (import backstop polish), #86 (track pause persistence, toggle feedback and hotkey rebinding), #89 (SecretStore hardening for M5 callers).

## 2026-12-02 — Privacy filter review follow-ups (#68)
**Merged:** #92 (squash, after independent code, functional and privacy/security reviews, two rounds). Bracketed hosts must be IPv6 addresses (optional `%25` zone ID); bare IPv6 is taken undecoded; hosts are decoded once, NFKC-mapped with ideographic and fullwidth full stops as `.`, and fail closed on default-ignorable code points; URLs with a host and an unknown scheme (`ftp:`, `wss:`, `devtools:`) fail closed; browser-internal password and wallet pages are recognised in canonical form. Adversarial tests for double encoding, encoded scheme separators and fullwidth/ideographic dots. The backslash item had already been fixed by #71.

**What review caught:** the sensitive-page check compared the raw host while the stored host was canonical, so `chrome://wallet./` or `chrome://password%2Dmanager/` were kept with their title (older gap, widened by the new mapping); bare `%3A%3A1` was decoded while bracketed hosts were not; docs overstated the match with browsers' UTS 46 mapping; the CHANGELOG contradicted the #19 entry. CI caught a SwiftLint cyclomatic-complexity violation.

**Follow-ups filed:** #94 (settings path and `about:` page decoding, M6 entry validation).


## 2026-12-02 — Idle time detection (#18)
**Merged:** #93 (squash, after independent code, functional and privacy/security reviews; code review took three rounds). `IdleSource` with `CGEventSourceIdleSource` (seconds since the last HID input, no permission) and `FakeIdleSource`; `IdleMonitor` polls every 5 s against `settings_idleThresholdMinutes`, dates transitions by the input, delivers them in order under one lock with a per-run generation, and reports a gap of at least the threshold between polls (sleep) as idle. `SpanAggregator` now ends idle only on `idleEnded`: a sample while idle changes which app resumes, and idle reported during paused, stopped or excluded time stores nothing (pause at 10, idle at 15, resume at 115 stores nothing in 10–115). `DatabaseManager.repairOpenSessions()` closes sessions a crash left open at their last stored event and deletes empty ones; the app runs it on the first database open of each launch. Not wired into capture yet.

**What review caught:** transitions could reach the handler out of order across threads (poll vs `stop()`), leaving a consumer idle forever now that samples no longer end idle; the first missed-poll catch-up had the same failure when the handler stopped the monitor; docs overstated how idle start and end are dated, what the catch-up covers, and that synthetic input never counts. CI caught a missing `import Foundation` and a test access-level error.

**Follow-ups filed:** #96 (sleep, wake and lock boundaries for capture), #97 (idle detection review notes); eager launch-time repair noted on #78.

## 2026-12-02 — Activity source review follow-ups (#67)
**Merged:** #100 (squash, after independent code, functional and privacy/security reviews, two rounds). `WorkspaceActivitySource` retries registering its AX observer (0.5, 1 and 2 s, while the app stays frontmost, asking the policy again) when a just-launched app times out, sends no Apple Event while a retry is pending, stops the previous app's observer on a nil activation, skips the lookup after a removal timeout and re-runs it on the next notification, and keeps the observer alive while a handler stops or restarts the source from its callback. `AppIdentity.isOwnBundle(_:)` (case-insensitive, `com.lemacarl.unreality` and anything under it) keeps future helpers app-only in the source, the fake and the coordinator. The manual AX test now renames the focused Finder folder (window-level title change). The second-snapshot item was already covered by #21.

**What review caught:** PRIVACY.md did not say the retry reads titles and URLs on a short timer; the own-bundle match was case-sensitive while the blocklist is not; a removal or lookup timeout left the focused window unwatched; Apple Events could reach an app that had just timed out on AX; stale "no polling" and cost notes. CI caught a SwiftLint function-body-length violation and a main-actor isolation error.

**Waiting on the owner:** the manual #17 AX run with the rename step (`needs-manual-test`).

**Follow-ups filed:** #99 (app-level capture checks once the source is wired), #101 (AX seam for unit-testing the retry, and a retry on a focused-window lookup timeout).

## 2026-12-02 — On-device OCR (#25)
**Merged:** #106 (squash, after independent code, functional and privacy/security reviews, two rounds). `OCRService` protocol with `OCRResult`/`OCRLine`/`OCRBox`/`OCRError` and `FakeOCRService` in the core; `VisionOCRService` (`VNRecognizeTextRequest`, fast level, no language correction, one serial queue, not cancellable) reads `CGImageBacked` images in the platform layer. `FrameTextRecognizer` turns a captured frame and its filtered sample into `FrameText` (capture time, bundle ID, trimmed lines above a clamped confidence threshold) for #26 to store. Text never appears in descriptions, dumps or errors. Not wired into the app yet; storing the text moved to #26.

**What review caught:** PRIVACY.md implied OCR text holds no titles or URLs, while it reads full address-bar URLs (with the query the filter drops) and title bars whatever the Accessibility state; it overclaimed that excluded apps' text is never read (notification previews from Messages and Mail, panels and share sheets are, and window exclusion depends on the ScreenCaptureKit capturer); "excluded-app data are never sent" contradicted that; `FrameText.appName` conflicted with the no-display-name storage rule (removed); the "no network" claim was hedged to Apple's documentation plus a manual check. CI caught SwiftLint `identifier_name` on `OCRBox.x`/`y`; review caught a missing `as CFAttributedString` before the build ran.

**Waiting on the owner:** the offline/firewall and accuracy spot-check in CONTRIBUTING ("OCR on device", `needs-manual-test` on #25).

**Follow-ups filed:** #109 (redact secrets and URL queries in OCR text), #110 (`ScreenshotImage: CGImageBacked`, needed before capture wiring); #26 carry-forwards commented on #26.

## 2026-12-02 — Screen capture foundation (#23)
**Merged:** #102 (core) and #103 (platform), both squash, each after independent code, functional and privacy/security reviews (#102 two rounds, #103 one round plus fixes). `ScreenCapturer` protocol, `CaptureExclusion` (blocklisted apps, Unreality itself and apps without a bundle ID always left out; redacted description), `CapturedFrame` and `FakeScreenCapturer`; `ScreenCaptureController` captures every 30 s only while running, permitted and a tracked sample that still passes the current rules is frontmost, re-filters at each tick, discards frames when a signal, pause, stop or blocklist change arrives mid-capture, ignores stale timer ticks, and reports `.captured(frame, during: sample)` or a data-free skip reason. `ScreenCaptureKitCapturer` checks the permission before touching ScreenCaptureKit, latches a refusal (stale grants), and draws only an include-list of on-screen windows of allowed apps on the main display (no owner-less windows, no own process, no wallpaper, no cursor). Not wired into the app yet.

**What review caught:** a known browser whose site could not be checked (incognito windows, Firefox, missing Automation or Accessibility, failed reads) would have been screenshotted even when on an excluded site; it now fails closed (`uncheckedSite`). PRIVACY.md overstated site exclusion (tab strip, other windows, PiP, notifications drawn by other processes, Safari private windows) and the no-prompt claim; a site added to the blocklist while frontmost kept being captured; the capturer fell back to a non-main display; a stale grant could make ScreenCaptureKit be asked every tick. CI caught SwiftLint `type_body_length` and `file_length` on the controller tests.

**Waiting on the owner:** the screen capture manual check in CONTRIBUTING ("Screen capture and Screen Recording (#23)", `needs-manual-test` on #23 and #103).

**Follow-ups filed:** #108 (capture timeout, Accessibility loss and wiring order before capture wiring, one shared capturer instance, own-window and revoke checks with the app's grant, multi-display, web apps behind other windows, Timeline window restoration from the #23 comment).

## 2026-12-02 — Duplicate-frame detection (#24)
**Merged:** #107 (squash, after independent code, functional and privacy/security reviews, one round plus fixes). `DuplicateFrameDetector` (pure core, `Sendable` value) reduces each frame to a `FrameFingerprint` (pixel size plus the mean luminance of a 128x72 grid, from a `GrayscaleBitmap` read through the new `LuminanceReadable` image protocol) and skips it when at most `settings_duplicateFrameTolerancePermille` thousandths of the cells (default 5, range 0–50, Settings > Capture) changed by more than 3/255 since the last kept frame. Unreadable frames, size changes and the first frame after `reset()` are always kept. Bitmaps, fingerprints and the detector print only sizes. Not wired into capture yet; fixture screens are drawn in code.

**What review caught:** the first test commit did not compile (a private fixture type on an internal property; CI caught it, no toolchain in the builder container). Docs overstated "0 skips only unchanged screens" (cell tolerance still applies), left out the transient grayscale copy, and the `LuminanceReadable` contract did not require the bitmap to come from the captured (already excluded) image, uncached and small. Resetting on every signal would turn dedupe off where titles churn (moved to #112).

**Follow-ups filed:** #111 (`ScreenshotImage`/`CGImageBacked` conforms to `LuminanceReadable`, rendered small), #112 (apply the detector in capture wiring: drop duplicates, reset on boundaries, pause, stop, blocklist and real sample changes).

## 2026-12-02 — Presence foundation (#30)
**Merged:** #117 (squash, after independent code, functional and privacy/security reviews, two rounds). `FaceDetector` protocol (`permission()` never prompts, `requestPermission() async`, `detectPresence() async throws(FaceDetectionError) -> PresenceSample`), `CameraPermission` (mirrors `AVAuthorizationStatus`), `FaceDetectionError` (domain and code only) and `PresenceSample` (start-of-check time and a yes/no flag; a reflection test pins exactly those two fields) with `FakeFaceDetector` in the core. The frame stays inside the implementation, so no presence image type exists in the core. No camera code yet (#31).

**What review caught:** the contract forbade logging the frame but not what is derived from it (face count, boxes, confidences), so a face count could have reached the unified log; "takes one frame" would have forced false absences from dark warm-up frames; nothing bounded how long a check could keep the camera on, or stopped overlapping checks; `sampledAt` had two meanings. CI caught metatype comparisons inside `#expect` that do not type-check.

**Carry-forwards:** commented on #31 (which camera, permission check before creating the capture input, time bound and cancellation, indicator light, no network, one detector instance) and #32 (no checks while paused or during excluded time, lock/sleep signal, injectable jitter) and #33 (storage of the two fields only, retention and delete-all, other people in view).

## 2026-12-02 — Battery, idle and lock gating for capture (#28)
**Merged:** #118 (squash, after independent code, functional and privacy/security reviews, two rounds). `CaptureGate` (pure core) is checked on every `ScreenCaptureController` tick before the activity rules and the permission read, and again when a capture returns: screen locked or session not on the console (`screenLocked`), no input for `idleThresholdMinutes` (`idle`, non-finite readings count as idle), Low Power Mode or on battery at or below 20% (`lowPower`). A frame returning after the gate closes is dropped with the gate's reason. `PowerSource`/`ScreenLockSource` protocols with fakes; `IOKitPowerSource` (pure, tested description parsing; a UPS never counts as battery) and `CGSessionScreenLockSource` (fails closed without a session dictionary or on-console flag). `gate:` is a required controller parameter.

**What review caught:** the first push did not build (platform files missing `import UnrealityCore`) and a later one used `kIOPSUPSPowerValue`, which IOKit does not define; no toolchain in the builder container, CI caught both. PRIVACY.md overstated "fails closed": the undocumented `CGSSessionScreenIsLocked` flag reads as unlocked when missing, leaving idle as the only fallback. The IOKit parsing was untested on battery-less CI runners, and a frame discarded mid-capture lost the gate's reason. Skip reasons are presence data, so capture wiring must keep them in memory only.

**Waiting on the owner:** the "Capture gating sources (#28)" manual check in CONTRIBUTING (`needs-manual-test` on #118).

**Follow-ups filed:** #119 (second, independent lock signal before capture wiring; display asleep and screen saver without a password); commented on #96 (re-emit a snapshot after unlock and wake once lock/sleep are activity boundaries) and #108 (#119 is a wiring prerequisite).

## 2026-12-02 — Capture store and recorder (#26)
**Merged:** #116 (store) and #120 (recorder), both squash, after independent code, functional and privacy/security reviews (three rounds on #116, two on #120). Migration `v2_captures` adds `captures` (thumbnail BLOB, OCR text, capture time, bundle ID) and `raw_captures` (tracked full-size JPEGs in an owner-only, backup-excluded `RawCaptures.noindex/`, each file created exclusively with mode 0600, UUID names only). `CaptureRepository` inserts only a `FilteredCapture`, which the privacy rules build after re-checking the bundle ID against the current rules and refusing thumbnails over 400 px or 200 KB; delete hooks for retention (#27) and delete-all (#43) use `secure_delete` and WAL truncation. `CaptureRecorder` runs OCR and encoding off the main actor, drops results after a pause, resume, stop or blocklist change (apps or sites), deletes a capture again if that happens during the write, and reports only to the session that took the frame. `ImageIOCaptureEncoder` redraws both images into sRGB and writes no metadata. Default retention for thumbnails and OCR text: 30 days. Not wired into the app yet.

**What review caught:** cleanup could have deleted the database if pointed at its folder; the sentinel and "no metadata" claims said more than the tests showed (the full-size JPEG would have embedded the display's colour profile, which can name the monitor); the thumbnail cap checked only the stated size; a pause, stop or blocklist change during the database write still stored the capture; a frame from an earlier session could be reported to a new sink; deferred wiring work was not tracked anywhere before `Closes #26`.

**Follow-ups filed:** #125 (in-flight cap, site defence in depth, storage-full reason, test gaps); recorder wiring prerequisites added to #108 (launch cleanup, synchronous delivery, wire only after #27, #110 for the encoder, never log the stored payload); comments on #27 (delete-hook carry-forwards), #43 (stop, wait, then delete), #109 (where redaction hooks in) and #110 (encoder needs the conformance). Manual checks on real frames come with capture wiring (#108).

## 2026-12-02 — Presence sampling scheduler (#32)
**Merged:** #124 (squash) after independent code, functional and privacy/security reviews (two rounds). `PresenceScheduler` in `UnrealityCore` calls `FaceDetector.detectPresence()` every 5 minutes ± 20% (a fresh one-shot delay of 4 to 6 minutes after every tick, from an injectable `RandomSource`), only while capture is running and a tracked activity that passes the current rules is frontmost (browsers without a checked site fail closed), never while `CaptureGate` blocks capture (locked, idle, low power), without camera permission (never requested) or while another app uses the camera (`CameraUsageSource`, fake only until #31). One check at a time; the gates are checked again just before the detector is called; pause, stop or a boundary cancels a check and drops its result. Not wired into the app yet.

**What review caught:** the check task was only queued after the gates passed, so a pause, stop or switch to an excluded app in that gap would still have opened the camera (result discarded, but the light on); fixed with a re-check at the start of the task and a regression test. The `FaceDetector` contract now says an already-cancelled call must not open the camera. The low-power gate had no test, and a gate closing mid-check reported `superseded` instead of the gate's reason. CI caught a trailing comma and an optional chain on a bound `self` (no toolchain in the builder container).

**Follow-ups filed:** #128 (same pre-check race in `ScreenCaptureController`, shared tracked-activity helper, test gaps); carry-forwards on #31 (cancelled-task clause, real `CameraUsageSource` covering any camera and failing closed) and #33 (feed unchanged signals with boundaries, sleep and dark wake, never log presence or skip reasons).

## 2026-12-02 — Raw-capture retention (#27)
**Merged:** #127 (squash, after independent code, functional and privacy/security reviews, two rounds). `RetentionJob` (core, `WallClock` + `Scheduler` injected) runs once when started (the launch check) and every 15 minutes: deletes full-size screenshots older than the raw-capture window (default 24 hours, the maximum; out-of-range stored values clamped), thumbnails and OCR text older than the content window (30 days), untracked capture files, and ends by truncating the write-ahead log. Each step's failure goes into a `RetentionReport` without stopping the others. A truncation blocked by another connection's read snapshot is reported as `StorageError.wipePending` and retried every run; a `raw_captures` row with a name the folder refuses is deleted and reported. Not wired into the app yet.

**What review caught:** the first push did not compile (a key-path argument inside `#expect` becomes a throwing call); the core tests reached GRDB directly, which CONTRIBUTING forbids (replaced by internal seams); every checkpoint error was reported as a harmless pending wipe (now only `SQLITE_BUSY`/`SQLITE_LOCKED`); `deleteCapture(id:)` hid a file error behind `wipePending`; PRIVACY.md promised deletion within 15 minutes of the window, which holds only while Unreality runs (nothing is deleted while it is quit, and clock skew is unbounded).

**Follow-ups filed:** #130 (activity event and session retention, not covered by any job yet); wiring steps added to #108 (order after `repairOpenSessions()`, consume reports and stop keeping full-size images if raw deletion keeps failing, log codes only, run on wake, one `DatabaseManager`); delete-all notes on #43 (stop and wait for a run, call `finishPendingWipe()`). Open non-blocking: counts lost when a step throws, future-dated captures, symlinked raw folder hardening, `#if DEBUG` for test seams.


## 2026-12-02 — Camera presence check (#31)
**Merged:** #131 (squash, after independent code, functional and privacy/security reviews, two rounds). `AVFoundationFaceDetector` (platform) reads the camera permission without prompting and checks it before the probe exists; an already cancelled task, a missing grant or an overlapping check (process-wide) never opens the camera. `CameraFrameProbe` uses the built-in camera only (never Continuity, external or virtual cameras), re-checks the grant, creates its capture session only then, drops 15 warm-up frames, runs Vision's `VNDetectFaceRectanglesRequest` on one BGRA frame inside the capture callback (only a Bool leaves it) and releases the camera before the caller resumes, on answer, error, 5 s timeout (after `startRunning()` returns) or cancellation. `AVFoundationCameraUsageSource` reports any camera in use by another app. The app gains `NSCameraUsageDescription` and the camera entitlement. Not wired into the app yet (#33).

**What review caught:** the first push did not build (`deviceAlreadyUsedByAnotherApplication` is iOS-only; macOS has `deviceInUseByAnotherApplication`); the manual LED step could not tell release by the code from the test process exiting (the integration test now runs two checks with 5 s pauses); PRIVACY.md overstated the timeout, "no copy" of the frame and the virtual-camera exclusion; revoked access (-11852) mapped to `failed` instead of `permissionDenied`.

**CI after merging main:** a unit test that created and stopped an `AVCaptureSession` stalled the test process for 60 s on CI (session now created only when a check opens the camera). Vision loading its models in parallel suites starved GCD for 5 to 60 s, which timed out the #27 retention test (its reader now runs on a dedicated `Thread`) and the `DispatchScheduler` test (hang guard 60 s instead of 10 s; assertion unchanged).

**Waiting on the owner:** the "Camera presence check (#31)" manual check in CONTRIBUTING (`needs-manual-test` on #131; checklist on #105).

**Follow-ups filed:** #132 (Continuity Camera discovery key, probe state-machine tests including proof that a cancelled probe opens no camera, long-lived discovery session, choosing a camera).

## 2026-12-02 — Presence in the timeline (#33)
**Merged:** #141 (squash, after independent code, functional and privacy/security reviews, three rounds). Migration `v3_presence` adds `presence_samples` (time and yes/no flag only). `PresenceRepository` and `PresenceRecorder` (the scheduler's sink) store only successful checks, in order on a serial queue; failed or skipped checks store nothing, and nothing is logged. `RetentionJob` takes the presence repository (no default) and deletes samples after the content window. The timeline reads samples in the same snapshot and shows one marker per check inside its session (at most 16), with a count and a note that a face may not be the user's, does not show they were working, and that time between checks is unknown. PRIVACY.md completes the Camera presence section. Not wired into the app yet (#108).

**What review caught:** hollow markers said "no one in view", claiming absence where the check only found no face (now "no face detected"); the optional retention argument let wiring silently skip presence purges; write order relied on task start order; the wiring and delete-all carry-forwards would have been lost when #33 closed (now on #108, #43 and #130).

**Follow-ups filed:** carry-forward comments on #108 (wiring), #43 (delete-all order, export) and #130 (retention alignment).

## 2026-12-02 — AI client (#34)
**Merged:** #122 (squash, after independent code, functional and privacy/security reviews, two rounds). `AIClient` protocol in `UnrealityCore` with text-only `AIRequest`/`AIMessage` (no image, document or binary field), optional `AIEffort`, redacted `AIResponse`, typed `AIClientError` (codes and identifier-like API error types only; `isRetryable` means worth rescheduling) and `FakeAIClient`. `ClaudeAIClient` (platform) calls `POST https://api.anthropic.com/v1/messages` (`claude-opus-5-5`, `anthropic-version: 2026-10-21`) over plain URLSession: opt-in `settings_aiSummariesEnabled` (default off) and the Keychain key are checked before every attempt, retries included; HTTPS only, endpoint fixed outside tests, redirects refused, no cookies, cache or credential storage, fixed `User-Agent`/`Accept-Language`, 10-minute timeout, at most 2 retries (429 except spend limit, 529, 5xx, dropped connection) with `retry-after` filtered to 0–1 day and waits capped at 30 s; no logging. Not wired into the app; tested only against a stub `URLProtocol`, never the real API.

**What review caught:** retries resent the same request with the old key after the user could have turned summaries off (now re-gated per attempt, with tests); a `retry-after: inf` header would have crashed the app; timeouts were retried although the server may still bill the reply; the server-side refusal fallback made every request depend on a beta and could rerun text on another model (dropped); the redirect refusal and "key not read when off" were not actually tested (now end to end with a counting store); `isValid` let through prefill and blank text the API rejects; the first push failed SwiftLint (nesting, complexity, `static_over_final_class`).

**Follow-ups filed:** #148 (408/409 and `x-should-retry: true`, jitter, test nits, `@concurrent` note); carry-forward comments on #35 (effort, `maxTokens`/empty/refused as no summary, no overlapping runs) and #39 (opt-in switch, key storage off the main actor, error messages, real-key manual check).

## 2026-12-03 — Blocklist settings (#42)
**Merged:** #145 and #146 (squash, after independent code, functional and privacy/security reviews, two rounds each). #145: `UserBlocklist` (user-added apps and sites, switched-off defaults) stored as one dictionary under `settings_blocklist` (not a `SettingKey`; `SettingValue` stays `Int`/`Bool`), read leniently (newer format switches no default off, stale switched-off defaults forgotten, counts-only descriptions); `BlocklistSettingsModel` applies every change to the app's single `PrivacyFilter` before saving; `BlocklistEntryValidation` refuses entries `Blocklist` would ignore (#94). #146: the Exclusions settings tab (add by bundle ID, app picker or domain/URL, remove, switch defaults off after a confirmation, Restore Defaults, VoiceOver announcements); `AppModel` creates the model first in `init`.

**What review caught:** PRIVACY.md did not say the preferences file now holds revealing strings; an entry covered by a broader default was refused and so lost if that default was later switched off (now stored); the app picker refused real bundle IDs `Blocklist` reads; the stored `version` was never read; the switch-off confirmation hung off a lazily built row, so it would not appear for defaults near the top.

**Waiting on the owner:** the "Exclusions tab (#42)" manual check in CONTRIBUTING (`needs-manual-test` on #146; added to #105). Whoever merges #143 second must keep `BlocklistSettingsModel` first in `AppModel.init`.

**Follow-ups filed:** #150 (unreadable stored value, more tests, localisation of category names); delete-all note on #43.

## 2026-12-03 — Capture runs in the app (#108)
**Merged:** #134 (real screenshot pixels for OCR, encoding and dedupe, #110/#111), #135 (capture timeout, at most two outstanding requests), #136 (independent lock signals, #119), #138 (Accessibility loss restarts the activity source, so a browser in front fails closed), #137 (OCR secrets filter, #109), #139 (`CaptureRuntime`: launch order, fan-out, duplicate-frame skipping, retention reports, #112/#99) and #143 (`CaptureServices` in the app on one database, #78). All squash, after independent code, functional and privacy/security reviews (two or three rounds each). Retention runs at launch, every 15 minutes and on wake; permission prompts appear only from the popover buttons; logs name steps only.

**What review caught:** a trust loss followed by a re-grant (and a grant followed by a revoke) between two checks went unnoticed (#138, three rounds); OTP punctuation, prefixed and quoted assignments, PEM bodies and bare URL paths escaped redaction (#137); a frame the recorder dropped stayed the dedupe reference, and the idle end at stop was lost (#139); quitting did not wait for the last activity write, and PRIVACY.md still said activity and retention were not running (#143).

**Waiting on the owner:** manual checks in #147 (capture with the app's own grants, gating, retention, quit; linked from #105). Browsers are not captured until Automation can be granted from the app (#142).

**Follow-ups filed:** #142 (Automation button), #147 (manual checks, absorbs #99), #154 (popover status and recovery), #155 (test gaps), #156 (OCR redaction gaps), #157 (capture correctness); carry-forward on #43 (wait for pending writes before delete-all).

## 2026-12-03 — Hourly summary generation (#35)
**Merged:** #152 (`HourlySummaryInput`, `HourlySummaryPrompt`, `HourlySummarizer` in the core): each hour's stored events and OCR text are put through the current privacy rules and OCR redaction again, sent as one bounded request (fixed system prompt, data in a tagged block, `effort: low`, 4,000 tokens), and the reply or error is mapped to a summary, a final "no summary" or a deferral. Tested against `FakeAIClient` with an exact prompt fixture; nothing calls the real API. Not wired into the app.

**What review caught:** screenshots that no stored span covered (a site blocklisted while its span was open, or a span still open at the hour's end) skipped the site re-check; now a kept span of the same frontmost app must vouch for each screenshot, and for browsers a kept web span with a URL (privacy). PRIVACY.md overstated the re-check: only the frontmost app is known per screenshot, so background windows of apps excluded later can still be sent (privacy). A 400 was final for the hour although it can come from app-controlled parameters; now deferred (code). Lint, a fixture that needed a raw-capture folder, and merge conflicts with #42/#108 docs.

**Waiting on the owner:** nothing new.

**Follow-ups filed:** #151 (store summaries and run them hourly: split spans at hour boundaries, cancel on rule changes, live rules, attempt caps, pause on account errors, time zone at run time).

## 2026-12-03 — Browser Automation from the app (#142)
**Merged:** #160 (squash, after independent code, functional and privacy/security reviews, two rounds). The status popover lists running Safari and Chrome-family browsers whose Automation permission is undecided or denied, read without prompting (`BrowserAutomationModel`, `RunningAppsSource`/`WorkspaceRunningApps`). "Allow <browser>…" alone shows the macOS prompt, and only for an undecided browser. A denied browser gets a link to System Settings instead. After a grant, the activity source takes a fresh snapshot, so a browser already in front is read at once. A skip caused by Automation is reported as `browserAutomationOff`.

**What review caught:**
- Two CI breaks, both before any test ran: a 121-character line, and an internal memberwise init used from tests.
- Browsers the user excluded were still offered the prompt (privacy).
- The prompt went to the process ID from the last refresh, which may since have been reused (privacy).
- A request also cleared the hung-browser timeout mark.
- After a grant, the browser in front stayed skipped until its next title change (code and functional).
- A test expectation shifted by the extra fail-closed tick.

**Waiting on the owner:** manual checks in #167 (signed build, real browsers; linked from #105).

**Follow-ups filed:** none. Deferred minor items are on the PR: a suspending-fake test for the one-prompt guard, `.unknown` states not shown, buttons shown while Accessibility is off, main-thread permission checks per browser, and the Settings URL on each macOS version (in #167). Two test files are near the 400-line limit and should be split before they grow.

## 2026-12-03 — Delete all data (#43)
**Merged:** #161 (storage: `DatabaseManager.deleteAllData()` empties every ordinary and virtual table except `grdb_migrations`, so presence checks and hourly summaries (#151) are covered without table-specific code, resets `sqlite_sequence` and `sqlite_stat*`, deletes every capture file, truncates the log, compacts and truncates again; `RetentionJob.stopAndWait()`, `CaptureRuntime.stopAndWaitForWrites()`, SQLite temp files kept in memory) and #163 (Settings > Privacy > Delete All Data… with a confirmation; `DeleteAllDataModel` and the `DataDeletionParticipant` hook; capture stops and its writes finish first, capture resumes afterwards, the timeline reloads). Both squash-merged after independent code, functional and privacy/security reviews, one round each. Settings and exclusions are kept on purpose.

**What review caught:**
- PRIVACY.md implied APFS local snapshots skip the full-size screenshots; they are volume-wide (privacy, blocking).
- Deleting from FTS shadow tables would corrupt a future index; `sqlite_stat4` could hold sampled keys.
- The sentinel test could not show that zeroing alone is enough without `VACUUM`.
- Capture could start in the middle of a delete run right after launch.
- A session close waiting for a retry could end a new session once IDs restart.
- The cleanup-pending message promised "within 15 minutes".
- The confirmation dialog did not name backups and snapshots.
- Status changes were not announced to VoiceOver.
- The message shown when the database could not be opened said there was nothing to delete.

**Waiting on the owner:** manual check for delete-all (CONTRIBUTING, `needs-manual-test` on #163; add to #105).

**Follow-ups filed:** #162 (export and capture-indicator polish, split from #43), #166 (decide whether to exclude the database from Time Machine); carry-forwards on #151 and #132 (join delete-all as a `DataDeletionParticipant` when wired).

## 2026-12-03 — Hourly summaries stored and run every hour (#151)
**Merged** (squash, each after independent code, functional and privacy/security reviews):
- #164: storage. Migration `v4_summaries`, `HourlySummaryRepository`, rows a newer build wrote come back as final `.unreadable`, and retention by hour start.
- #165: open activity spans flushed at hour boundaries (`SpanAggregator.flush`, `ActivityPipeline.flush(through:)`).
- #168: `HourlySummaryRunner.runOnce()`. Each completed local hour of the last 24 is summarised once. Attempts are capped at 3, and account errors pause the runner. Stored hours are matched by overlap, so a time zone change never resends an hour. Two review rounds.
- #171: scheduling. The runner runs 30 s after every local hour and runs never overlap. `stop()` blocks every run until `start()`. A rule change cancels and rebuilds the call, at most twice per hour per run. The `resume()` pause race is closed. Two review rounds.
- #172: app wiring in `CaptureServices`. It uses the live `PrivacyFilter` rules and waits for the flush to be written before it reads an hour. It catches up a minute after wake, stops for delete-all before capture stops, and shows a status line in Settings > AI.

**What review caught:**
- Changing to a time zone with a :30 or :45 offset would resend hours already final and reset their attempt counts (privacy, blocking).
- The account pause could not be lifted the way the status text said.
- A tick already firing, or `resume()`, could start a run after `stop()`, including during a delete-all erase (privacy, blocking).
- Rule-change rebuilds were uncapped, so each edit could cost one more billed request (privacy, blocking).
- An account error from the old key's call re-paused the runner after `resume()`.
- A reply arriving after summaries were switched off was still stored.
- A failure on every hour sent one request per hour per run.
- A regression test that would have passed without the fix.
- PRIVACY.md did not say that switching summaries on sends activity recorded before the switch (blocking).
- A catch-up run right at wake would spend an attempt offline.

**CI caught:** SwiftLint complexity, function body and parameter limits; a test type name clash; a test that raced the new `resume()` run.

**Waiting on the owner:**
- Manual check "Hourly summaries (#151)" in CONTRIBUTING (`needs-manual-test` on #172; add to #105).
- Decide on #39 whether switching summaries on should send the previous 24 h (disclose next to the switch) or start the lookback at switch-on.

**Follow-ups:** carry-forwards on #39 (call `start()`/`stop()` through `CaptureServices` on the switch, `resume()` on key save, URL-redaction setting through `filter.rules`) and on #151:
- retention margin when the clock moves back
- a failed flush storing `.noActivity`
- 429, 529 and offline errors counting toward the cap
- an immediate rerun after a deferral
- a deterministic test for the hand-off after `stop()`/`start()`

- **2026-12-03:** #174 merged: activity retention (#130). `RetentionJob` deletes activity events (window titles, URLs, idle spans) and closed sessions whose end is before the content window (`settings_contentRetentionDays`, default 30 days), events first; open sessions are never deleted, though their old events are. Decision: reuse the content window rather than a new setting, so activity, screen text, presence (answers the #141 note) and summaries all expire together. The app passes the shared database's activity repository.
  - **What review caught:** three PRIVACY.md sentences still said activity was kept (blocking); undocumented silent failure of the activity steps (only logged, `retentionFailing` ignores them); the claim that the hourly lookback is never cut short (not true with a 1-day window: one partial summary at the edge); clock-skew and open-session wording; the Settings footer now names summaries and says deletion happens while Unreality runs.
  - **Manual check:** comment on #105 (`needs-manual-test` on #174).
  - **Follow-ups:** #177 (skip WAL truncation in delete hooks that delete nothing). Activity step failures are not shown in the UI yet (status UI #154).

- **2026-12-03:** #181 merged: Screen Recording lost while running (#29). `ScreenCaptureController.access` (`granted`, `notGranted`, `lost`, memory only) tells a grant lost since launch (switched off, or stopped at macOS 15's monthly re-confirmation) from one never given. The popover shows "Screenshots paused" with "Open Screen Recording Settings…" (only opens System Settings) and "Check Again…" (the same request as "Allow Screen Recording…"); the menu-bar indicator (#162) shows it as blocked. Capture resumes at the next tick once the permission reads granted; where macOS keeps reporting the old refusal, "Check Again…" clears the capturer's refusal latch, now only when macOS reports the grant. #24 had already been done (#107).
  - **What review caught:** the first design cleared the refusal latch from the settings link, which could make ScreenCaptureKit ask (and possibly prompt) at a later tick while the grant was still off, and lose the race with the user re-granting (privacy, code and functional, blocking); PRIVACY.md named only one prompt button (blocking); copy that blamed macOS for every loss; a caption naming a button not shown; the manual check missed the race step, the "Quit & Reopen / Later" sheet and duplicate frames.
  - **CI:** green on the first run; two merges from main (CHANGELOG and ARCHITECTURE conflicts with #162).
  - **Manual check:** "Screen Recording lost and regained (#29)" in CONTRIBUTING (`needs-manual-test` on #181; added to #105).
  - **Follow-ups:** #183 (latch only set for `userDeclined`); the second bullet of #154 (settings fallback and relaunch hint) is covered; `lost` is not kept across relaunch.

- **2026-12-03:** #175 and #189 merged: daily summary rollup (#36). `DailySummaryInput` takes the stored hourly records of one local day (midnight to midnight in the user's zone, 23 or 25 hours across daylight saving changes, Santiago's midnight change included), counts hours with nothing to summarise or no summary, and is ready only after the hourly run following the day's end when no hour it may still summarise is waiting. `DailySummaryPrompt` builds one bounded request (hourly text on one line, angle brackets replaced, 1,500 Unicode scalars per hour, 30,000 per day, UTC offsets after a DST change; unlisted hours are unknown, not idle). `DailySummarizer` sends nothing until ready and non-empty, and never returns a reply that arrives after cancellation. Not stored or run in the app yet.
  - **What review caught:** a build break from a defaulted `clean` parameter used as a function value; readiness that only looked at pending rows (missing last hour, hours left by a pause or deferral, orphaned pending rows after a zone change or past the lookback); days built with `startOfDay` + 1 day overlapping in zones whose DST change is at midnight; the day and the clock zone passed separately; no per-day cap; a mislabelled "no recorded activity" count; PRIVACY.md wording.
  - **CI:** three merges from main for CHANGELOG conflicts while parallel threads landed; the entry now sits below the newest lines to avoid this.
  - **Waiting on the owner:** privacy decision D1 (decision card in the project thread, mirrored on #50): withhold hourly summaries written before a later exclusion from the day request (recommended), send them as stored, or skip the day.
  - **Follow-ups:** #179 (store and schedule daily summaries: table, retention, delete-all, run inside the hourly loop, lookback, D1, `now` from the clock), cross-link on #39.

- **2026-12-03:** #190 and #191 merged: first-run onboarding (#40).
  - **What it does:** at first launch (and once on existing installs) a welcome window explains each signal on six pages: apps, window titles and URLs, idle time, screenshots and screen text, camera presence (not used yet), AI summaries (off by default), and the user's controls. Capture starts only when the user presses "Start Capture"; until then the popover offers "Continue Setup…" and hides the capture controls. Completion is stored as a version (`settings_onboardingCompletedVersion`), so a later version that explains something new is shown again.
  - **Upkeep meanwhile:** `CaptureMaintenance` repairs crash-left sessions, removes untracked raw files and runs retention every 15 minutes while onboarding is pending, so expired data is still deleted; it records nothing.
  - **What review caught:** onboarding text that overstated privacy (raw screenshots "deleted within 24 hours", exclusions without their limits, Safari private windows and Chrome incognito windows behind others being captured, URL paths kept, the icon not showing every state, bank defaults); retention gated behind onboarding; a capture start racing delete-all; Dock-icon handoff between the onboarding and settings windows; a session repair that could run after capture opened a session.
  - **CI:** one lint failure (`CaptureServices.init` over 50 lines), fixed by a factory.
  - **Manual check:** #194 (linked from #105).
  - **Follow-ups:** #193 (stale Capture-tab footers); raise `OnboardingContent.version` when the camera is wired in (#31/#32) and when AI summaries can be switched on (#39).

- **2026-12-03:** #196 and #197 merged: permissions UX (#41).
  - **What it does:** `PermissionsOverview` (core) turns the states the app already reads without prompting into one row per permission: Screen Recording (on, off, turned off while running), Accessibility, Automation (summarised over the running supported browsers, each listed) and Camera ("Not used in this version", neither read nor asked for). Each row has what still works without it, and actions: ask macOS (button press only), Check Again after a lost Screen Recording grant, and a link to its Privacy & Security page. Settings > Permissions shows them and re-reads them when the tab appears and when the app becomes active. The popover's settings buttons now use the same links.
  - **What review caught:** degraded-mode texts that understated what is recorded (Accessibility off still records other apps' screenshots and screen text) or overstated it (Screen Recording off assumed titles and sites were still read); browsers that quit mid-read shown as "Denied"; a mixed denied/undecided state labelled "Denied"; no System Settings link on granted rows; the unused camera shown with a degraded mode; the macOS 15+ pane name "Screen & System Audio Recording"; settings links sent before a request to panes that list Unreality only after macOS asked (now secondary).
  - **CI:** one lint failure (`PermissionStatus.on` under `identifier_name`'s 3-character minimum), renamed to `granted`.
  - **Manual check:** Settings > Permissions on macOS 14 and 15/26, on #105.
  - **Follow-ups:** when presence is wired into the app (#108, #31/#32), pass the camera permission to `CaptureServices.permissionRows` instead of `nil` and add the camera request; display mappings (`symbolName`, `settingsLabel`) live in the app target without tests.

- **2026-12-03:** #162 done: data export and the capture indicator, in three PRs. #176 export storage: `DatabaseManager.exportData` writes every stored table in one read snapshot to a JSON file (staged privately, renamed into place) or a new owner-only CSV folder, without images, dates in ISO 8601 UTC, spreadsheet formulas neutralised. #178 capture indicator: the menu-bar icon and popover show running, paused, not recording, or activity recorded while screenshots wait or are blocked, with the reason. #182 export UI in Settings > Privacy, with export and Delete All Data never running together and the data folder refused as a destination. Decisions: individual presence checks are exported as stored (export belongs to the owner); exports are not re-filtered with current exclusions; an excluded app or site in front keeps the running icon so onlookers do not learn it (confirm on #50).
  - **What review caught:** a hidden partial file written beside the destination (privacy, blocking); CSV escaping missed `\r\n` and a quote followed by a combining mark (Character vs Unicode scalar); the indicator said "not recording" while activity was still recorded (blocking); the save panel let export and Delete All Data run together (blocking); a missing `return` after a new guard.
  - **CI caught:** SwiftLint `large_tuple`, `optional_data_string_conversion`, `void_function_in_ternary` and trailing commas; the CRLF field test; `AppModel.init` over the function body limit after onboarding (#40) landed.
  - **Manual check:** #184 (`needs-manual-test`, linked from #105).
  - **Follow-ups:** #185 (explain presence flags inside exports, before presence is wired), #186 (export robustness: file-identity folder check, EXDEV fallback, CSV BOM, cleanup tests), #187 (indicator test and duplicated popover text).

- **2026-12-03:** #199 and #201 merged: pause shortcut verification (#59), plus the stale Settings > Capture footers (#193).
  - **What it does:** `Hotkey.unsupportedReason` refuses combinations without Command or Control (macOS 15 refuses Option-only and Option-Shift-only), Command or Control plus one key, and default system shortcuts, before registering. `PauseHotkeyCheck` owns the shortcut's registration and status; Settings > General shows it with "Test Shortcut": the next press within 10 seconds is consumed and confirms it (remembered as `settings_pauseHotkeyVerifiedID`, shown as "worked when last tested" after relaunch and not re-checked). A failed test forgets it. The status popover flags a refused, untested or failed shortcut; the menu-bar icon does not change. The key label comes from the ASCII-capable keyboard layout (`UCKeyTranslate`).
  - **What review caught:** a press just after the test window resumed recording while paused (now a 3-second late window that only ever pauses); the SwiftUI `Settings` window may not fire `onDisappear`, so a test could swallow the next real pause press (now also cancelled on window close); lifecycle modifiers on a `Section` run per row, so the test could cancel itself (moved to one stable row); a second `activate()` reset a test or a failed result; dead-key flag passed as a bit index; Safari-style consent wording; the keyboard-layout read missing from PRIVACY.md.
  - **CI caught:** a 121-character line, `AppModel.init` over the body limit and a 6-parameter helper.
  - **Manual check:** on #105 (`needs-manual-test` on #201): test from Settings, a conflict held by another app, a German and a Russian layout, closing Settings mid-test and pressing right after, testing while paused, VoiceOver.
  - **Not done:** the OS status code in the refusal log, cancelling a test when Settings loses focus, refreshing the label after a layout change, offering the test in onboarding.

- **2026-12-03:** #202 and #204 merged: per-browser site reading (#72).
  - **What it does:** every browser's site reading is off by default. `OptInBrowserURLProvider` wraps the Apple Event provider, so a browser that is off is sent no Apple Event and never offered the Automation prompt. It reads as `notOptedIn`: its title is dropped, it is not captured while in front (`browserURLsOff` in the popover), and its windows (all channels) are left out of every screenshot (`ScreenCaptureController(alsoExcluding:)`). Settings > Privacy > Browser sites has one switch per browser. Safari turns on only after a dialog says its private windows are recorded like normal ones, and Arc, Brave and Edge show an unverified note. A browser that is on shows its Automation state and an "Allow…" button. A switch change refreshes the Automation list and reads the browser in front again at once. Onboarding goes to version 2, so existing users see it again before capture resumes.
  - **Behaviour change:** after updating, browser titles, sites and browser screenshots stop until each browser is turned on.
  - **What review caught:** browsers that were off were still captured behind other apps, so the "no screenshot" texts were untrue (now left out of the image); the Safari dialog was attached to a lazily created Form row and could fail to show (now on the Form); "Closes #72" would have closed the issue with its manual private-window checks still open; texts that read as if site reading were always on.
  - **CI caught:** SwiftLint `identifier_name` (a test variable named `on`).
  - **Manual check:** on #72 and #105 (`needs-manual-test` on #204): each browser off, on (Safari dialog, Allow…), off again; browsers that are off visible behind another app; the onboarding v2 reshow; Arc incognito, Edge InPrivate and Brave private/Tor windows (#72 stays open for these).
  - **Not done:** a core test for the `isTracked` opt-in filter (App target only); a popover title of its own for `browserURLsOff` ("Screenshots waiting" today) with a Settings button.

- **2026-12-03:** #206 merged: summary honesty guardrails (#38).
  - **What it does:** an hour with under 120 s of app and web time is not sent; it is stored as "no summary" (`insufficientData`). `SummaryGrounding` checks every hourly and daily reply on the Mac before it is stored. A reply is "no summary" and is never resent when it:
    - repeats a redaction marker;
    - names a dotted name or `#123` number that was not sent (parent domains, reversed bundle IDs and `<app>.app` pass);
    - states in digits more minutes than the app time allows (rounded up to 5, plus 2; the idle figure, quoted durations and "next"/"every" pass; a day allows 60 per summarised hour).

    The failed check is stored (`ungroundedMarker`, `ungroundedName`, `ungroundedMinutes`). Both prompts now say to name sites and files only as they appear.
  - **What review caught:**
    - honest replies rejected for good after being paid for: `zoom.us`, `2.5GB`, `10.30am`, and "last 24 hours" quoted from a title;
    - substring matching letting `Summarizer.swift` and `hub.com` through;
    - the minute cap counting idle time, which let "45 minutes" pass for 3 minutes of work;
    - skipping durations after "last" or "in" reopening that padding;
    - stale ARCHITECTURE rows;
    - a fixture span on the default blocklist.
  - **CI caught:** `return Issue.record(...)` in a Void test, and a 121-character fixture line.
  - **Limits (in PRIVACY.md):** a summary can still misread the data or invent a task without naming anything; one-letter extensions and per-app minutes are not checked; hourly summaries stored before #38 were never checked.
  - **Open product choices:** an ungrounded reply is final (no retry); an insufficient-data hour counts as "without a summary" in the day request; token counts of rejected replies are not kept.

- **2026-12-03:** #208 and #211 merged: day summaries stored and run in the app (#179).
  - **What it does:** migration `v5_daily_summaries` stores one row per local day (summary, "no summary" reason, "no activity" or a pending retry count), deleted with hourly summaries by retention and emptied by delete-all. After an hourly run that went through every hour, `HourlySummaryRunner` rolls up the previous local day and the day before it (catch-up), oldest first, on the same client, once each day is ready. Same off, stop, pause and three-attempt rules as hours; nothing is sent until #39 lets the user switch summaries on and store a key. D1 (owner): hourly summaries are sent as stored, even about apps excluded later.
  - **What review caught:**
    - retention deletes a day row by its start, so with a short content window the same day would have been sent again every hour (days before the content window are now skipped);
    - days rolled up after an hourly run that ended early (a give-up, a stale account error), breaking "one request per failing run";
    - any overlap with a stored day skipped the whole day after an eastward time zone change (now the stored day must cover more than half of it);
    - no test that the day's time is read from the clock at the call;
    - PRIVACY.md said summary text is never sent, and the switch-on text did not mention day requests (now bounded at about 72 hours old).
  - **CI caught:** the stale migrations list in `DatabaseManagerTests`, a rethrows key path inside `#expect`, and two lines over 120 characters.
  - **Manual check:** none possible until #39; the summaries check on #105 should cover a day summary then.
  - **Not done (#214):** a direct `coversMost` table test, a multi-run retention test, a 1-day window across a spring-forward day, `.disabled` and a stale account error for days; day-row deletes still go through `HourlySummaryRepository`.
- **2026-12-03:** #210 and #213 merged: project grouping rules (#37).
  - **What it does:** `ProjectRule` maps activity to a project by app (bundle ID pattern), site (domain plus optional path, on `/` boundaries) and window title text. Every condition set must match, the first matching rule wins, unmatched app and web time goes to the unassigned bucket and idle time to none. `ProjectTotals` sums time per bucket. Migration `v6_projects` stores projects and rules (`ProjectRepository`: add, rename, delete, replace rules in one global order; `ProjectRule.problem` says why a rule cannot match). Not shown or used in the app yet.
  - **Decisions:** projects and rules are configuration: Delete All Data keeps them (with their id counter, so ids are never reused) but the export includes them (the owner's data).
  - **What review caught:** a site entry with `://` in its query became a rule for another site (same bug fails open in the blocklist: #212); docs claiming titles hold file paths; PRIVACY.md still saying delete-all empties every table and export covers every table; project id reuse after a delete; ASCII-only case folding for names; a static member used without `Self.`.
  - **CI caught:** two-letter test parameter names; a 121- and a 122-character line. One run hung in an unrelated test step and was re-run. Migration renumbered from v5 to v6 after #179 took v5.
  - **Follow-ups:** #216 (delete-all and export text must name projects once a UI exists, editing UI hints, long-term totals, localhost, wiring into summaries).
- **2026-12-03:** #226 merged: CI unit tests no longer hang (#225).
  - **What it fixes:** about half of the day's CI runs, on main and branches, hung in `swift test` and were cancelled at 30 minutes. A diagnostic run with a stall watchdog sampled the stuck process: all three threads of Swift concurrency's cooperative pool were blocked (a sync Vision face-detection test, and two test fakes holding a capture insert and an export open inside `Task.detached`), while Vision's text recognition waited inside TextRecognition for a pool thread. Nothing could finish.
  - **What it does:** `BlockingWork` in `UnrealityCore` runs blocking work on a dedicated `Thread`; every `Task.detached { blockingCall() }` except the hourly summary runner's loop now uses it (capture insert and delete, export, delete-all, the timeline read, launch steps in core and app, retention stop and run, the Automation prompt, the writer wait before delete-all). CI's test step runs `scripts/ci/swift-test-watchdog.sh`: after 4 minutes without output it prints every test process's stacks with `sample`, stops them and exits 124. CONTRIBUTING now says never to block a pool thread on other work. The test run dropped from about 9 s to about 6 s; a looped run passed the suite 10 times in a row (before: hung on the first try, twice).
  - **What review caught:** stale "detached task" text in ARCHITECTURE; a missed launch-cleanup call site in the app; capture writes and the Automation prompt dropping to utility QoS with no priority escalation; a watchdog that killed any `xctest` on the machine and left processes running after Ctrl-C; and, in round 2, a watchdog that exited 0 when `swift test` was killed by a signal (`wait` on a background pipeline reports `tee`'s status; fixed with a subshell).
  - **CI caught:** a test function named `rethrows`.
  - **Follow-ups:** #227 (the hourly summary runner's repository calls and `DispatchScheduler`'s global queue).
- **2026-12-03:** #219, #220, #223 and #224 merged: M7 release groundwork (#45 to #48).
  - **What it does:** ADR 0003 (#47, #219) chooses Sparkle 2 for updates, off until the user turns checks on, with fixed headers, no cookies or cache, only this repository's GitHub Releases, and an EdDSA key kept on the owner's Mac; the integration is #221. The release workflow (#46, #220) builds unsigned first, then signs with Developer ID, notarises, staples and attaches a DMG to a draft release from a `v*` tag in the owner-approved `release` environment; every PR that touches release files runs an ad hoc dry run. The performance budget (#45, #223) sets CPU, memory, energy, disk and hang targets, with `scripts/perf/measure.sh` and a CI self-test. The release checklist (#48, #224) is the end-to-end session on a clean Mac before a release.
  - **Decisions:** the EdDSA private key never goes to CI, so the two signatures Sparkle checks stay in separate hands; the approval gate stops only people acting as someone else, so agent credentials are a documented risk with three ways out (#50).
  - **What review caught:** an app menu in a menu-bar app; GitHub's `_octo` cookie linking update checks; secrets on the runner during the build; a denylist entitlement check; `Package.resolved` not actually used by xcodebuild; an approval gate overstated; a memory-growth formula reporting two thirds of the real rate; the disk budget missing full-size screenshots; `top` MEM suffixes hiding the K and G units; failed `top` samples recorded as zeros; checklist steps that could not fail.
  - **CI caught:** the unit-test hang (fixed by #226) blocked the last two merges for about two hours.
  - **Owner-only steps:** signing and notary secrets, the tag ruleset, the `release` environment reviewer, immutable releases, the EdDSA key and the first signed test tag are on #50. #45 (measurements), #46 (first signed release) and #48 (the session for v0.1.0) stay open for their manual parts.
- **2026-12-08:** #231 to #236 merged: local MCP server (#230).
  - **What it does:** `unreality-mcp`, a command-line helper in `Contents/Helpers`, lets Claude Desktop or Claude Code read stored data over stdio (MCP 2026-07-28, plus 2025-11-25 and 2025-06-18). Five read-only tools: status, summaries, time totals, activity (titles tier) and screen text (screen-text tier). Every call checks the switches, rebuilds the privacy rules, clamps to the content window and opens the database read-only for that call only. Settings > MCP has the switches and the client configuration.
  - **Decisions (owner):** all three tiers, each behind its own off-by-default switch; summaries returned as stored, like the daily rollup (D1).
  - **What review caught:**
    - the helper read settings through a `UserDefaults` suite, so a client config's launch arguments (`-settings_blocklist '{}'`) or `defaults write -g` could clear exclusions or turn tiers on; it now reads the stored domain only (`persistentDomain(forName:)`), refuses arguments and `CFFIXED_USER_HOME`, and CI proves the isolation;
    - GRDB decoding errors that print whole rows;
    - invisible default-ignorable characters (variation selectors) in returned text;
    - an activity result that could pass 200,000 characters;
    - stdin unbounded for file input;
    - an import rule that a `swiftlint:disable` could switch off;
    - a no-network check that nothing proved could fail (now C probes in the self-test).
  - **CI caught:** short identifier names, cyclomatic complexity of the tool dispatch, and a main-actor test.
  - **Manual checks:** #237 (Claude Desktop and Claude Code connect, switches apply to the next call, no sockets, quarantined install).
