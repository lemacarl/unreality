# Release checklist (#48)

The final end-to-end session before a release: one sitting on a Mac where you install the release DMG as a new user would and go through every feature, from first launch to delete-all. The detailed component checks are in CONTRIBUTING.md ("Manual checks") and in their own issues. This checklist checks that the pieces work together in the shipped build. Copy it into the release's manual-test issue (for v0.1.0, #48) and tick it there.

**Privacy (public repo):** post only pass or fail, counts, `sw_vers` output and Console message names. Never post window titles, URLs, screen text, screenshots of your screen, exported files or keys.

**Before you start**
- [ ] Every PR for the release is merged, `ci` is green on `main`, and the CHANGELOG has a section for the version.
- [ ] Every open issue labelled `needs-manual-test` (`gh issue list --label needs-manual-test`), and every merged PR with that label that has no recorded result (`gh pr list --state merged --label needs-manual-test`), is done or has a recorded decision. That includes the open window-ordering bugs (#66, #88).
- [ ] Use a Mac, or a new macOS user account, that has never run Unreality. Test on the oldest supported macOS (14) and on the current one, with Wi-Fi on (Gatekeeper checks the notarisation ticket online on first launch). Record `sw_vers` for each.
- [ ] Install a firewall that logs connections per app, such as LuLu or Little Snitch, and keep it running for the whole session.

## 1. Install
- [ ] Download the DMG and its `.sha256` from the draft release. `shasum -a 256 -c Unreality-X.Y.Z.dmg.sha256` passes.
- [ ] `spctl --assess --type open --context context:primary-signature -v Unreality-X.Y.Z.dmg` says "accepted" and "source=Notarized Developer ID".
- [ ] Open the DMG, drag Unreality to Applications and open it. There is no "unidentified developer" or "damaged" alert.
- [ ] `codesign -dv --verbose=4 /Applications/Unreality.app` shows the hardened runtime (`flags=…runtime`) and `Authority=Developer ID Application`.
- [ ] `defaults read /Applications/Unreality.app/Contents/Info.plist CFBundleShortVersionString` prints the release version.

## 2. First run and permissions
- [ ] The onboarding window opens. Until "Start Capture" is pressed, Timeline shows nothing for today.
- [ ] Close onboarding before the last page. The popover says "Not recording" and offers "Continue Setup…". Relaunch: onboarding opens again. Finish it.
- [ ] Settings > Permissions lists Screen Recording, Accessibility, Automation and Camera with their state. Each "Allow…" button shows the macOS prompt only when pressed. Camera reads "Not used in this version", and macOS never asks for the camera during the session.
- [ ] Grant Screen Recording and Accessibility.
- [ ] Settings > Privacy > Browser sites: every browser is off. Turn on one Chromium browser and allow Automation from the popover. Turning Safari on asks for the private-window confirmation first.
- [ ] `ls -ld ~/Library/Application\ Support/com.lemacarl.unreality ~/Library/Application\ Support/com.lemacarl.unreality/RawCaptures.noindex` shows `drwx------` on both.

## 3. Capture and privacy rules
- [ ] For 15 minutes, work across an editor, the browser that is on, a browser that is off, Messages (or another default messaging app), Mail, a default password manager (Passwords on macOS 15 and later, Keychain Access on macOS 14, or 1Password), and a default banking site such as `paypal.com` **in the browser that is on**. The menu-bar icon shows recording.
- [ ] While Messages, Mail, the password manager or the banking site is in front, the popover says "Not recording". (In the browser that is off, the popover says "Screenshots waiting" instead; that is expected.)
- [ ] Type a made-up test card number (for example `4111 1111 1111 1111`) and a line such as `verification code 123456` into a plain text editor, and keep them on screen for a minute.
- [ ] Add your own app exclusion and site exclusion in Settings > Exclusions, for an app and a site you have **not** used since install (exclusions are not retroactive, so earlier rows stay in the export). With that app in front, and with that site open in the browser that is on, the popover shows "Not recording" within 30 seconds.
- [ ] Timeline shows today's sessions with the apps used. It shows no excluded app.
- [ ] Settings > General > "Test Shortcut", then pause with the shortcut. The icon shows paused, and the timeline gains nothing until you resume.
- [ ] Set Settings > Capture "Idle after" to 1 minute. Stay idle for 2 minutes, then open the popover at once (opening it is input, and the reason clears at the next tick): it shows "Screenshots waiting" with the idle reason. Set it back to 5 minutes.
- [ ] Switch on Low Power Mode: within 30 seconds the popover shows "Screenshots waiting" with the Low Power reason. Switch Low Power Mode off again.
- [ ] Lock the screen for a minute and unlock. Before the next tick, the popover shows that the last screenshot was skipped because the screen was locked or asleep.
- [ ] Put the Mac to sleep for a few minutes and wake it. Capture resumes without a relaunch.
- [ ] Switch Screen Recording off in System Settings while Unreality runs: "Screenshots paused" appears. Switch it on again: capture resumes, or resumes after "Check Again…".

## 4. Data controls
- [ ] Settings > Privacy > "Export as JSON…" and "Export as CSV…". The files open, contain no images, and are owner-only (`ls -l`). The JSON export is one line, so count matches with `grep -o … | wc -l` on stored fields only (screen text and titles can mention anything). Post only the counts:
  - [ ] the browser that is on has URLs: `grep -o '"app_bundle_id":"<on-browser ID>"[^}]*"url":"' export.json | wc -l` is above 0;
  - [ ] the browser that is off has none: the same command with its bundle ID prints 0;
  - [ ] no stored URL is on the banking site, and your own excluded site: `grep -o '"url":"[^"]*paypal\.com' export.json | wc -l` prints 0 (likewise for your site);
  - [ ] no excluded app was stored: `grep -o '"app_bundle_id":"com\.apple\.MobileSMS"' export.json | wc -l` prints 0, likewise for Mail (`com.apple.mail`), the password manager and your own excluded app;
  - [ ] the test card number and code were redacted: `grep -o -E '4111[ -]?1111' export.json | wc -l` prints 0, and `grep -o '\[card\]' export.json | wc -l` and `grep -o '\[code\]' export.json | wc -l` are both above 0.
- [ ] Raw screenshot retention, about 80 minutes after "Start Capture" (do sections 5 and 6 meanwhile): once `find ~/Library/Application\ Support/com.lemacarl.unreality/RawCaptures.noindex -type f -mmin +80 | wc -l` prints more than 0, set Settings > Privacy "Keep raw screenshots for" to 1 hour, then quit and reopen Unreality (retention runs at launch). The same `find` with `-mmin +75` now prints 0. Set it back to 24 hours.
- [ ] Delete All Data. The confirmation says your settings and exclusions are kept. Afterwards the timeline shows nothing from before the delete, the settings and exclusions are unchanged, and capture continues.
- [ ] The firewall shows no connection attempt from Unreality during sections 2 to 4.

## 5. AI summaries (once #39 ships)
- [ ] Summaries are off and no key is stored.
- [ ] Turn summaries on with a test API key and read what the switch says about the last 24 hours. After the next hour ends, a summary appears. The firewall shows connections only to `api.anthropic.com`.
- [ ] Turn summaries off and delete the key. No further connections appear.

## 6. Resources and quit
- [ ] Performance budget (docs/PERFORMANCE.md) for this build: results are recorded on #45 or in this issue. The measurement script needs a repository checkout and `python3` (Command Line Tools), so run it on a development Mac, not the clean one.
- [ ] Settings > General: "Open Unreality at login" is off. Turn it on, log out and back in: Unreality starts. Turn it off again.
- [ ] Quit from the popover. The process exits within a few seconds. On the next launch, Timeline shows the last session ending when you quit.

## Sign-off
- [ ] Every box above is ticked. For any that is not, the issue has a comment with the step, what happened and `sw_vers`, and either a follow-up issue or a recorded decision to ship anyway.
- [ ] The owner publishes the draft release.
