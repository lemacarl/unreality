# Unreality

A private, local-first macOS app that records what you work on and turns it into honest, useful summaries.

**Status:** pre-alpha, bootstrapping. See [docs/ROADMAP.md](docs/ROADMAP.md).

Unreality combines activity tracking, on-device presence verification, on-device screen OCR, and AI-written hourly/daily summaries. All data stays on your Mac; only text you configure for summarisation goes to the Claude API. See [docs/PRIVACY.md](docs/PRIVACY.md).

## Build and run
Requirements: macOS 14 or later, Xcode 26 (Swift 6.2 toolchain), XcodeGen and SwiftLint. `brew install xcodegen swiftlint` installs the latest versions, not the pinned ones; check `xcodegen --version` and `swiftlint version` against the table in [CONTRIBUTING.md](CONTRIBUTING.md#tool-versions).

```sh
# Core and platform packages
swift build
swift test

# App shell (the Xcode project is generated from project.yml and gitignored)
xcodegen generate
xcodebuild -scheme Unreality -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO

# Lint (warnings fail)
swiftlint --strict
```

To run the app, open the generated `Unreality.xcodeproj` in Xcode and run the `Unreality` scheme, or build with signing enabled (drop `CODE_SIGNING_ALLOWED=NO`; the project signs ad hoc by default, see `Config/Signing.xcconfig`) and launch the `.app` from the build products. It is menu-bar only: look for the eye icon in the menu bar (crossed out while capture is paused or stopped, with a badge or circle when screenshots are blocked or waiting; the popover says why) and click it for the status popover with Pause/Resume, Timeline…, Settings… and Quit. Timeline… opens a window with one day of stored sessions (filled as you use the Mac while capture runs). Control-Option-Command-P pauses or resumes from anywhere; there is no Dock icon or main window. `CODE_SIGNING_ALLOWED=NO` builds are for compiling/CI only and may not launch.

### Permissions
Unreality never shows a permission prompt by itself. The status popover says which permission is missing, with a button that asks macOS for it, and Settings > Permissions shows every permission's state, what still works without it, and a link to its page in System Settings (#41). It uses:

- **Screen Recording** (screenshots and on-device OCR)
- **Camera** (on-device presence detection, not used yet; frames are never stored)
- **Accessibility** (frontmost window titles; browser URLs are read only for browsers whose titles may be read)
- **Automation** (Apple Events), once per browser, to read the active tab's URL in Safari and Chrome-family browsers (#19; never prompted silently, see [docs/PRIVACY.md](docs/PRIVACY.md#browser-urls-19)). While a supported browser is running without it, the status popover lists it with an "Allow <browser>…" button that shows the macOS prompt (#142), or, if it was denied, a button that opens System Settings > Privacy & Security > Automation. Until it is granted, a browser's site cannot be checked, so that browser is not captured

The Claude API key you supply is stored in the Keychain. That needs no permission grant, but macOS may ask to allow access if the app's signing identity changes (for example between ad-hoc builds).

Grants are tied to the bundle ID `com.lemacarl.unreality` and the signing identity; see [CONTRIBUTING.md](CONTRIBUTING.md#local-development) for keeping them across rebuilds.
