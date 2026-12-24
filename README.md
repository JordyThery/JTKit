<p align="center">
  <img src="docs/icon.png" width="128" alt="JTKit icon">
</p>

# JTKit

*The shared toolbox behind a family of Mac admin apps.*

[![Latest version](https://img.shields.io/github/v/tag/JordyThery/JTKit?label=version)](https://github.com/JordyThery/JTKit/tags)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![iOS 17+ (JTKitContentCaching)](https://img.shields.io/badge/iOS-17%2B%20(JTKitContentCaching)-blue)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

## What it does

JTKit is a Swift package with the code that my Mac admin apps share: checking for updates, the About and Settings windows, saved connections with their secrets in the Keychain, and clients for **Jamf Pro**, **Jamf School**, **Microsoft Intune**, **Apple Business** and **Apple School Manager**. Every app gets the same behavior, the same look and the same safeguards, written and tested once.

| Product | What it is | Used by |
| --- | --- | --- |
| `JTKit` | The package itself: everything described below | Every Mac app |
| `JTKitContentCaching` | A Mac’s content cache from Jamf: the inventory section, the macOS 27 status items, savings and health. Foundation only, so it also builds for iOS; `JTKit` includes it | Muster (iOS), through `JTKit` the Mac apps |
| `JTKitMSAL` | Microsoft’s sign-in window for Intune, the only product that depends on MSAL | Apps that sign in to Intune interactively |
| `JTKitTestSupport` | Test helpers: a mock server, an in-memory secret store, JTKit’s own live checks | Apps’ unit test targets |
| `JTKitUITestSupport` | A base class and smoke checks for UI tests in Demo Mode, and live UI tests | Apps’ UI test targets |
| `JTKitLiveCheck` | The rules, allow-list and guarded network of the release check’s live tests | Apps’ unit test targets, never shipped |

The package also builds `jtkit-live-gateway`, which the release check starts for live UI tests; apps never use it.

### Updates

`UpdateChecker` asks GitHub, at most once a day, whether the app has a newer release, shows its release notes in a sheet and downloads it on request. It doesn’t install anything: replacing the app stays a manual step. Settings gets a switch for the daily check, and the check talks only to GitHub.

### About and Settings

One About window, opened from the app menu, with the version, a copyright line JTKit writes itself, links and acknowledgements with full license texts. One Settings window with tabs in the toolbar and Updates always last, plus a Connection menu and picker that list the saved connections. Apps follow the Mac’s own Light or Dark setting.

### Connections and Keychain

A connections list and editor for several services in one list. Names, addresses and IDs are saved in the app’s settings or its own connections file; client secrets, passwords, API keys and private keys go to the Keychain (`KeychainSecretStore`), under each app’s own service name. Since 1.8.0, deleting a connection removes its Keychain secrets first; when the Keychain refuses, the connection is kept and the message says why.

### Jamf Pro, Jamf Platform API and Jamf School

Sign-in with an API client or a username and password, with tokens renewed as needed. Every command that can’t be undone or takes a PIN, a record delete and Jamf School’s Move to Trash go only with the answered confirmation, for that one connection and once; a command canceled while its request is on its way is reported as possibly sent, never as not sent. Jamf Pro device lookups, records, PreStages, sites, recovery secrets and MDM commands through the Jamf Pro API (and Update Inventory through the Classic API); Blueprints (with the values Jamf returns masked, such as Wi-Fi passwords, found by payload and key), device groups, devices and environments through the Jamf Platform API, also as a gateway to Jamf Pro; devices, groups, locations, Automated Device Enrollment and commands in Jamf School. For software update reporting, read only: Jamf Pro groups with their members’ inventory, DDM status items typed as a software update status or read raw, Declaration Reporting, and a Blueprint’s software update enforcements. Requests to the Platform API can be limited per app: so many at a time, so many a second.

### Software update rules

What a Blueprint’s software update means for each iPhone, iPad and Mac it reaches, and why a device isn’t on target: its target and deadline from the Blueprint’s rule and Apple’s release data, what Jamf actually sent it, a category with a plain diagnosis, readiness, Blueprint health and Inspect’s list of reasons. A reader does a refresh’s requests, read only. The app keeps what earlier refreshes remembered; the package saves nothing.

### Content caching rules

The Macs whose content cache is activated, from Jamf Pro’s computer inventory, with what each cache holds, served and saved, its parents and alerts, and on macOS 27 its live status from the Mac’s DDM status report. The Blueprints that send Apple’s content caching declaration, the Macs they configure and whether each applied it, and the caches no caching Blueprint reaches, such as those set up with a configuration profile or by hand. A health of OK, Warning or Fault with the reasons, and counter resets across a series of sweeps. Read only, with the permissions the software update rules already need; the app keeps its sweeps, the package saves nothing.

### Apple release data

Apple’s OS releases from SOFA (Mac Admins Open Source) and Apple’s own software lookup service (GDMF), read with GET only and no credentials: the latest release per major, the build of a version, which models (or a Mac’s board ID) can run a major, the last version a model can run, and `OSVersion` to compare versions.

### Microsoft Intune through Graph

Microsoft Entra ID sign-in and Intune managed devices and device actions through Microsoft Graph, with Graph’s paging, request limits and permission checks. Interactive sign-in uses Microsoft’s own window, in `JTKitMSAL`.

### Apple Business and Apple School Manager

One client for both: devices, device management services, assignments, AppleCare coverage, Activation Lock and activities, paced to 18 requests a minute, below Apple’s limit of about 20 per organization. In Apple Business, device commands through its built-in device management (Lock, Wipe, Clear Passcode and Lost Mode), each confirmed for one organization and sent once. Writes such as Release from Organization take their confirmation too, for one organization and once, and are refused under tests.

### Demo Mode

Fake Jamf Pro, Jamf Platform API, Jamf School, Intune and Apple servers inside the app, with sample data, so an app can be tried without a tenant. An app can add sample iPads and Macs in the middle of a software update, with Apple’s release data, to the demo Platform API, including Macs that missed the deadline, installs that hang and devices that left a Blueprint’s scope, and content caches in every state with ten days of history. An app that shows several organizations at once can add a second, smaller demo Platform organization with its own samples, and make it unreachable while the app runs.

### Activity log and redaction

Every request to Jamf, Microsoft Graph and Apple is recorded in an activity log window (⌘⇧L): method, address, status, duration, attempt and headers, and the answer of a request that failed, with secrets redacted. The log is kept in memory only. The bug-report export masks the device, user and network identifiers it finds.

### Principles the code enforces

- **Secrets are never logged or written to disk.** They live in the Keychain. Request bodies are never recorded unless an app marks a request as safe, sensitive calls are recorded without headers or bodies, and everything else is redacted before it is shown or exported.
- **A secret is never left in the Keychain without a connection pointing at it.** A connection is deleted only after its secrets are; if the Keychain refuses, the connection stays.
- **Every request to a service goes through one place.** `RequestRecorder` sends, times, redacts and logs each request to Jamf, Microsoft Graph and Apple, sign-in included; `HTTPClient` adds the shared retry rules on top. The only requests outside it are the update check and download from GitHub, and Microsoft’s own sign-in window.
- **Demo Mode never reaches a tenant.** Demo clients get a private network that answers only from the servers inside the app, and a request for a demo connection on any other session is refused before it is sent.
- **The release check’s live tests deny by default.** Every request is checked before it is sent: only tenants on a local allow-list are reached, read-only tenants get reads and sign-in only, plus commands to the devices listed for testing, and elsewhere only test objects are created, changed or deleted. Public data sources the allow-list names get a GET without credentials or cookies, nothing else. Apple Business device commands and Lost Mode are never sent.

## Used by

- [AppSettings2Blueprint](https://github.com/JordyThery/AppSettings2Blueprint)
- [Checkpoint](https://github.com/JordyThery/Checkpoint)
- [Intune Deployer](https://github.com/JordyThery/intune-deployer)
- [Jamf Deployer](https://github.com/JordyThery/jamf-deployer)
- [Jamf Migrator](https://github.com/JordyThery/JamfMigrator)
- [Serial Number Reader](https://github.com/JordyThery/Serial-Number-Reader)
- [Software Update Dashboard](https://github.com/JordyThery/Software-Update-Dashboard)
- [Muster](https://jordythery.be/muster.html) (iOS, on the App Store; `JTKitContentCaching` only)

All of them are listed at [jordythery.be/apps.html](https://jordythery.be/apps.html).

## Requirements

- macOS 14 or later (`JTKitContentCaching` alone: macOS 14 or iOS 17 or later)
- Swift 6 tools
- Xcode 16.3 or later; developed and tested with Xcode 27

## Add it to an app

1. In Xcode: **File › Add Package Dependencies…**
2. Paste `https://github.com/JordyThery/JTKit`
3. Dependency rule: **Up to Next Major Version**
4. Add the `JTKit` library to the app target, then `import JTKit` where needed.

In a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/JordyThery/JTKit", from: "2.1.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "JTKit", package: "JTKit"),
    ]),
    // an iOS app: the content cache rules only
    .target(name: "MyiOSApp", dependencies: [
        .product(name: "JTKitContentCaching", package: "JTKit"),
    ]),
]
```

## Dependencies

Only `JTKitMSAL` depends on a third-party package: Microsoft’s [MSAL](https://github.com/AzureAD/microsoft-authentication-library-for-objc), pinned to an exact version. Apps that don’t add `JTKitMSAL` ship none of MSAL, although resolving the package still downloads it.

## Versioning

JTKit follows [semantic versioning](https://semver.org) since 1.0: patch versions fix, minor versions add, major versions break. See [CHANGELOG.md](CHANGELOG.md) for what changed in each version.

## Development

Open `Package.swift` in Xcode and press ⌘U to run the tests; they make no network calls. `swift test` (with Xcode as the developer directory, e.g. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`) also runs the live-check rules’ own tests. The live checks run only when the release check switches them on, and never without the local allow-list. [ROADMAP.md](ROADMAP.md) is the development plan.

## Support

If JTKit saves you time, you can [buy me a coffee](https://buymeacoffee.com/jordythery). ☕️

## Disclaimer

This package is provided as-is, without warranty of any kind. Use it at your own risk. This is a personal project. It is not affiliated with or endorsed by my employer, Jamf, Apple or Microsoft. Issues and pull requests are appreciated. Support is best-effort.

## License

[MIT](LICENSE)
