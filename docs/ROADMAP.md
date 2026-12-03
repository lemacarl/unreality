# Roadmap

| Milestone | Scope | Status |
|---|---|---|
| M1 | App skeleton, menu bar, settings, CI | Core features and review follow-up chores (#54, #60, #61, #62) merged; open: bug #66 and the manual test session |
| M2 | Activity tracking + SQLite + timeline | In progress: storage, activity source, browser URLs, privacy filter, aggregation, timeline and idle detection done; activity now runs in the app (#78 via #143); activity retention done (#130 via #174); open: sleep and wake as activity boundaries (#96) |
| M3 | Screen capture + OCR + retention | In progress: screen capture (#23: controller #102, ScreenCaptureKit capturer #103) on-device OCR (#25), duplicate-frame detection (#24), battery/idle/lock gating (#28) and the capture store and recorder (#26) and raw-capture retention (#27) done; capture runs in the app (#108: #134–#139, #143); browsers can be granted Automation from the popover (#142: #160); a Screen Recording grant lost while running shows as paused and recovers without relaunch where macOS allows (#29: #181); all M3 feature issues done; open: manual checks #147, #167 and #181, follow-ups #154–#157 and #183 |
| M4 | Webcam presence verification | In progress: `FaceDetector` protocol, fake and `PresenceSample` (#30), the sampling scheduler (#32), the AVFoundation + Vision detector (#31) and presence storage with timeline markers (#33) done; next: wiring into the app (#108) |
| M5 | AI summaries (hourly, daily, by project) | In progress: `AIClient` protocol and Claude Messages API client, text only and off by default (#34) and hourly summary generation (#35: re-filtered input, one bounded request per hour, outcome mapping) done; summary storage and the hourly run in the app (#151: one request per completed local hour, flushed at the boundary, capped attempts, delete-all aware; nothing is sent until the AI settings switch and key field land in #39) done; daily rollup logic (#36: ready-day input, one bounded request per day, summarizer) done; next: AI settings (#39), storing and scheduling daily summaries (#179) |
| M6 | Privacy controls, onboarding, permissions UX | In progress: blocklist storage and the Exclusions settings tab (#42), delete-all (#43) and first-run onboarding (#40: six-page overview, capture starts only after "Start Capture", retention keeps running meanwhile) done; next: permissions UX (#41), export (#162), PRIVACY.md audit (#44), hotkey verification (#59), per-browser URL opt-in (#72) |
| M7 | Polish, performance, packaging, notarisation | Not started |

Details and issues: GitHub milestones.
