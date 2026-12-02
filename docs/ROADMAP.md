# Roadmap

| Milestone | Scope | Status |
|---|---|---|
| M1 | App skeleton, menu bar, settings, CI | Core features and review follow-up chores (#54, #60, #61, #62) merged; open: bug #66 and the manual test session |
| M2 | Activity tracking + SQLite + timeline | In progress: storage, activity source, browser URLs, privacy filter, aggregation, timeline and idle detection done; open: wiring capture into the app (#78, #96) |
| M3 | Screen capture + OCR + retention | In progress: screen capture (#23: controller #102, ScreenCaptureKit capturer #103) on-device OCR (#25), duplicate-frame detection (#24), battery/idle/lock gating (#28) and the capture store and recorder (#26) and raw-capture retention (#27) done; next: capture wiring (#108) |
| M4 | Webcam presence verification | In progress: `FaceDetector` protocol, fake and `PresenceSample` (#30), the sampling scheduler (#32) and the AVFoundation + Vision detector (#31) done; next: presence in the timeline (#33) |
| M5 | AI summaries (hourly, daily, by project) | Not started |
| M6 | Privacy controls, onboarding, permissions UX | Not started |
| M7 | Polish, performance, packaging, notarisation | Not started |

Details and issues: GitHub milestones.
