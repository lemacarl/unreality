# Architecture

Stack: native Swift ([ADR 0001](decisions/0001-technology-stack.md)). Status: scaffold plus a menu-bar status item and popover driven by `CaptureStateStore` (#12), the Keychain secret store (#14), the SQLite storage layer (#16), a global pause hotkey (#15), a settings window backed by `SettingsStore` (#13), the frontmost app / window title activity source (#17) with browser URL capture (#19) and idle detection (#18), none wired into the app yet, the privacy filter in front of storage (#20), session aggregation of samples into stored events and sessions (#21, not yet wired into the app), launch at login via `SMAppService` (#56), a day timeline window over stored sessions (#22) and the screen capture controller with its `ScreenCapturer` protocol (#23, not wired into the app yet); no capture is recorded yet, so the timeline shows its empty state.

```mermaid
flowchart LR
  subgraph Platform[UnrealityPlatform - real OS integrations]
    A[ActivitySource] --- S[ScreenCapturer + OCRService] --- F[FaceDetector] --- K[KeychainSecretStore] --- C[AIClient impl]
  end
  subgraph Core[UnrealityCore - pure logic, fakes in tests]
    P[Privacy filter / blocklist] --> D[Dedupe + scheduler]
    D --> L[Event log]
    L --> DB[(SQLite via GRDB)]
    DB --> SUM[Summariser]
  end
  Platform --> P
  SUM --> C
  DB --> UI[SwiftUI menu bar, settings, timeline]
```

## Modules
- **UnrealityCore** — domain types, scheduler, dedupe, privacy filtering, retention, summarisation orchestration, storage schema. No OS imports.
- **UnrealityPlatform** — real implementations of every protocol.
- **App** — SwiftUI/AppKit shell, generated via XcodeGen.

## Menu bar and capture state
- `CaptureStateStore` (UnrealityCore) is the single source of truth for whether capture is `running` or `paused`. It is `@MainActor` and `@Observable` (Observation framework), exposes `state`, `isPaused`, `pause()`, `resume()`, `toggle()` and `onChange(_:)` (synchronous, cancellable change handlers for non-UI code such as `ActivityCoordinator`), ignores same-state writes, and starts in `running`. It holds state only; it is not persisted across launches. The global pause hotkey (#15) calls `toggle()`, and the capture pipeline (M3) will observe it.
- The app owns one store via `AppModel` (App/Sources/AppModel.swift), which `AppDelegate` (wired with `@NSApplicationDelegateAdaptor`) creates and keeps for the app's lifetime, so the global hotkey handler and SwiftUI share it. `UnrealityApp` shows it through a SwiftUI `MenuBarExtra` with `.window` style (a popover-like panel). The status item is a template SF Symbol (`eye` running, `eye.slash` paused) so macOS tints it for light and dark menu bars. The popover shows the state, a Pause/Resume button and Quit (Cmd-Q). Display strings and symbol names live in the app (`StatusPopover.swift`), not the core.
- The popover also shows the pause shortcut, or that it could not be registered, and a "Settings…" button (Cmd-,) that opens the settings window (see [Settings](#settings)).
- `MenuBarExtra` is sufficient for now; switch to `NSStatusItem` + `NSPopover` (ADR 0001) only if it proves limiting.

## Time and hotkeys
Protocols in UnrealityCore, real implementations in UnrealityPlatform, fakes in the core so tests and later features use them:

| Protocol (core) | Real (platform) | Fake (core) |
|---|---|---|
| `WallClock` (named to avoid `Swift.Clock`): `now()` | `SystemClock` | `FakeTime` |
| `Scheduler`: `schedule(after:repeating:_:)` returning a cancellable `ScheduledWork` | `DispatchScheduler` (`DispatchSourceTimer` on a given queue) | `FakeTime`: time moves only on `advance(by:)`, which runs due work in order |
| `HotkeyRegistrar` (`@MainActor`) | `CarbonHotkeyRegistrar` (`RegisterEventHotKey`; no Accessibility or Input Monitoring permission, sees only its own combination) | `FakeHotkeyRegistrar` with `press(_:)` |

`PauseHotkeyController` (core) binds a `Hotkey` to `CaptureStateStore.toggle()`. The default is `Hotkey.defaultPause`, Control-Option-Command-P (key code 35: a physical key position, labelled P on QWERTY layouts; other layouts may show a different letter there, and deriving the label from the layout is for the settings UI); override it in code via `AppModel(pauseHotkey:)`; the settings window shows it read-only and rebinding is not built yet. If registration fails the app logs the OS status and the popover says the shortcut could not be registered; it does not guess why. Only refusals the OS reports are detectable (for example a combination macOS does not allow). A registrar removes an earlier registration of the same combination before registering it again, so a failed re-registration leaves the combination unregistered and loses the old binding; rebinding (#13) must re-register the previous hotkey itself if the new one is refused. A combination held by another app, or a system shortcut, is not detected: `RegisterEventHotKey` returns `noErr` and presses may never arrive. So the menu-bar icon and popover, not the shortcut, are the source of truth for pause state. `CarbonHotkeyRegistrar` and `PauseHotkeyController` release their registrations in `deinit`, so they must be released on the main thread (their main-actor owner, `AppModel`, ensures this; `CarbonHotkeyRegistrar` checks it with `dispatchPrecondition` and will move to `isolated deinit` once the deployment target reaches macOS 15.4). Whether pause state persists across launches and how a toggle is confirmed are decided in M3 (#59). Launch at login: see [Launch at login](#launch-at-login).

## Activity source
Frontmost app and focused window title (#17). Protocols and fakes in UnrealityCore, real implementations in UnrealityPlatform; all main-actor bound and event driven (no polling).

| Protocol (core) | Real (platform) | Fake (core) |
|---|---|---|
| `ActivitySource`: `start(windowTitlePolicy:handler:)`, `stop()` | `WorkspaceActivitySource` | `FakeActivitySource` with `activate(_:title:)` and `setTitle(_:)` |
| `AccessibilityTrust`: `currentState()` (never prompts), `requestAccess()` (prompts; explicit user action only) | `SystemAccessibilityTrust` (`AXIsProcessTrusted`, `AXIsProcessTrustedWithOptions`) | `FakeAccessibilityTrust` |
| `BrowserURLProvider` (#19): `activeTabURL(of:)` (never prompts), `automationPermission(for:)` (never prompts), `requestAutomationPermission(for:)` (prompts; explicit user action only) | `AppleEventBrowserURLProvider` (Apple Events via `NSAppleEventDescriptor`, `AEDeterminePermissionToAutomateTarget`) | `FakeBrowserURLProvider` |

- **`ActivitySample`** is the raw, unfiltered sample type the privacy filter (#20) checks: `timestamp`, `trigger` (`snapshot` on start/resume, `appActivated`, `titleChanged`), `app` (`FrontmostApp`: bundle ID, localised name, process ID), an optional `windowTitle` and an optional `browserURL` (#19, a `BrowserURLReading`: `.url(String)` as the browser reported it, or `.unreadable(BrowserURLUnavailability)`; `url` is a shortcut for the string). `browserURL == nil` means only "not a web sample". The initialiser's `browserURL` parameter defaults to `nil`, so existing callers are unchanged. It is not a storage record; turning samples into `ActivityEvent` spans is a later pipeline step.
- **`WorkspaceActivitySource`** listens for `NSWorkspace.didActivateApplicationNotification`. Before reading a title it asks the `WindowTitlePolicy` closure; only if that allows it does it look up `kAXFocusedWindowAttribute`, read that window's `kAXTitleAttribute` via `AXUIElement`, and register an `AXObserver` on that one app for `kAXFocusedWindowChangedNotification` and the focused window's `kAXTitleChangedNotification` (run-loop source in the main run loop's common modes). Unreality's own processes are always app-only: its process ID and any bundle ID `AppIdentity.isOwnBundle(_:)` matches (the app's identifier or one nested under it, case-insensitively, for future helpers, #67); the policy is not asked and no AX call or observer targets them. The observer is torn down on every app switch (also when the system reports no frontmost app), on `stop` and when the policy later says no. When registering it times out (`kAXErrorCannotComplete`, common just after an app launches), the source retries through an injected `Scheduler` after 0.5, 1 and 2 s while that app stays frontmost and untracked, asking the policy again each time; an app switch or `stop` cancels the retry, and a successful retry emits `titleChanged` if the title differs from the last sample. The handler is always called last and may stop or restart the source from inside an AX callback; the callback holds its own reference to the observer until it returns. `titleChanged` is emitted only when the title actually changes. Every AX call is a synchronous round trip on the main thread. A 0.25 s messaging timeout is set on the app element and on each window element used (it applies per element), the focused window found when subscribing is reused for the title read, and AX calls stop after the first `kAXErrorCannotComplete` (including from removing the previous window's title subscription) until the app sends a notification, a scheduled retry runs or the app is activated again; a notification while no window is watched re-runs the focused-window lookup (#67), and no Apple Event is sent while an observer retry is pending. So an unresponsive app costs roughly one timeout per activation, plus one per observer retry (about four, roughly 1 s of main-thread blocking spread over 3.5 s, in the worst case), not the system default of about 6 s per call.
- **`ActivityCoordinator`** (core, `@Observable`) is the integration seam. It stops the source while `CaptureStateStore` is paused (so nothing is read) and restarts it on resume with a fresh snapshot, and drops any sample that arrives while paused or after `stop`. It reacts synchronously through `CaptureStateStore.onChange(_:)`, so a pause takes effect before anything else is read. It re-checks Accessibility trust on every sample and publishes it as `accessibilityTrust` (for a future settings/onboarding UI); without trust samples are app-only and title changes are dropped, even if a source ignored the policy. It never prompts. Trust granted while an app stays frontmost is picked up when the app calls `refreshAccessibilityTrust()` (for example when it becomes active again after System Settings), which restarts the source with a fresh snapshot if active and running; otherwise at the next app switch. It never allows titles for a process without a bundle ID (no exclusion list could match it) or for Unreality's own processes (its process ID, or a bundle ID `AppIdentity.isOwnBundle(_:)` matches, #67). It requires an `ActivitySampleFilter` (`allowsWindowTitle(for:)` before any title is read, `filter(_:)` on every sample): there is deliberately no pass-through filter in the sources, so nothing can wire the coordinator unfiltered; the privacy filter (#20) provides the real one. It also requires a `WallClock`, for the time of pause and stop boundaries. `start(_:)` delivers samples only; `startSignals(_:)` delivers `ActivitySignal`s: `.sample`, or `.boundary(ActivityBoundary)`, an anonymous marker carrying only a timestamp, sent where tracked activity stops: at the time of a sample the filter dropped (an excluded app became frontmost), and at the clock's time on pause and on `stop()`. A title change dropped for lack of Accessibility trust is not a boundary (the same app is still in use). Calling `startSignals(_:)` again while running first gives the previous sink a final boundary, as `stop()` does. See [Session aggregation](#session-aggregation).
- **Browser URLs (#19).** `KnownBrowser` (core, `BrowserURL.swift`) lists the browsers by bundle ID with how their URL is read (`safari`, `chromium` or `unsupported`, such as Firefox and web-app shells). `WorkspaceActivitySource` takes an optional `BrowserURLProvider`; only after the policy allowed a title, and only for a known browser, it asks the provider, on activation and on every focused-window or title notification, and emits `titleChanged` when the title or the reading changed (`BrowserURLReading.isUnchanged`: a flip to or from `.unreadable(.failed)` with the same title is not a change). `FakeActivitySource` does the same with an injected provider. `AppleEventBrowserURLProvider` checks Automation permission without prompting (`AEDeterminePermissionToAutomateTarget`, `askUserIfNeeded: false`) and sends nothing unless it is granted. A granted state is cached for the process until `resetCachedState()` (which sources call on every activation and on stop) or a permission error. It then sends `core/getd` events to the browser's process ID (never launching it) with a 0.25 s reply timeout each, stopping at the first failure: `ID  ` of window 1; then, addressed by that unique ID (`formUniqueID`), the Chrome family's `mode` (only `normal` continues), the window's `pnam`, which must equal the Accessibility title the source passes in (`focusedWindowTitle`; otherwise `.windowMismatch`), the tab URL (Safari `pURL` of `cTab`, Chrome family `URL ` of `acTa`), and `pnam` again, which must still equal the title (a tab switch between the reads gives `.windowMismatch`). Every event is sent with `kAEDoNotPromptForUserConsent`, so a stale cached grant fails with -1744 (`.automationNotDetermined`, cache cleared) instead of prompting. After a timeout the process gets no more events until the next reset, and the source sends none while the app is unresponsive to Accessibility, so a hung browser costs at most about one Accessibility and one Apple Event timeout per activation. The OS calls sit behind an internal `AppleEventClient` seam, so the mapping from replies and status codes is unit-tested with a fake. The app target has the `com.apple.security.automation.apple-events` entitlement (the hardened runtime blocks Apple Events without it) and an `NSAppleEventsUsageDescription`. The coordinator also withholds the URL wherever it withholds a title.
- **Idle time (#18)** is a separate source, polled rather than event driven:

| Protocol (core) | Real (platform) | Fake (core) |
|---|---|---|
| `IdleSource`: `secondsSinceLastInput()` | `CGEventSourceIdleSource` (`CGEventSource.secondsSinceLastEventType(.hidSystemState, kCGAnyInputEventType)`; no permission) | `FakeIdleSource` with `input()` |

  `IdleMonitor` (core, not actor bound) polls the source every 5 s on an injected `Scheduler` and reports `IdleTransition`s: `.started(lastInput)` once there has been no input for `settings_idleThresholdMinutes` (re-read on every poll), and `.ended(latestInput)` at the next input (more than 1 s after the last input before idle, to absorb jitter between the two clocks). Transitions are dated by the input, not the poll; the end is the latest input the noticing poll sees, so it can be up to one poll interval late. If the last input moved forward by at least the threshold between two polls without a poll seeing idle (the Mac slept), the gap is reported as `.started` then `.ended`; this cannot tell sleep from a process that did not run or a forward clock step (both err towards idle), and activity reported between waking and that poll moves the idle start to it, so capture wiring still needs sleep and wake boundaries. `stop()` reports `.ended` at the clock's time if idle, so no consumer is left idle; stop it after the capture boundary so that report is ignored. `start`, `stop` and polls are serialised by one recursive lock with a per-run generation, and the handler is called while it is held, so transitions arrive in order and none after `stop()` returns. The handler runs on the scheduler's thread (on the caller's for `stop()`'s report); it may call `start`/`stop` but must not wait on another thread that calls them or `isIdle`, and those callers wait while it runs. `ActivityPipeline.receive(_:)` takes the transitions (see [Session aggregation](#session-aggregation)). The monitor knows nothing about pause or exclusions; the aggregator enforces those. Not wired into the app yet, like the activity source.

## Screen capture
`Sources/UnrealityCore/Capture` (#23): when screenshots are taken and what they must leave out. The ScreenCaptureKit implementation lives in UnrealityPlatform. It checks the permission before asking ScreenCaptureKit for anything (asking for shareable content without a grant shows the system prompt) and maps errors to domain and code only (`SCStreamError.userDeclined` is `permissionDenied`); the mapping, the window allow rule (`allows(bundleID:processID:ownPID:exclusion:)`) and the no-prompt path are unit-tested through injected permission closures, the capture itself is a manual check (`UNREALITY_SCREEN_TESTS`, CONTRIBUTING.md). Duplicate-frame detection (#24), OCR (#25), storage (#26) and battery/idle/lock gating (#28) build on it.

| Protocol (core) | Real (platform) | Fake (core) |
|---|---|---|
| `ScreenCapturer` (`Sendable`): `permission()` (never prompts), `requestPermission()` (prompts; explicit user action only), `capture(excluding:) async throws(ScreenCaptureError) -> CapturedFrame` (never prompts) | `ScreenCaptureKitCapturer`: `CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`; fresh `SCShareableContent` (on-screen windows, no desktop windows) per capture, an include-list filter `SCContentFilter(display:including:)` of the windows whose owning app is allowed (not excluded, not Unreality's own process ID, not owner-less), and `SCScreenshotManager.captureImage` of the main display, full pixel size, no cursor. Returns a `ScreenshotImage` (`CGImage`) | `FakeScreenCapturer`: settable permission, `nextError`, `whileCapturing` hook, records each `CaptureExclusion` |

- **`CaptureExclusion`** decides, per running app, whether all its windows are left out of the image: apps on the `Blocklist`, Unreality itself (`AppIdentity.bundleIdentifier`) and apps without a bundle ID (fail closed). The capturer applies it to every running app, so an excluded app's windows are left out even when visible behind another window.
- **`CapturedFrame`** is the capture time and an image (`CapturedImage`: pixel size only; the platform wraps its native image, and #24/#25 add what they read). It is held in memory only and its `description`/`dump` show only time and size.
- **`ScreenCaptureController`** (`@MainActor`, `@Observable`) ticks every `interval` (default 30 s) on an injected `Scheduler` and reports a `ScreenCaptureOutcome` per tick: `.captured(frame, during: sample)` (the filtered sample that was frontmost, for #26) or `.skipped(reason)` (`noTrackedActivity`, `uncheckedSite`, `permissionNotGranted`, `busy`, `superseded`, `failed`; no captured data). It cancels its timer while `CaptureStateStore` is paused (via `onChange`) and restarts it on resume; each timer has an ID, so a late tick from a cancelled timer (a non-main scheduler hops to the main actor) is ignored. It takes the coordinator's `ActivitySignal`s through `receive(_:)` and keeps the latest sample (a boundary clears it; it starts with none, so start it before the coordinator to see its first snapshot). At each tick the latest sample is filtered again with the `PrivacyFilter`'s current rules (an app or site excluded while frontmost stops capture), and a known browser sample without a checked URL is skipped as `uncheckedSite` (fail closed: private windows, missing permissions, unsupported browsers). Before each capture it re-reads the permission without prompting (published as `permission`; `refreshPermission()` for when the app becomes active) and builds the exclusion from the filter's current blocklist. One capture at a time; a frame is discarded (`superseded`) if any signal, pause, stop or blocklist change arrived while it was taken. `waitForCapture()` awaits the capture in progress. It runs beside `ActivityPipeline` on the same signals; fanning them out to both is part of capture wiring, which must also stop capture on Accessibility loss while a browser is frontmost, and comes after #24 and #28.
- Tests (`ScreenCaptureControllerTests`, fake clock and capturer): interval, gating on samples and boundaries, browsers without a checked site, apps and sites excluded while frontmost, pause/resume and stale ticks, exclusion from live rules and its edge cases, permission missing and revoked (never prompting), failures, superseded (signal, boundary, pause, restart) and overlapping captures, stop.

### OCR (#25)
`Sources/UnrealityCore/Capture/OCRService.swift`, `FrameText.swift`; `Sources/UnrealityPlatform/VisionOCRService.swift`.

| Protocol (core) | Real (platform) | Fake (core) |
|---|---|---|
| `OCRService` (`Sendable`): `recognizeText(in: any CapturedImage) async throws(OCRError) -> OCRResult`; on device only, stores and sends nothing | `VisionOCRService`: `VNRecognizeTextRequest`, `.fast` level and no language correction by default, run on one serial background queue (not cancellable; `revision` not pinned, so output can change across macOS versions); reads images that conform to `CGImageBacked` (platform), and throws `.unsupportedImage` for any other | `FakeOCRService`: settable `result`, `nextError` (once), records each image's size |

- **`OCRResult`** is a list of `OCRLine`s (text, confidence 0...1, `OCRBox` normalised with a bottom-left origin, as Vision reports it). **`OCRError`**: `unsupportedImage` or `failed(domain:code:)`, never text.
- **`FrameTextRecognizer`** turns a `.captured(frame, during: sample)` outcome into **`FrameText`**: capture time and bundle ID from the (already filtered) sample (no display name, title or URL), and the trimmed lines, dropping blank ones and those below `minimumConfidence` (default 0). It is what #26 stores; wiring it to the controller is part of capture wiring.
- `OCRLine`, `OCRResult` and `FrameText` never show their text in `description`, `debugDescription` or `dump`.
- The ScreenCaptureKit capturer's image type conforms to `CGImageBacked` once both have landed.
- Tests: `OCRTests` (fake, redaction, attribution, cleaning, errors, and fake capturer -> controller -> recognizer), `VisionOCRServiceTests` (Core Text-rendered text recognised at both levels, blank image, unsupported image).

## Repository layout
| Path | Contents |
|---|---|
| `Package.swift` | SwiftPM manifest: `UnrealityCore`, `UnrealityPlatform` libraries and their test targets |
| `Sources/UnrealityCore` | Pure logic, the privacy filter (`Privacy/`), session aggregation (`Aggregation/`) and storage (`Storage/`). Allow-listed imports only (Foundation, Dispatch, Observation, Synchronization, RegexBuilder, GRDB); other imports are a lint error (`core_no_os_imports`, and `core_tests_no_os_imports` for `Tests/UnrealityCoreTests`, which also allows UnrealityCore and Testing). Regex-based guard, backed in CI by a compiler check of the module's actual imports (`scripts/ci/check-core-imports.py`) |
| `scripts/ci/` + `.github/workflows/ci.yml` | CI workflow and its guard scripts; pinned tool versions in `scripts/ci/tool-versions.env` |
| `Sources/UnrealityPlatform` | Real OS integrations; depends on the core |
| `Tests/` | Swift Testing suites per library |
| `App/` + `project.yml` | Menu-bar app shell (`LSUIElement`, macOS 14, bundle ID `com.lemacarl.unreality`); `Unreality.xcodeproj` is generated by XcodeGen and gitignored |
| `App/Sources` | `UnrealityApp` (scenes), `AppModel`/`AppDelegate`, `StatusPopover`, `SettingsView`; `App/Unreality.entitlements` is written by XcodeGen from `project.yml` (Apple Events, #19) |
| `Config/` | `Signing.xcconfig` (ad-hoc default) with an optional, gitignored `Local.xcconfig` override |

## Swift language mode
**Swift 6 language mode** for every target (`swiftLanguageModes: [.v6]` in `Package.swift`, `SWIFT_VERSION = 6.0` in `project.yml`), built with the Swift 6.2 toolchain (Xcode 26). Reasons: complete strict concurrency checking from the first line of code is far cheaper than migrating later, and the capture/OCR/presence pipeline is concurrent by nature, so data races should be compile errors. Tools version is 6.0 so slightly older Swift 6 toolchains (e.g. on CI runners) still resolve the package. Tests use Swift Testing.

Considered and not enabled: Swift 6.2's default MainActor isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` / `.defaultIsolation(MainActor.self)`) and the "approachable concurrency" upcoming features. Most of the code is background capture, OCR and storage, so implicit MainActor isolation would push work onto the UI thread by default, and the packages and the app shell should share one set of rules. UI types are annotated `@MainActor` explicitly. Revisit for the App target if the annotation noise grows.

Revisit the mode if a required Apple framework is unusable under strict concurrency; in UnrealityPlatform prefer a local `@preconcurrency import` over dropping the mode (in UnrealityCore the import allow-list still applies).

## Settings
Non-secret user configuration (#13). Protocol and typed values in UnrealityCore (`Settings.swift`), the real store in UnrealityPlatform:

| Type | Module | Role |
|---|---|---|
| `SettingValue` | core | Property-list primitive a store can hold (`Int`, `Bool`). `SecretValue` does not conform, so a secret cannot be written to settings |
| `SettingKey<Value>` | core | Storage name, default and sanitiser (integer keys clamp to a range, exposed as `range` for UI bounds). Missing or wrong-typed stored values read as the default; out-of-range ones are clamped on read and write. Shipped names are never renamed |
| `AppSettings` | core | The settings that exist so far (below) and `allNames`. Every name starts with `AppSettings.namespace` (`settings_`; no dot, because KVO and `@AppStorage` treat a dot as a key path), so app settings cannot collide with keys macOS or frameworks write into the same defaults domain (window frames, for example) |
| `SettingsStore` | core | `value(for:)`, `setValue(_:for:)`, `removeValue(for:)`; `Sendable`, synchronous |
| `InMemorySettingsStore` | core | Fake for tests and previews (`setRawObject` simulates stale or hand-edited data) |
| `UserDefaultsSettingsStore` | platform | Real store; the app uses `UserDefaults.standard` (domain `com.lemacarl.unreality`), tests a throwaway suite |
| `SettingsModel` | core | `@MainActor @Observable` cache over a store for SwiftUI: `model[key]` reads and writes (sanitised, written through at once), `reset(_:)` restores the default |

Contract (unset reads as default, set replaces, remove restores the default and is idempotent, keys independent, wrong types read as the default) is unit-tested against the fake (`SettingsStoreContractTests`) and against UserDefaults (`UserDefaultsSettingsStoreTests`, including persistence across store instances).

| Setting (`AppSettings`) | Default | Range | Read by |
|---|---|---|---|
| `settings_idleThresholdMinutes` | 5 | 1–60 | `IdleMonitor` (#18), on every poll |
| `settings_rawCaptureRetentionHours` | 24 | 1–24 | raw-capture retention job (#27), which sets the final default; placeholder, not enforced |
| `settings_contentRetentionDays` | 30 | 1–365 | thumbnails and OCR text of kept screenshots (#26 sets the default of 30 days); enforced by the retention job (#27) through `CaptureRepository.deleteCaptures(capturedBefore:)`, not yet |

The window is a SwiftUI `Settings` scene (`App/Sources/SettingsView.swift`) with tabs General (launch at login; pause shortcut, read-only, and whether it registered; rebinding is not built), Capture (idle threshold; screen capture stub), Privacy (retention windows; blocklist stub) and AI (stub; the API key will go to the Keychain, never settings). `AppModel` owns the `SettingsModel`.

### Bringing the window to the front (#66)
A click in the menu-bar popover does not make an `LSUIElement` app active, so a window it opens can land behind the frontmost app (a synthetic Accessibility press in review left it off screen, with AppKit logging "ordered front from a non-active application"). The popover therefore opens settings through `SettingsWindowPresenter` (core), owned by `AppModel`, over an `AppActivation` protocol (`AppKitAppActivation` in UnrealityPlatform, `FakeAppActivation` for tests):

1. If the app is an accessory, switch it to the regular activation policy (an accessory app cannot reliably take focus), then activate it and call `openSettings`.
2. On the next run-loop turn, when the window exists, activate again and order the window front explicitly (`makeKeyAndOrderFront`, then `orderFrontRegardless`, which works even if macOS declined the activation). If the window is not there yet it retries on the following turns, up to three in all, and `AppKitAppActivation` logs (no user data) each time it finds no settings window.
3. When the window closes (`NSWindow.willCloseNotification`), restore the accessory policy. So a Dock icon and app menu show only while settings are open.

The window is recognised by SwiftUI's identifier for the `Settings` scene window (`com_apple_SwiftUI_Settings_window`), which is not public API: if it changes, the window still opens and is activated, but is not ordered front explicitly, the Dock icon stays until quit, and the log line "No settings window found" appears in Console. The ordering is unit-tested with the fake; that the window really ends up in front with focus is a manual check on macOS 14 and 26 (CONTRIBUTING, "Manual checks"), not yet confirmed on real clicks.

## Launch at login
Launch at login (#56, ADR 0001: `SMAppService`). Protocol, fake and model in UnrealityCore (`LoginItem.swift`), the real service in UnrealityPlatform:

| Type | Module | Role |
|---|---|---|
| `LoginItemService` (`@MainActor`) | core | `status()` (no side effects), `register()`, `unregister()` (typed throws `LoginItemError`), `openLoginItemsSettings()` |
| `LoginItemStatus` | core | `notRegistered`, `enabled`, `requiresApproval`, `notFound`; `isRequested` is true for `enabled` and `requiresApproval` |
| `LoginItemError` | core | Operation plus the error's domain and code only (no localised text, which may name paths), so it is safe to log |
| `FakeLoginItemService` | core | Test double: settable status, injectable errors, call counts |
| `LaunchAtLoginModel` | core | `@MainActor @Observable`, owned by `AppModel`: `status`, `isEnabled`, `lastError`, `refresh()`, `setEnabled(_:)`, `openLoginItemsSettings()` |
| `SMAppServiceLoginItemService` | platform | `SMAppService.mainApp` (the app itself, no helper bundle); `SMAppService.openSystemSettingsLoginItems()` |

- **macOS is the source of truth.** The status is read from `SMAppService` on every `refresh()` and after every change, never cached across launches or mirrored into settings/UserDefaults, because the user can change it in System Settings > General > Login Items at any time. The General tab re-reads it when it appears and whenever the app becomes active again.
- **Off by default, never silent.** Nothing registers at launch or on first run; only the user's toggle calls `setEnabled(_:)`. A toggle to the state already in effect calls nothing.
- **`requiresApproval`** (registered, but the user must allow it in Login Items) shows the toggle as on, explains that approval is needed and offers an "Open Login Items Settings…" button.
- **Errors** are kept in `lastError` and shown in the tab with the code; the status is re-read either way, and once the status shows the request took effect despite the error (right away, or on a later `refresh()`, for example after the user fixed it in System Settings), the error is dropped. Unknown future statuses map to `notFound` (off).
- Registration needs a signed app in a stable location; ad-hoc and unsigned dev builds may report `notFound`, fail, or leave stale entries (CONTRIBUTING.md, "Manual checks"). Unit tests use the fake; only the status and error mapping of the real service is unit-tested.

## Secrets
Secrets (the Claude API key) live only in the macOS Keychain (#14). `UnrealityCore` declares the `SecretStore` protocol (ADR 0001 calls it `KeychainStore`), the `SecretKey` / `SecretValue` types, `SecretStoreError`, and the `InMemorySecretStore` fake used by tests and previews. `UnrealityPlatform` has `KeychainSecretStore`, built on the Security framework.

- Each secret is a generic-password item: service = the store's namespace, account = `SecretKey.rawValue` (the API key is `claude-api-key`). The app uses the default service, the bundle ID `com.lemacarl.unreality`; tests inject a unique service so they never touch real items.
- Items live in the login (file-based) keychain, not the data-protection keychain, which would need a keychain-access-groups entitlement and a real signing identity. Items are not synchronised to iCloud. macOS may ask the user to allow access when the app's signing identity changes (for example between ad-hoc builds).
- A first write that races another writer (update finds no item, then add reports `errSecDuplicateItem`) retries the update once; unit tests cover it through an internal `KeychainItemAPI` seam with scripted statuses.
- Keychain calls are synchronous and may block until the user answers an access prompt, so callers (the AI client and settings UI in M5) must call the store off the main actor.
- No logging of secret values. `SecretValue` redacts itself in `description`, `debugDescription`, string interpolation and `dump`; the plaintext is only available through `reveal()` at the point of use. This is not memory protection: a debugger's variable view (Xcode, LLDB `frame variable` / `v`, `p` / `expression`) reads the stored property and can show the plaintext. `SecretStoreError` carries only the key name and a status code.
- Contract (get missing = `nil`, set inserts or replaces, remove is idempotent, keys independent) is unit-tested against the fake; the same checks run against the real Keychain only on demand (`UNREALITY_KEYCHAIN_TESTS=1`, see CONTRIBUTING.md, "Manual checks").
- The settings UI for entering the key arrives in M5; until then nothing in the app reads or writes it.

## Privacy filter
`Sources/UnrealityCore/Privacy` (#20): a pure function layer between capture sources and storage, with no capture or UI code. Behaviour, defaults and limits: [PRIVACY.md](PRIVACY.md#privacy-filter).

- **`PrivacyRules`** (`Sendable` value, usable off the main actor) holds the `Blocklist` (default `Blocklist.defaults`, built from `DefaultExclusions`) and the `URLRedaction` (default `keepPath`). It answers two questions:
  - `allowsWindowTitle(for: FrontmostApp)`: false for excluded apps and for apps without a bundle ID.
  - `filter(_: ActivitySample) -> ActivitySample?`: drops excluded apps (including app-only samples) and strips the title of an app without a bundle ID. For browser samples (#19) it also drops excluded sites, extension pages, browser-internal password/payment/wallet pages and uncheckable URLs, replaces the URL by its redacted form, drops the title of `about:`/`data:` pages, and drops the title of a `KnownBrowser` sample without a readable URL. It is idempotent.

  It also builds the only storable type:
  - `evaluate(_:until:url:source:sessionID:)` returns `.keep(FilteredEvent)` or `.drop(PrivacyDropReason)`. The reasons are `excludedApp`, `excludedSite`, `uncheckableURL`, `excludedExtensionPage` and `excludedBrowserPage`, and they carry no captured data. It uses the sample's `browserURL`; the optional `url` argument overrides it.
  - `event(from:until:url:source:sessionID:)` is the optional form; `idleEvent(from:until:source:sessionID:)` builds an idle span.

  Building an event re-applies `filter(_:)`, so a raw sample cannot bypass it. A URL makes a `.web` event, after the site check and redaction (in `URLRedaction.swift`): wrapped `blob:`/`view-source:`/`filesystem:` URLs are checked by their inner URL; extension pages and browser-internal password pages are dropped; host-less URLs fail closed, except `about:` and `data:`; a `\` before the query or fragment fails closed (browser/Foundation parser differential); hosts are canonical (percent escapes decoded, lowercase punycode, `Blocklist.canonicalHost`), and a host that cannot be made canonical fails closed. Redacted forms parse back to themselves, which keeps `filter(_:)` idempotent.
- **`PrivacyFilter`** (`@MainActor` class) is the real `ActivitySampleFilter` that `ActivityCoordinator` (#17) requires. It delegates to its `rules`, which can be replaced at runtime (for example when the user edits the blocklist, M6). User entries are added with `Blocklist.defaults.union(Blocklist(bundleIDPatterns:domains:))`. The app keeps one instance as the single source of truth for the user's rules. The pipeline builds events with that instance's `evaluate`/`event`/`idleEvent` on the main actor, then hands the `Sendable` `FilteredEvent` to storage, rather than keeping a `PrivacyRules` copy that could go stale.
- `FilteredEvent` has a `fileprivate` initialiser in `PrivacyFilter.swift` and is not `Decodable`, so only the rules create one. It has no process ID or app name. `ActivityRepository.insert(_:)` takes only a `FilteredEvent`. Redaction therefore holds by construction outside the storage layer. Exclusion holds only if events are built with the user's rules: any code can create `PrivacyRules(blocklist: .empty)`. Code inside `UnrealityCore` with `DatabaseManager`'s internal writer could also write rows directly; only the repository may use it. `ActivityEvent`, the read model, is `FetchableRecord` but not persistable: the GRDB repository writes rows through an internal `EventInsertRecord` built from a `FilteredEvent`. Repository fakes build their return value with `ActivityEvent(_:id:)`.
- Turning consecutive samples into spans is `SpanAggregator` and `ActivityPipeline` (#21, see [Session aggregation](#session-aggregation)), which build every event through the single `PrivacyFilter` instance when the span completes. `FilteredEvent.inSession(_:)` reassigns only the session ID, for the writer that learns it after the event was built. The site check runs in `filter(_:)` (#19), so samples on excluded sites never leave the coordinator.
- `ActivitySample`, `BrowserURLReading`, `FilteredEvent` and `ActivityEvent` redact window titles and URLs in `description`, `debugDescription` and `dump`. Never log titles or URLs.

## Session aggregation
`Sources/UnrealityCore/Aggregation` (#21): turns filtered samples into stored events and sessions. Pure logic plus one writer; nothing here reads the system.

- **`SpanAggregator`** (`Sendable` value, no clock, no I/O, deterministic for a given input sequence and `Calendar`) consumes `.sample`, `.boundary`, `.idleStarted` and `.idleEnded` inputs and emits `.sessionStarted`, `.activity(sample, until:)`, `.idle(DateInterval)` and `.sessionEnded`. `aggregate(_:calendar:endingAt:)` runs a whole fixture. Rules:
  - A span lasts from its sample to the next input that changes what is in use. A sample equal to the open span's in everything that is stored (bundle ID, window title and the redacted URL; not the time, trigger, process ID, display name or why a URL was unreadable) continues it. So a second `.snapshot` for the same app (a restart after a trust grant, #67) adds nothing, and one that now has a title starts a new span, like a title change.
  - A boundary ends the open span (activity or idle) and the session, and forgets the frontmost app, so time in an excluded app, while paused or after stop is attributed to nothing.
  - `idleStarted` marks the user idle until `idleEnded`. If an activity span is open, it ends that span and the session and opens an idle span; after a boundary it opens nothing, so idle is never stored for paused, stopped or excluded time. `idleEnded` closes the idle span and resumes the app frontmost at that moment (unless a boundary came in between) in a new session. A sample while idle does not end idle (an app can come to the front without input); it changes which app resumes, and after a boundary (a resume snapshot, or a switch back from an excluded app) it opens an idle span at the sample, so idle counts from the moment tracking resumes. Repeated or unmatched idle inputs are ignored. Idle detection is `IdleMonitor` (see [Activity source](#activity-source)).
  - Spans are split at local midnight (per the `Calendar`, using `dateInterval(of: .day, for:)`, so time zones and daylight saving are respected, including zones where daylight saving starts at midnight and the day begins at 01:00, such as America/Santiago or Asia/Beirut): every span lies within one day. Sessions are not split.
  - Zero-length spans and empty sessions are never emitted. An input earlier than the previous one counts as happening at the previous one, so spans never overlap.
- **`ActivityPipeline`** (`@MainActor`) feeds `ActivityCoordinator.startSignals(_:)` and idle transitions into the aggregator, builds each completed span's `FilteredEvent` through the app's single `PrivacyFilter` (with its rules at that moment, so an app excluded while its span was open is dropped), and passes `ActivityRecordCommand`s (`startSession`, `insert(FilteredEvent)`, `endSession`) to an `ActivityRecordWriter`. A written session runs from its first stored event to its last, and a dropped span ends it like a boundary, so no session covers dropped time and none is empty. Idle events have no session. `finish(at:)` writes what is still open (for example at quit); until a span completes it is held only in memory.
- **`RepositoryRecordWriter`** applies the commands to an `ActivityRepository` on a private serial queue (repository calls block, so never on the main actor), assigns activity events to the open session (`FilteredEvent.inSession(_:)`), and stores events without a session if opening one failed. A failed close is kept and retried before the next commands (not when the session no longer exists). Errors go to an `onError` handler, once per failure. A session left open anyway (a crash, or a close still failing at quit) keeps its row and its events' `session_id`, which is what a repair needs: `DatabaseManager.repairOpenSessions()` (#18) closes every open session at the end of its last stored event and deletes open sessions without events, then truncates the write-ahead log; it returns the number repaired. Run it once per launch before capture opens a session, because it would also close a live one: the app runs it on the first open of the database in the process (the timeline reader's opener), logging a failure without stopping the timeline. Capture wiring must open the database through the same path and start afterwards.
- Boundaries and excluded time are never stored: there is no gap row, the timeline simply has no event there. No schema change was needed (`v1_events_sessions` already has `sessions` and `events.session_id`).
- Tests: fixture tests for rapid switching, title changes, duplicate snapshots, idle, excluded-app switching, pause/resume, midnight in several time zones and out-of-order input (`SpanAggregatorTests`); coordinator boundaries (`CoordinatorBoundaryTests`); the pipeline end to end on an in-memory database, including live rule changes (`ActivityPipelineTests`).

## Timeline
`Sources/UnrealityCore/Timeline` (#22) and `App/Sources/TimelineView.swift`: a window ("Timeline…" in the status popover, a SwiftUI `Window` scene) showing one local day of stored sessions. Read-only: it adds no capture or storage and shows only what is already stored.

- **`TimelineReader`** (protocol, `async`) returns `TimelineRecords`: the sessions and `TimelineEvent`s (bundle ID, times and session ID only; no titles or URLs) overlapping an interval. `ActivityRepository.timelineRecords(overlapping:)` reads both in one read transaction (one snapshot) in the GRDB repository. `RepositoryTimelineReader` reads an `ActivityRepository` in a detached task (never on the main actor) and opens the repository on its first read, so the database file is opened (and created if missing) only when the timeline is shown; a failed open is retried on the next read. `FakeTimelineReader` is the test double.
- **`TimelineModel`** (`@MainActor`, `@Observable`) holds the selected day and a `TimelineLoadState` (`loading`, `loaded(TimelineDay)`, `failed`, with no error text). Days come from the injected `Calendar` (`dateInterval(of: .day, for:)`, so 23- and 25-hour days and zones whose day starts at 01:00 are handled) and "today" from the injected `WallClock`. Previous/next step by local day; next stops at today. Each navigation returns its load task; a newer load supersedes an older one. The view calls `clockDidChange()` on `NSCalendarDayChanged` and `NSSystemTimeZoneDidChange`, so a timeline showing today moves to the new today. The model takes the app's single `PrivacyFilter` and passes its current blocklist to the build at each load.
- **`TimelineDay.build`** (pure) clips sessions to the day, extends an open session to now and hides anything after now, marks sessions continuing from or into another day, lists the gaps between sessions (untracked, idle or excluded time alike: nothing says which), and sums per-app time from each session's events. Idle events have no session and no app, so they never count. Time in apps the current rules exclude (stored before they were excluded) is cut out of its session and shows as a gap.
- The view shows bundle IDs for now; app display names, window titles and URLs are not shown.
- Tests: `TimelineModelTests` (day selection, clipping, gaps, open sessions, app usage, hiding apps excluded later, empty, loading and error states, stale loads, day changes, DST days in America/New_York and America/Santiago, a session ending at midnight, the repository reader on an in-memory database).

## Data flow
Platform sources emit samples (`ActivityCoordinator` gates them on pause state and Accessibility trust) → privacy filter drops excluded apps/sites (before capture or OCR where possible, always before storage; the coordinator sends an anonymous boundary in place of a dropped sample) → `ActivityPipeline` aggregates samples, boundaries and idle transitions into spans and sessions and builds `FilteredEvent`s through the live `PrivacyFilter` (in parallel, `ScreenCaptureController` takes screenshots only while a tracked, checked activity is frontmost, without excluded apps' windows, #23) → dedupe skips unchanged screens → events/OCR text/presence booleans written to SQLite → retention job deletes raw captures after the window → summariser sends text only to the Claude API.

## Storage
SQLite via GRDB.swift 7.11.1 ([ADR 0002](decisions/0002-initial-dependencies.md)), in `Sources/UnrealityCore/Storage` (#16).

- **`DatabaseManager`** opens the database and runs all pending migrations before returning. `open(in:)` takes an injectable directory (the app passes `defaultDirectory()`, `~/Library/Application Support/com.lemacarl.unreality`) and opens `unreality.sqlite` there, setting the folder to 0700 and the database, `-wal` and `-shm` files to 0600 on every open; `inMemory()` gives each test a private, migrated database. Every connection sets `PRAGMA secure_delete = ON`; GRDB enables foreign keys. `publicStatementArguments` is set off explicitly (never turn it on), so GRDB errors and traces never include stored values such as titles and URLs.
- **Migrations** (`Migrations.swift`) use GRDB's `DatabaseMigrator`, which records applied identifiers in `grdb_migrations` and runs each once, in order, from an empty file. Shipped migrations are never edited; schema changes add a new one. `appliedMigrations()` lists what ran.
- **`ActivityRepository`** (protocol) is the storage API for the rest of the app; `GRDBActivityRepository` implements it, and `RepositoryRecordWriter` (see Session aggregation) writes events and sessions through it. Its insert accepts only a `FilteredEvent` (see Privacy filter). Fakes for other features conform to the protocol. Retention jobs (#26, #27) call its `deleteEvents(endedBefore:)` (events whose `ended_at` is strictly before the cutoff; an event spanning it stays) and `deleteSessions(endedBefore:)` (closed sessions only; open sessions are never deleted) hooks. Both then run `wal_checkpoint(TRUNCATE)`: with `secure_delete`, deleted pages are zeroed in the main file once checkpointed, but `-wal` may retain old page images until it is truncated, which automatic (PASSIVE) checkpoints never do.

### Schema (migration `v1_events_sessions`)
Dates are GRDB `datetime` values: UTC text `YYYY-MM-DD HH:MM:SS.SSS` (millisecond precision, sorts chronologically).

`sessions` — a continuous stretch of tracked work.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PK AUTOINCREMENT | |
| `started_at` | DATETIME NOT NULL | indexed |
| `ended_at` | DATETIME NULL | `NULL` while open; CHECK `ended_at >= started_at` |

`events` — one span of activity.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PK AUTOINCREMENT | |
| `kind` | TEXT NOT NULL | `app`, `web` or `idle` (`ActivityEventKind`); no CHECK, so new kinds need no table rebuild |
| `app_bundle_id` | TEXT NULL | frontmost app; `NULL` for idle |
| `window_title` | TEXT NULL | |
| `url` | TEXT NULL | web only; redacted by the privacy filter (no query, fragment or credentials) |
| `started_at` | DATETIME NOT NULL | indexed |
| `ended_at` | DATETIME NOT NULL | indexed (retention); CHECK `ended_at >= started_at` |
| `source` | TEXT NOT NULL | capture source that produced the event |
| `session_id` | INTEGER NULL | FK `sessions(id)` ON DELETE SET NULL; indexed |

Range queries are half-open overlaps (`started_at < end AND ended_at > start`; open sessions count as ongoing), so a zero-length event at exactly the interval start, or any zero-length interval, matches nothing. Only data that passed the privacy filter is written (see [PRIVACY.md](PRIVACY.md)).

### Capture storage (migration `v2_captures`, #26)
Kept screenshots: a small thumbnail and the OCR text in the database, and optionally the full-size image as a file for the short raw-capture window (#27).

- **`CaptureRepository`** (protocol; `GRDBCaptureRepository`, from `DatabaseManager.captureRepository(rawDirectory:)`). Its insert accepts only a `FilteredCapture`, which only `PrivacyRules.capture(_:thumbnail:fullSize:)` (or `PrivacyFilter.capture`, with the current rules) creates from a `FrameText` and its `EncodedImage`s, re-checking the bundle ID at store time: an app excluded now, Unreality itself, or no bundle ID drops it. Reads: `captures(in:)` (half-open on `captured_at`, without thumbnail bytes), `thumbnail(ofCapture:)`, `rawCaptureURL(of:)`.
- **Raw files.** The full-size image goes to `RawCaptures/` next to the database (`DatabaseManager.rawCaptureFolderName`), made 0700 and excluded from backups whenever a repository is created. Each file is created empty with mode 0600, then written, and is named by a random UUID plus the format's extension. The file and its `raw_captures` row are written inside the same write transaction as the `captures` row; if anything fails the transaction rolls back and the file is removed. A crash between the file and the commit leaves an untracked file, which `removeUntrackedRawFiles()` deletes (run it once per launch, before capture). Stored file names are refused unless they are a plain name inside the folder.
- **Deletion hooks** (for retention #27 and delete-all #43). `deleteRawCaptures(capturedBefore:)` deletes the files, then their rows (captures keep thumbnail and text, `raw_capture_id` set to NULL by the foreign key); a file that cannot be deleted keeps its row for the next run. `deleteCaptures(capturedBefore:)` deletes the raw captures before the cutoff first, then the capture rows. Both truncate the write-ahead log afterwards. There is no full-text index or other shadow table yet; one added later must be covered by these deletes.

`raw_captures` — one full-size screenshot file.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PK AUTOINCREMENT | |
| `captured_at` | DATETIME NOT NULL | indexed (retention) |
| `file_name` | TEXT NOT NULL UNIQUE | `<UUID>.jpg` inside `RawCaptures/` |

`captures` — one kept screenshot.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PK AUTOINCREMENT | |
| `captured_at` | DATETIME NOT NULL | indexed (queries, retention) |
| `app_bundle_id` | TEXT NOT NULL | frontmost app while it was taken; no title, URL or display name |
| `ocr_text` | TEXT NOT NULL | recognised lines joined with newlines; empty when none |
| `thumbnail` | BLOB NOT NULL | encoded thumbnail |
| `thumbnail_format` | TEXT NOT NULL | `jpeg` (`EncodedImage.Format`) |
| `thumbnail_width`, `thumbnail_height` | INTEGER NOT NULL | pixels |
| `raw_capture_id` | INTEGER NULL | FK `raw_captures(id)` ON DELETE SET NULL; indexed; `NULL` once the full-size image is deleted |

**Recording** (`Capture/CaptureRecorder.swift`). `CaptureRecorder` (`@MainActor`) takes `ScreenCaptureController`'s outcomes (`receive(_:)`): for each `.captured` frame it runs `FrameTextRecognizer` and the `CaptureImageEncoder` (thumbnail at most `thumbnailMaxPixelSize` = 400 px on the longer side; full size if `keepsFullSize`) off the main actor, then, back on the main actor, drops the result if a pause, resume, `stop()` or blocklist change happened meanwhile (`superseded`), builds the `FilteredCapture` with the filter's current rules (`excludedApp` otherwise) and inserts it from a detached task. Each frame's outcome (`stored`, or `dropped` with a `CaptureRecordDropReason`) goes to the sink passed to `start(_:)`. `CaptureImageEncoder` (core, with `FakeCaptureImageEncoder`) is implemented by `ImageIOCaptureEncoder` (platform: Core Graphics redraw into sRGB for thumbnails, ImageIO JPEG, no properties written); it reads `CGImageBacked` images only, so `ScreenshotImage` needs that conformance (#110) before wiring.

Thumbnails are kept in the database rather than as files, so `secure_delete`, the WAL truncation and deleting the database cover them with no second deletion path.

### Threading
File-backed databases use a GRDB `DatabasePool`: WAL mode, concurrent reads, one serialised writer. In-memory databases use a `DatabaseQueue` (one serialised connection). Both are thread-safe, so `DatabaseManager` and the repository are `Sendable`. Repository calls are synchronous and block until done: call them from background actors (capture, retention), never on the main actor. The timeline reads through `RepositoryTimelineReader`, which runs repository calls in a detached task; it reloads on demand rather than observing the database (no `ValueObservation` yet).
