# JTKit: roadmap

What is planned. What has changed is in the [CHANGELOG](CHANGELOG.md).

## Next version

- **The release check removes old runs:** at the end of a release check, `release-check-lib.sh` keeps that app’s 5 newest runs in `runs/` and deletes the older ones. It never deletes the current run, or a run whose ledger still lists objects that weren’t removed or can’t be read. The build folders in DerivedData and `state/gateway-build` stay as they are (they are reused, not added to). Tests cover it, including a run with objects left over and a run with an unreadable ledger.

## Planned

- **A “new JTKit app” skill:** creates a new app set up to the standards (About, Settings, updater, connections, activity log, demo mode, release check, CLAUDE.md, LICENSE, .gitignore, build-number script) and adds it to `Apps.xcworkspace`.

## Open candidates

Not decided yet.

- `RequestRecorder.isCancellation` made public (apps keep their own copy).
- A shared child-process runner: drained pipes, a time-out, SIGKILL when a tool won’t stop.
- A Graph group lookup by display name, with filter escaping.
- A typed stop error that says whether an attempt already went out (`mayHaveBeenDone`), so an app can word a stopped write honestly.
- A shared `RetryWaitStatus` view (status text plus Stop) in AppShell.
- A UI test helper that opens each main section at the window’s smallest size and checks the content fits.
- A never-enrolled Jamf Pro mobile device in the demo data.
