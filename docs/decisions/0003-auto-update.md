# 0003 — Auto-update with Sparkle 2, off until the user turns it on

- Status: Accepted
- Date: 2026-12-03
- Issue: #47

## Context
Unreality is distributed outside the Mac App Store as a Developer ID signed, notarised DMG (#46), so it has to update itself or ask users to download each release by hand. ADR 0002 deferred the choice to this ADR; every dependency needs one.

Unreality's privacy promise (docs/PRIVACY.md, What leaves the device) is that the only data leaving the Mac is summary text sent to the Claude API after the user switches it on. An update check is a second network request. It sends no activity data, but it does reveal the user's IP address, that they run Unreality, and which version, to whoever hosts the update feed.

Options considered:

| Option | What it takes | Trade-offs |
|---|---|---|
| **Sparkle 2** | One SwiftPM dependency; EdDSA-signed updates; an appcast feed | De facto standard for apps outside the App Store; verifies both the EdDSA signature and the Apple code signature before installing; handles the install and relaunch. Adds a runtime dependency with its own helper tools in the app bundle. |
| Own check against GitHub Releases | A small client for the GitHub API plus our own download, verification and install | No dependency, but we would rewrite the hard, security-sensitive part (verifying and replacing a running signed app) that Sparkle has had audited and fixed for years. |
| No in-app updates | A "new version" note in the README; users download DMGs | Nothing leaves the device, but users stay on old builds, including ones with privacy fixes. |

Facts checked on 2026-12-03 (github.com/sparkle-project/Sparkle, releases page and README): the latest stable release is 2.10.1 (2.11.0-beta.1 is a prerelease that adds signed feeds); 2.x needs macOS 12 or later (Unreality targets macOS 14); SwiftPM is supported; the licence is MIT-style (MIT text plus bundled notices for bsdiff, sais-lite and Ed25519); updates are verified with EdDSA signatures and Apple code signing; sandboxed apps are supported in Sparkle 2. The sparkle-project.org documentation could not be reached from the build environment, so the Info.plist defaults below must be re-checked against it in the integration PR.

## Decision
Use **Sparkle 2** (2.10.x, pinned `exact:` like GRDB), integrated only after #46 produces a notarised build, in #221. Sparkle is imported only by `UnrealityPlatform` or the app target, behind a small protocol (ADR 0001), never by `UnrealityCore`. The integration must:

1. **Send nothing until the user chooses.** `SUEnableAutomaticChecks` = NO, which also stops Sparkle's own permission question (asked on the second launch). The user checks with "Check for Updates…" in the menu-bar popover and in Settings > General. The app is a menu-bar app (`LSUIElement`), so it has no app menu. Next to it is a "Check for updates automatically" switch, default off, bound to `SPUUpdater.automaticallyChecksForUpdates`, so there is one source of truth and no `settings_` key. Automatic checks run weekly (`SUScheduledCheckInterval` = 604800) and use Sparkle's gentle reminders: a found update is shown in the popover, and the alert opens in front, as Settings does. Onboarding mentions both.
2. **Send as little as the Claude client does.** `SUEnableSystemProfiling` = NO, set explicitly, and no `feedParameters`, so no query parameters are added. A fixed `User-Agent: Unreality` (`SPUUpdater.userAgentString`) and `Accept-Language: en` (`httpHeaders`) replace Sparkle's and URLSession's defaults, which would name the app and Sparkle versions and the user's languages. Versions are compared on the Mac, so the request does not need them.
3. **Use only HTTPS and this repository's GitHub Releases.** `SUFeedURL` = `https://github.com/lemacarl/unreality/releases/latest/download/appcast.xml`. GitHub serves it, and the DMG, through a redirect to its release-asset host. Enclosure URLs are versioned (`releases/download/vX.Y.Z/…`). Release notes are embedded in the appcast as plain text with no remote resources (no `sparkle:releaseNotesLink`), and JavaScript stays off. The app adds no `NSAppTransportSecurity` exceptions. No third-party update or analytics service is used.
4. **Verify every update.** The EdDSA public key is in `Info.plist` (`SUPublicEDKey`), and `SUVerifyUpdateBeforeExtraction` = YES. An update needs a valid EdDSA signature and a valid Developer ID code signature. Sparkle lets only one of the two change in a single update, for key rotation. The integration PR re-checks this rule and the key names against Sparkle's documentation. Signed feeds (2.11) are adopted, and required, once stable. That is tracked in #222. Until then the appcast text is not signed, so GitHub's immutable releases are turned on for this repository and a published appcast or DMG cannot be replaced.
5. **Keep the EdDSA private key out of CI and the repository.** The owner generates it on their own Mac (`generate_keys`, which keeps it in the login Keychain), keeps an offline backup (`generate_keys -x` into an encrypted store such as a password manager, never the repository, an issue or CI logs), and signs each release's appcast entry locally with `generate_appcast` or `sign_update` before publishing the draft release that #46's workflow creates. CI holds only the Developer ID and notarisation credentials. The two signatures Sparkle checks are then in separate hands: agents and CI share the owner's GitHub account, so a key stored as an Actions secret would not be.
6. **Never install without the user.** `SUAllowsAutomaticUpdates` = NO and `SUAutomaticallyUpdate` = NO, so the alert offers no "install automatically" option and nothing installs on quit. "Install and Relaunch" quits Unreality through its normal quit path, which stops capture and any summary run first.
7. **Keep the helper surface small.** `SUEnableInstallerLauncherService` and `SUEnableDownloaderService` stay off, Sparkle's XPC services are removed from the bundle (allowed for apps that are not sandboxed), and `Autoupdate`, `Updater.app` and the framework are signed one by one with the hardened runtime and **without** the app's entitlements, never with `codesign --deep`. Otherwise a helper would also get the camera and Apple Events entitlements.

docs/PRIVACY.md is updated in the integration PR, before any check can be made, including the two sentences that say the Claude API client is the only code that sends data, the Settings paragraph (Sparkle keeps its own keys, such as `SULastCheckTime`, in the app's defaults) and whether Delete All Data clears them. Until then the app makes no update request.

## Consequences
- A second runtime dependency, a binary XCFramework, enters the app. It is added to the CONTRIBUTING Tool versions table with a health re-check, as GRDB was. Dependabot does not cover SwiftPM here, so Sparkle's GitHub security advisories are watched, and a security release is bumped promptly. Sparkle's past fixes (2.6.3 and later installer and downloader advisories) were in its helpers, which is why item 7 keeps them minimal.
- When the user turns checks on, GitHub (github.com and its release-asset host) sees their IP address about once a week, and so roughly when the Mac is on. A manual check or a downloaded update shows the same. This is stated in PRIVACY before the switch ships.
- Each release needs a manual step: the owner signs and uploads `appcast.xml` (with history from the previous appcast) to the draft release, then publishes it. Every release marked latest must carry `appcast.xml`, or checks fail until it does. Prereleases cannot use this feed, because `latest` skips them. The feed URL is built into every shipped version, so the repository and asset names must not change.
- Losing the EdDSA private key without its backup means existing installs can verify new updates only through Sparkle's key-rotation path, if at all, so the backup matters.

## Revisit if
Sparkle stops being maintained, Apple ships an update mechanism for Developer ID apps, or Unreality moves to the Mac App Store.
