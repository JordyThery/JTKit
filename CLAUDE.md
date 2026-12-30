# JTKit: instructions for Claude

JTKit is the shared Swift package for the apps in `~/Developer`. Keep each app’s behavior and look identical when moving code into JTKit.

My working rules are in `~/Developer/CLAUDE.md`; read it if it isn’t loaded, for example in a worktree somewhere else.

## Layout

Two main library products, both in Swift 6 language mode:

- `JTKit` (macOS 14+ only): everything below. It includes and re-exports `JTKitContentCaching`.
- `JTKitContentCaching` (1.12.0, Foundation only, macOS 14 and iOS 17, in `Sources/JTKitContentCaching/`): the content cache model, the macOS 27 status items, savings and health. Used by Muster (iOS) directly and by the Mac apps through `JTKit`.

Organize `Sources/JTKit/` in folders:

- `Core/`: Keychain, JSONValue, log redaction, request and activity logs, HTTP basics
- `Updates/`: GitHub-release update checker and update view
- `AppShell/`: About window, acknowledgements, the Settings window and reusable Settings sections (updates; connections from step 4), shared design components
- `Jamf/`: token providers (OAuth client credentials, basic auth), Jamf Pro API, Classic API, Platform API (`Platform/`: Blueprints, device groups, devices, declaration reports, environments, software update and content cache reads, paging, polling, permissions), Jamf School
- `Intune/`: Entra ID / Microsoft Graph auth and Intune device endpoints
- `ABM/`: Apple Business or Apple School Manager API
- `SoftwareUpdate/`: the software update rules (`SoftwareUpdateRules`, from Software Update Dashboard in 1.9.0): targets and deadlines per device, classification, readiness, Blueprint health, Inspect, and the reader of a refresh. Saves nothing: apps pass in what they remember
- `AppleReleases/` (1.5.0): Apple’s release data from SOFA and GDMF, read only, and `OSVersion`
- `ContentCaching/` (1.11.0): `ContentCacheRules` and `CacheSweep`, the content caches from Jamf Pro and the caching Blueprints (the model itself is in `JTKitContentCaching`)
- `Demo/`: demo mode (switch, private network, fake servers, Contoso sample data)

Test helpers are in the separate library product `JTKitTestSupport`, never in `JTKit` itself: `MockServer` (with `MockURLProtocol`), an in-memory secret store and the Blueprint deploy live check (`LiveBlueprintDeployCheck`). JTKit’s own fixtures stay in `Tests/JTKitTests/Fixtures`, read by path. `JTKitMSAL` is Microsoft’s sign-in window (the only product that depends on MSAL). For the release checks: `JTKitUITestSupport` (UI test targets only, XCTest, doesn’t link JTKit; Swift 5 language mode), `JTKitLiveCheck` (apps’ unit test targets only, never shipped; the allow-list, rules, ledger and guarded network of the live checks) and `Scripts/release-check-lib.sh` with `release-check-setup.sh` (the release-check template each app’s `Scripts/release-check.sh` loads). `Scripts/test-lock.sh` keeps UI tests and release checks on one Mac out of each other’s way (see Testing), and `Scripts/sign-and-notarize.sh` signs and notarizes an app’s release. `Scripts/check-versions.sh` is the start-of-conversation check, run from an app’s folder: its JTKit version against the latest tag, and its commits since its latest release.

## Rules for shared code

1. Nothing app-specific is hard-coded: app name, GitHub repo, bundle IDs, Keychain service names, URLs, UserDefaults keys come in as parameters or a configuration value.
2. Only what apps need is `public`; everything else stays internal.
3. Swift 6 concurrency: model types are `Sendable`; UI state is `@MainActor`.
4. macOS only, except `JTKitContentCaching`: it stays Foundation only (no AppKit, SwiftUI, Security or networking), so it keeps building for iOS. Nothing else in JTKit gets iOS code or `#if os(iOS)` branches, and IntuneOnboard and Device Assist (iOS) stay out of JTKit entirely.
5. Every component gets Swift Testing tests in `Tests/JTKitTests` (the live-check rules: `Tests/JTKitLiveCheckTests`; MSAL: `Tests/JTKitMSALTests`), with no real network calls.
6. No new third-party dependency without the owner’s approval. MSAL is the only one, in `JTKitMSAL` only and pinned to an exact version.
7. Views follow Apple’s HIG: run the apple-design skill review on any view added or changed here. Design-review fixes change only JTKit’s shared look, never a single app.
8. The package has no resources: text is plain English Swift strings (American spelling, contractions with a curly apostrophe: doesn’t, can’t), and images are SF Symbols. Adding a resource means loading it with `Bundle.module`.
9. JTKit stays on macOS 14; its minimum moves up only when all apps move together.
10. Not shared: each app’s own engine (migration, deployment, rule building) and whole Settings screens.

## Standards for every app

They apply to the Mac apps on JTKit: AppSettings2Blueprint, Checkpoint, Intune Deployer, Jamf Deployer, JamfMigrator, Serial Number Reader and Software Update Dashboard. They don’t apply to Muster (iOS, uses `JTKitContentCaching` only). When an app adopts a JTKit component, bring it in line with the standards that component covers.

- **About:** one JTKit About window in every app, opened only from the app menu (“About [App]”). Never a page inside the app, and not listed in the Window menu. It shows the version only.
- **Copyright:** JTKit’s About window writes the copyright line itself, “© [year] [author]. Released under the [license].”, from what the app passes in (MIT by default). It doesn’t read the app’s `NSHumanReadableCopyright`.
- **Acknowledgements:** the same JTKit view inside About, in every app with third-party code, with full license texts, also next to bundled copies. An app that links `JTKitMSAL` credits MSAL with `Acknowledgement.msal`; the others need no MSAL notice.
- **Settings:** one JTKit Settings window (⌘,) with tabs in the toolbar: General first (only when the app has general settings of its own), then the app’s own tabs, the Updates tab always last, the same width in every app (680 points). Connection settings go in a “Connections” tab. Diagnostics and troubleshooting (support bundles, bundled tool versions) go in an “Advanced” tab just before Updates.
- **Appearance:** every app follows the Mac’s own Light or Dark setting: no in-app Appearance choice, in JTKit or in an app. JTKit ignores a choice saved under “appearance”.
- **Updates:** “Check for Updates…” in the app menu; the daily-check switch in Settings, using JTKit’s Updates section.
- **Connections:** every app that connects to Jamf, Intune or Apple Business or Apple School Manager uses the same JTKit connections list and editor, with several services in one list.
- **Connection picker and menu:** every app with a connection picker in its main window (toolbar or sidebar) uses JTKit’s `ConnectionPicker` and also has JTKit’s “Connection” menu (`ConnectionCommands`) in the menu bar, with the same items (`ConnectionMenuItems`): the saved connections with the one in use checked (one section per role, e.g. Source and Destination), then “Edit Connections…”, which opens Settings › Connections. An app’s own items go in the picker’s slot below the connections, shown in the menu too; no app keeps a picker of its own. **Not in Jamf Deployer, on purpose:** it manages a fleet, with no single connection in use, so it has no connection picker, no Connection menu and no “Use This Connection”; its sidebar is for moving between tenants and its “Tenant” menu stays.
- **“All” in a connection picker:** a role that can use every connection at once (Checkpoint’s “All Organizations” and “All Connections”) offers “All” below its connections in the picker and the Connection menu, dimmed until there are two or more. “All” lasts for the current session only and is never saved: the app remembers only the single connection chosen, so a combined read is never a surprise at launch (`AllConnectionsChoice`).
- **Activity log:** every app that connects to those services has the same JTKit activity log window (⌘⇧L), filled automatically by JTKit’s networking. In memory only; Clear wipes it. “Export for Bug Report…” (masks device identifiers) is the main item, “Export Unmasked…” is clearly labeled; copying one entry is unmasked.
- **Demo mode:** named “Demo Mode” everywhere, in release builds too, with “Demo” in every window’s title while it is on. Confirmations still appear and name the demo organization.
- **App files under the live-check switch:** launched with `-JTKitLiveCheck`, an app writes its own files (backups, exports, journals, reports) to the run’s folder (`LiveLaunch.appFilesFolder("Backups")`, nil for an ordinary launch), never to their usual place.
- **Watchlist:** each app has a `WATCHLIST.md`: what it waits for from Apple, Jamf or Microsoft, or must recheck. Its CLAUDE.md points to it.

## Safety rules

They protect secrets, tenants, devices and saved data. The README’s “Principles the code enforces” are rules too.

- **Requests:** every request to Jamf, Microsoft Graph and Apple, sign-in included, goes through `RequestRecorder`, with `HTTPClient` on top. Redirects are followed only to HTTPS on the same host. A next page is followed only on the service’s own host; reaching the page limit (1,000 unless a call sets a lower one) is an error, never a quiet cut-off, and an answer without the expected list is an error, never an empty list.
- **Retries, one rule set for every app:** at most 4 attempts, waits of at most 60 s, every wait in the activity log and ended at once by Cancel. A 429 is retried for every method. Server errors and dropped connections are retried only for reads and for edits marked safe to repeat; a create, a device command or an Apple write is never repeated after one. A 401 gets a new token and one more try. Apple Business and Apple School Manager wait 5, 15 and 45 s and take at most 18 requests a minute per organization.
- **Secrets and the log:** request bodies are never recorded and answers only for errors, unless an app marks a specific request as safe (`recordsBodies`). The built-in sensitive calls (unlock tokens, erase and lock PINs, FileVault, Recovery Lock and LAPS secrets, Apple’s sign-in, an Intune upload’s `commit`) never record contents, whatever an app sets. A failed secret read records only its status. Error messages on screen are redacted like the log. A secret is copied only through `SecretPasteboard` (concealed, this Mac only, cleared after 60 s).
- **Irreversible commands** (wipe, retire, remove MDM profile, delete a record, release from an organization): the confirmation always names the connection, and from two devices the user types their number. A PIN is typed twice. A destructive button is never the default. An action that got no clear answer is reported as not confirmed, never as failed or done.
- **Names of what is missing:** a refused request names the missing privilege or permission from JTKit’s one table. When Jamf Pro is updated, save its API description’s privileges and its privilege list as new fixtures (`Tests/JTKitTests/Fixtures/jamf-pro-<version>-privileges.json` and `-privilege-names.json`; only those fields, no instance name) and run the tests: a renamed privilege fails them.
- **Saved lists:** a list that can’t be read is set aside as a copy, shown as an error and never saved over; it never becomes an empty list. Before an app’s first save through JTKit, its existing data is backed up once.
- **Demo mode never reaches a tenant, the Keychain or an app’s files:** its private network answers everything itself, demo connections carry `DemoSecretStore` and never enter `ConnectionStore`, and what an app saves goes to `DemoMode.scratchDirectory`. Sample data uses `*.demo.invalid` hosts, `*.contoso.example` addresses, `ZZDEMO` serials, the reserved fake UUID range and people named “Sample”; a test checks it.
- **No real tenant, customer, device or person in the repo:** tests, scripts and docs use role names and made-up values.

## Moving a component out of the apps

One component, one app at a time:

1. Compare the apps’ copies. Start from the most complete, best-tested one, and take the calls that exist from wherever coverage is widest. Where copies differ, make the difference an option, not an app-specific branch. Code without tests gets tests of its current behavior first.
2. Add it to JTKit with tests.
3. Switch the app to the JTKit version and delete the app’s own copy. Behavior and look stay the same.
4. **Preserve stored data.** Keep each app’s existing Keychain service and account names, UserDefaults keys, file locations and Codable field names by passing them in from the app. Changing them silently loses users’ saved connections and settings.
5. Build the app and run its unit tests (see “Testing”).

Apps depend on JTKit through its GitHub URL (Up to Next Major Version). Never add a local-path reference to JTKit inside an app’s project. **Exception: Muster** (iOS, `JTKitContentCaching` only) pins an exact version, because an App Store app gets only the version it was tested with. Raising it is a Muster change: set `exactVersion` for JTKit in Muster’s `project.yml`, run `xcodegen generate` there, resolve the packages and test Muster on that version; **Update to Latest Package Versions** doesn’t move an exact pin.

## Working on JTKit and an app together

Open `~/Developer/Apps.xcworkspace`. Because JTKit is in that workspace as a local package, every app in it builds against the local copy instead of the GitHub version.

## Testing

- **Unit tests** need no lock. “Run its tests” means the unit tests.
- Which UI tests to run for Jamf Deployer and AppSettings2Blueprint: `~/Developer/CLAUDE.md`.
- **UI tests and release checks take one shared lock**, `Scripts/test-lock.sh`, across all apps and sessions; its header says how to use it.
  - **Mac apps:** one UI test or release check at a time, because they use the screen.
  - **iOS apps** (Muster, Wissel): their UI tests may run at the same time, each app on its own simulators, one run per app and at most two simulator runs at once. They don’t use the screen, so they don’t wait for a Mac app’s test.
  - A release check that loads `release-check-lib.sh` takes the lock itself and stops when it’s taken: try again when `Scripts/test-lock.sh --status` says “Mac apps: free”.
  - Every other UI test of a Mac app runs under `Scripts/test-lock.sh "<app> UI test" <command>`, one of an iOS app under `Scripts/test-lock.sh --simulator <app> "<app> UI test" <command>`, always with the same app name. Both wait their turn: the apps’ own UI test and screenshot scripts do this themselves, a bare `xcodebuild test` of a UI test goes behind it. Never start a UI test through the Xcode MCP, which can’t take the lock.
  - A run that is stopped keeps the lock until everything it started has ended; `--status` then names the process that’s left. Only the session that started it may stop it. Never remove a lock file. A script that takes the lock itself starts with the lines in the header of `test-lock.sh`: they ask `--held`, never a variable.
- **Release check:** each app has `Scripts/release-check.sh`, in five stages that stop at the first failure: build from its own project against the published JTKit and sign in to the app’s allow-listed tenants (`--tenants`: all of them); unit tests; short UI smoke tests in demo mode; **required live checks against sandbox tenants**; and a report. It may run unattended (start with `nohup`, then poll). `release-check.sh --only <test>` runs just that test on the last build of the same source: a partial run, never a release check.
- A change to `JTKitContentCaching` is also built for the iOS Simulator (`xcodebuild -scheme JTKitContentCaching -destination 'generic/platform=iOS Simulator' build`).

### Live checks

- Only tenants on the allow-list, `~/Library/Application Support/JTKit Release Check/allowlist.json`: outside every repo, never committed, hostnames, non-secret IDs and access levels only. Deny by default. Tenants are added only by the owner; never a customer tenant.
- Access is enforced in code (`JTKitLiveCheck`): read-only tenants get GET only (plus sign-in and sign-out), and commands only to the test devices listed for them (Blank Push, Update Inventory and check-in; interruptive ones only after the serial prompt and never to a device marked `interruptive: false`). Apple Business and Apple School Manager are read only: assign, unassign, release and deadline changes never run. Elsewhere only `JTKTEST`-prefixed objects are created, and only objects the run created are changed or deleted. Cleanup on every exit, also on failure.
- The production Jamf Pro is read only, and only with `--include-production` (or the allow-list’s `productionReads`). A production entry that opts in (`productionTestDevices`) also takes Blank Push, Update Inventory and check-in to its listed test devices, never an interruptive command.
- No interruptive command ever goes to the Mac the release check runs on. An unattended run never sends one. The serial prompt isn’t built yet, so today every interruptive command is refused and listed under “Refused requests” in the report.
- A public data host the allow-list names (`publicHosts`) gets a GET without credentials or cookies, nothing else.
- Never ask for secrets in chat and never print them. Credentials come from the login Keychain: the apps’ saved connections, or `release-check-setup.sh`, which asks in Terminal with hidden input.
- Jamf Deployer’s live check keeps OpenTofu’s state and its store in a temporary folder and never pushes in Team Mode. It only reads the Day 0 checks and never changes a tenant-wide setting.
- Jamf Migrator’s live check migrates only the objects the check made, and never runs Delete mode or Wipe. Intune Deployer’s never assigns to All Devices.

## Versions and documentation

- Semantic versioning: patch for fixes, minor for additions, major for a breaking API change. `JTKit.version` and the tag (`x.y.z`) match.
- The CHANGELOG is for developers using the package and the record of each version: what changed and what an app must do.
- The README is public and describes the package to other developers. When a change makes a statement in it untrue (products, areas, principles, requirements), update it in the same commit.
- What is planned: `ROADMAP.md`.

## Releasing an app

Moved to `~/Developer/_rules/release-steps.md` (steps, signing, uploads) and `~/Developer/_rules/release-gate.md` (what comes before a release).

## Releasing JTKit

Moved to `~/Developer/_rules/release-steps.md`.
