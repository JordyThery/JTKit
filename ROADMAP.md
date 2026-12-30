# JTKit: roadmap

What is planned. What has changed is in the [CHANGELOG](CHANGELOG.md).

## Next version

- **The release check removes old runs:** at the end of a release check, `release-check-lib.sh` keeps that app’s 5 newest runs in `runs/` and deletes the older ones. It never deletes the current run, or a run whose ledger still lists objects that weren’t removed or can’t be read. The build folders in DerivedData and `state/gateway-build` stay as they are (they are reused, not added to). Tests cover it, including a run with objects left over and a run with an unreadable ledger.

## Planned

- **Weekly vendor-update report:** a run outside Xcode that checks Jamf, Microsoft and Apple for API and product changes that affect the apps, and writes a short report.
- **A “new JTKit app” skill:** creates a new app set up to the standards (About, Settings, updater, connections, activity log, demo mode, release check, CLAUDE.md, LICENSE, .gitignore, build-number script) and adds it to `Apps.xcworkspace`.
- **Checkpoint: Lock Computer for Apple Business back:** `AppleBusinessCommands.offersLock` goes back on, with README, docs and CHANGELOG, only after a hand check through Checkpoint shows where Apple Business keeps the unlock PIN.

## Open candidates

Not decided yet.

- `RequestRecorder.isCancellation` made public (apps keep their own copy).
- A shared child-process runner: drained pipes, a time-out, SIGKILL when a tool won’t stop.
- A Graph group lookup by display name, with filter escaping.
- A typed stop error that says whether an attempt already went out (`mayHaveBeenDone`), so an app can word a stopped write honestly.
- A shared `RetryWaitStatus` view (status text plus Stop) in AppShell.
- A UI test helper that opens each main section at the window’s smallest size and checks the content fits.
- A never-enrolled Jamf Pro mobile device in the demo data.

## Moved

The headings below are kept because the apps’ notes and comments still refer to them. The full earlier roadmap, with every step’s design, is private: `~/Developer/_rules/JTKit-ROADMAP.md`.

### Standards for every app

Moved to [CLAUDE.md](CLAUDE.md), “Standards for every app”.

### Release gate for every app

Moved to `~/Developer/_rules/release-gate.md`.

### Steps 1 to 12

All done. What still counts from them is in [CLAUDE.md](CLAUDE.md): “Safety rules”, “Moving a component out of the apps” and “Testing”.

#### Step 4: Keychain and saved connections

See “Preserve stored data” and “Saved lists” in CLAUDE.md.

#### Step 5: Jamf login and HTTP basics

See “Safety rules” in CLAUDE.md.

#### Follow-up for Jamf Deployer after step 5: no secrets in the store

Done. The rules are in Jamf Deployer’s CLAUDE.md.

#### Step 7: Jamf Pro, Classic API, Jamf School and device actions

See “Safety rules” in CLAUDE.md.

#### Step 8: Intune / Microsoft Graph

See “Safety rules” in CLAUDE.md.

#### Step 10: Demo mode

See “Safety rules” and “Standards for every app” in CLAUDE.md.

#### Step 11: Autonomous testing and the release check

See “Testing” in CLAUDE.md. How to run a check on this Mac: `~/Developer/_rules/live-checks.md`.
