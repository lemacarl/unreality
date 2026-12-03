# Release checklist (#48)

The final end-to-end session before a release: one sitting on a Mac that installs the release DMG like a new user would and walks every feature from first launch to delete-all. The detailed component checks live in CONTRIBUTING.md ("Manual checks") and their own issues. This checklist checks that the pieces work together in the shipped build. Copy it into the release's manual-test issue (for v0.1.0, #48) and tick it there.

**Privacy (public repo):** post only pass or fail, counts, `sw_vers` output and Console message names. Never post window titles, URLs, screen text, screenshots of your screen, exported files or keys.

**Before you start**
- [ ] Every PR for the release is merged, `ci` is green on `main`, and the CHANGELOG has the version's section.
- [ ] The component manual checks are done or have a recorded decision: #105 (M1 and M2), #147 (capture), #167 (browser Automation), #184 (export and indicator), #194 (onboarding), #72 (private windows), #45 (performance budget), #46 (signed release).
- [ ] Use a Mac (or a new macOS user account) that has never run Unreality, on the oldest supported macOS (14) and on the current one, with Wi-Fi on. Record `sw_vers` for each.

## 1. Install
- [ ] Download the DMG from the draft release. `shasum -a 256` matches its `.sha256` file.
- [ ] Open the DMG: no Gatekeeper warning. `spctl --assess --type open --context context:primary-signature -v Unreality-X.Y.Z.dmg` says "accepted, source=Notarized Developer ID".
- [ ] Drag Unreality to Applications and open it. Expect no "unidentified developer" or "damaged" alert. `codesign -dv --verbose=4 /Applications/Unreality.app` shows the hardened runtime and the Developer ID authority.
- [ ] About Unreality or `defaults read /Applications/Unreality.app/Contents/Info.plist CFBundleShortVersionString` shows the release version.

## 2. First run and permissions
- [ ] The onboarding window opens. Nothing is recorded until "Start Capture" (the data folder holds no activity rows: Timeline shows nothing for today).
- [ ] Close onboarding before the end: the popover says capture is stopped and offers "Continue Setup…". Relaunch: onboarding opens again. Finish it.
- [ ] Settings > Permissions lists Screen Recording, Accessibility, Automation and Camera with their state. Each "Allow…" button shows the macOS prompt only when pressed. Grant Screen Recording and Accessibility.
- [ ] Settings > Privacy > Browser sites: every browser is off. Turn on one Chromium browser and allow Automation from the popover. Safari asks for the private-window confirmation first.

## 3. Capture and privacy rules
- [ ] Work for 15 minutes across an editor, a browser with sites on, a messaging app and a password manager. The menu-bar icon shows recording.
- [ ] Timeline shows today's sessions with apps and, for the browser that is on, sites. A browser that is off shows only its name and time.
- [ ] Excluded defaults hold: the messaging app, the password manager and a banking site appear nowhere in the timeline, and the popover says "Not recording" while they are in front.
- [ ] Add your own app and site exclusions in Settings > Exclusions and confirm they apply at once.
- [ ] Pause with the shortcut (Settings > General > "Test Shortcut" first). The icon shows paused, and nothing is recorded until you resume.
- [ ] Lock the screen, go idle past the threshold, and switch on Low Power Mode: the popover shows screenshots waiting, and the timeline shows idle time.
- [ ] Switch Screen Recording off in System Settings while running: "Screenshots paused" appears. Switch it on again: capture resumes without a relaunch (or after "Check Again…").

## 4. Data controls
- [ ] Settings > Privacy > Export as JSON and as CSV: the files open, hold today's activity and no images, and are owner-only (`ls -l`).
- [ ] Lower the content retention to 1 day and relaunch: older test data (if any) is gone. Restore it to 30 days.
- [ ] Delete All Data: the confirmation names what is kept. Afterwards the timeline is empty, settings and exclusions are kept, and capture resumes.

## 5. AI summaries (once #39 ships)
- [ ] Summaries are off and no key is stored. A firewall such as Little Snitch or LuLu shows no connection from Unreality during sections 2 to 4.
- [ ] Turn summaries on with a test API key, and read what the switch says about the last 24 hours. After the next hour ends, a summary appears. The firewall shows connections only to `api.anthropic.com`.
- [ ] Turn summaries off and delete the key: no further connections.

## 6. Resources and quit
- [ ] Run `scripts/perf/measure.sh 30` during section 3 (docs/PERFORMANCE.md): within the budget.
- [ ] Launch at login works after a log out and back in.
- [ ] Quit from the popover. The process exits within a few seconds, and on the next launch the last session ends where you quit.

## Sign-off
- [ ] Every box above is ticked, or the issue has a comment with the step, what happened and `sw_vers`, and a follow-up issue or a recorded decision to ship anyway.
- [ ] The owner publishes the draft release.
