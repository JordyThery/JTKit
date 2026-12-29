# Changelog

## 2.3.1 (2026-12-29)

### Changed
- **Software update rules: a pending version older than the rule’s target is never the target.** For a Blueprint that
  follows Apple’s releases, `TargetRules.fromDevice` keeps the rule’s version and deadline also when the older version
  isn’t recognized as the Blueprint’s earlier step (on a Mac: when no other device reported the same deadline). Before,
  such a device was measured against the older version and its deadline. The older version is in the new `olderPending`,
  with the deadline the device reports. It isn’t said to be the Blueprint’s own, and the device never counts as past its
  deadline. Recognized earlier steps, newer pending versions and a Blueprint that names a version are unchanged.
- Inspect has the findings “Older version pending” and “Older version past its deadline” for such a version.
- The failure reason “Update failed due to low space.” reads “Update failed: the device has too little free space”, or
  “Downloaded, install blocked by too little free space on the device” for a downloaded update.
- A release check that can’t start because a UI test holds the lock names that test.

### Fixed
- Software update rules: a Mac that misses its deadline and reports only a new time stays past the deadline, with that
  time as its next install attempt. Since 2.3.0 the new time could be taken as its deadline, because the report time of
  the version was used for the deadline too.

### Added
- `JamfPro.SoftwareUpdateStatus.PendingVersion.deadlineUpdated`: when the device last reported its deadline.
- `SoftwareUpdateRules.OlderPending`, `DeviceTarget.olderPending` and `DeviceStatus.olderPending` (optional; a saved
  history without it still reads).
- **`Scripts/test-lock.sh`:** runs a UI test under a lock shared by all apps on a Mac, and waits while another holds it. A Mac app’s UI test takes the release check’s lock, so one of those runs at a time. With `--simulator <app>`, UI tests of iOS apps run side by side: one run per app, two at once. A stopped run keeps the lock until everything it started has ended, and `--held` tells a script whether it runs under the lock.
- **`Scripts/sign-and-notarize.sh`:** archives an app from its own project, exports it with Developer ID, notarizes, staples and checks it, and makes the zip.

## 2.3.0 (2026-12-28)

### Changed
- **Software update rules: only the Blueprint’s current deadline counts.** Once a Blueprint asks for a newer version, no
  device counts as past the deadline of the older one: `DeviceStatus.pastDeadline` is measured against the current
  target’s deadline only, whether the device reported the older version before or after the newer one was posted. A
  late earlier step no longer sets it, and `DeadlineZones.zones` lists every device at its current target’s deadline
  (no “…, earlier step” rows). `earlierStepVersion`, `earlierStepDeadline` and `earlierStepLapsed` are unchanged and
  still say which earlier deadline a device missed, as does Inspect’s “Earlier step past its deadline”. Inspect no
  longer calls a downloaded earlier step “Update stuck” while the current deadline hasn’t passed.
- **Software update rules: a long install is 16 hours for a Mac** (`TargetRules.longInstallMac`), and stays 4 hours for
  an iPhone or iPad (`TargetRules.longInstall`). A Mac that installs at its deadline at night often reports the new
  version only at its next check-in the following day. The diagnosis and Inspect’s finding name the device’s own
  number of hours. `TargetRules.installGrace` stays 4 hours.
- **Software update rules, diagnoses.** A device in No activity that contacted Jamf after the update started reads
  “Checks in, but hasn’t sent a status report since the update started”; without contact since, it keeps “No report
  since the update started (switched off or not synced yet)”. A failure reason “No software updates found” reads “No
  update offered (check deferrals and compatibility)”, as “No update found” does. “Software update failed.” reads
  “Update failed (the device gave no details)”. What `needsAttention` counts is unchanged.
- **A command that reached Jamf Pro, Jamf School or Intune and got no clear answer is `Outcome.unconfirmed`, not
  `.failed`.** A 5xx answer, a timeout, a dropped connection or a cancel while the request was on its way, as for
  Apple Business. The line (“Jamf Pro didn’t confirm the command (HTTP 504). It may have been sent: check the device
  in Jamf Pro before sending it again.”) is in the new `DeviceOutcome.detail`. `ActivityLog.recordCommand` records
  “… not confirmed for 1 device” as a warning with that line, never as a failure, and `Result.statusSummary` counts it
  (“1 not confirmed.”). An app that shows `Outcome.line` for an unconfirmed device should show `DeviceOutcome.line`
  instead, which gives the product’s own text.

### Added
- `TargetRules.longInstallMac` and `TargetRules.longInstall(isComputer:)`.
- `MDMCommand.DeviceOutcome.detail` (an optional argument of its initializer) and `DeviceOutcome.line`.

### Fixed
- **A pending version’s report time (`PendingVersion.updated`) comes from its version keys:** the nested
  `softwareupdate.pending-version` item, or its flattened `os-version` and `build-version`. It was the newest of every
  key under that prefix, so a deadline or a stray key a device rewrote later made an old pending version count as
  reported after the update started.

## 2.2.0 (2026-12-24)

### Added
- **`JamfPlatform.MaskedValues` finds the values the Blueprints API returns masked.** Jamf Pro 11.34.1 returns a Wi-Fi
  payload’s `Password`, and `UserName`, `UserPassword` and `OuterIdentity` in its `EAPClientConfiguration`, as ten
  asterisks. `MaskedValues.locations(inSteps:)` and `BlueprintDetail.maskedValues` list every string of only asterisks
  (four or more, `MaskedValues.isMask`) in a configuration profile payload, by step, component, payload type,
  identifier and display name, and key (`Location.key`, `keyPath`, `path`, `payloadName`), never the value.
- **The demo Blueprints server masks these values the same way:** a read returns the mask, and the stored value is kept
  when the mask comes back in a payload with the same `payloadIdentifier` that holds it, also with other changes or
  components around it. With a new identifier, in a payload that never had the value or in a new Blueprint, the mask
  is refused with 400 `VALIDATION_FAILURE`; leaving the key out deletes the stored value.
  `DemoJamfPlatformServer.blueprint(id:)` returns the stored values.
- **`JamfPlatform.Client.naming(permissions:_:)`** runs any of the client’s calls and, when the Platform API refuses
  one, names the given Jamf Account permissions on the error, so its 403 hint lists them. A direct Jamf Pro connection’s
  errors are passed on unchanged.
- `JamfPlatform.Permission.categoriesRead`, `selfServiceRead` and `categoriesListReads`: listing categories
  (`GET pro/v1/categories`) over the Platform API needs both `categories:read` and `self-service:read` (403 with only
  the first, Jamf Pro 11.34.1). A direct connection needs only Read Categories.
- **Demo mode answers `GET pro/v2/mobile-device-groups`** on the demo Jamf Pro servers, in the same shape as v1, which Jamf deprecated on 2026-05-28. v1 still answers.

### Fixed
- **A command refused before it reached the server is no longer reported as “may have been sent”:** a secure
  connection that couldn’t be set up (an untrusted, expired or refused certificate, a failed handshake) or a request
  the system wouldn’t send is a plain failure on Jamf Pro, Jamf School and Intune, as a server that couldn’t be
  reached already was. Apple Business commands now say “Nothing was sent.” in these cases too.
- **A command refused with HTTP 401 whose new sign-in then got no answer is a plain failure**, not “may have been
  sent”: the refused request wasn’t carried out and the next one never left the Mac.

## 2.1.0 (2026-12-23)

### Changed
- **Software update rules: a device on a beta build of the target’s own version isn’t on target.** A device whose build
  ends in a lowercase letter (a seed, e.g. `24A5340c`) on exactly the target’s version, while the target’s build isn’t a
  seed, is classified by its state instead, with “Runs a beta of 27.4 (build …); the release … isn’t installed yet”. Its
  install state for that version now counts. New `ClassificationContext.targetBuild`, set from `DeviceTarget.build`.
  Other builds of the same version (device-specific release builds) stay on target.
- **`Graph.Client.intuneDevicesBySerial()` picks the record that synced last** when Intune holds several for one serial
  (before: the first listed, which could be the old record of a re-enrolled device).
- **A command that reached the server and then got a 5xx answer, timed out or lost its connection is reported as “may
  have been sent”** on Jamf Pro, Jamf School and Intune, as Apple Business commands already were: the device’s outcome
  is `.failed(MDMCommand.unconfirmedMessage(on:detail:))`, e.g. “Jamf Pro didn’t confirm the command (HTTP 504). It may
  have been sent: check the device in Jamf Pro before sending it again.” A 4xx answer, a server that couldn’t be reached
  and a failed read before the command stay plain failures.

### Added
- `MDMCommand.unconfirmedMessage(on:detail:)`, `Connection.userInAddressProblem`.
- **Several records with one serial number on one server are no longer hidden:** `JamfPro.Batch.otherRecords` and
  `recordCount(serial:)` list the records after the first, and `Graph.Client.intuneDeviceRecordsBySerial()` returns every
  Intune record per serial, the one that synced last first.
- `BearerTokenSource.forgetToken(rejected:)`, with a default that forgets any token; JTKit’s three token providers
  forget only the rejected one.
- `JamfPro.Privilege` names for the Self Service icon upload (`POST /v1/icon`), which takes any one of four
  privileges: `createSelfServiceBookmarks`, `updateSelfServiceBookmarks` and `updateMobileDeviceSelfService`, next to the
  existing `updateSelfService`.

### Fixed
- **The bug-report export masks every serial number in a filter:** after a serial or UDID key
  (`hardware.serialNumber==`, `serialNumber=in=(…)`, `filter[serialNumber]=`), every value is a device identifier,
  also a serial of letters only and one typed in lowercase.
- **A server address with a username or password in it is refused** (`Connection.addressProblem` says “Leave the
  username and password out of the address.”, new `Connection.userInAddressProblem`; `isWebAddress`, `jamfBaseURL`,
  `serverOrigin` and `JamfSchool.baseURL` don’t accept it), and the activity log drops the user part of any address.
- **Redaction hides more secrets:** keys such as `apikey`, `pwd`, `psk`, `pincode`, `macOsUnlockCode`, `privatekey`,
  `recoverykey` and any key ending in `signature` (`X-Amz-Signature`); JSON escaped inside a JSON string, as in Graph’s
  nested error messages; and an XML value in CDATA.
- **A rate limit never waits longer than its window** after the Mac’s clock is set back (before, it waited for as long
  as the clock went back, e.g. an hour for Apple’s limit per minute).
- **An approval used for a whole send can’t also be used device by device, and the other way round**
  (`Graph.Client.send(_:to:approval:)` and `perform(_:intuneDeviceID:approval:)` with one approval).
- **A late 401 no longer throws away a token another request just renewed:** the client forgets only the token the
  refused request was sent with, so requests in flight sign in once, not once each (Apple counts each sign-in).
- **A number too large for an integer in an answer is read as missing instead of stopping the app** (a Platform API
  count, a content cache status value of `nan`, `inf` or beyond 64 bits). Also in `JTKitContentCaching`.
- `release-check-lib.sh`: a `TEST_RUNNER_JTKIT_LIVE_INCLUDE_PRODUCTION` inherited from the calling shell is cleared
  unless `--include-production` is given; the header says correctly where secrets are kept.

## 2.0.1 (2026-12-18)

### Changed
- **Apple Business and Apple School Manager writes say “device management service”**, the term both of Apple’s guides
  use, instead of “MDM server”: the titles of `ABM.ActivityType` (“Unassign from Device Management Service”, “Assign to
  “the Selected Device Management Service””, Migrate), their consequences, and the refusal of a write without one. Only
  text changed; API names, identifiers and request bodies are the same.

## 2.0.0 (2026-12-18)
A major release: approvals are required in more places, so code written for 1.17 needs the changes under “Breaking”.

### Breaking
- **Every confirmation is tied to its connection and used once.** `MDMCommand.needsDestination(on:)` is now true for
  every command that needs an approval (`!canBeUndone`, a PIN, Apple Business, Lost Mode), on every product. Make the
  confirmation with the sending client’s `commandDestination`; an approval made without one, for another connection or
  already used is refused with `MDMCommand.Refusal`. New: `JamfSchool.Client.commandDestination` (the instance) and
  `Graph.Client.commandDestination` (the tenant, from the new `tenantID:` parameter of `Graph.Client.init` or from a
  `Graph.TokenProvider`, which now has `tenantID`). A Graph client without a tenant can’t send a command that needs a
  confirmation. `Graph.Client.perform(_:intuneDeviceID:approval:)` sends to one device per call: an approval for N
  devices covers N different devices, each once.
- **Record deletes and Move to Trash take an approval:** `JamfPlatform.Client.deleteComputer(id:approval:underTests:)`,
  `deleteMobileDevice(id:approval:underTests:)` and `JamfSchool.Client.trash(udid:approval:underTests:)`. Make the
  confirmation as before and tie it with `confirming(.deleteJamfProRecords, destination:)` or
  `confirming(.moveToTrash, destination:)`; one approval covers `deviceCount` records, each once. Under tests they are
  refused (`TestRun.CommandPolicy.recordRefusal`) unless the client works on a demo network or `underTests: .allowed`
  is passed (a mock server, a live check’s guarded network).
- **Apple Business and Apple School Manager writes take an approval:** `ABM.Client.submit(_:approval:)` and
  `perform(_:approval:)`. Tie the confirmation from `ActivityType.confirmation(...)` with
  `confirming(.apple(type), destination: client.commandDestination)`; it covers `deviceCount` devices, each once,
  in one activity or several (Unassign sends one per current server), and an activity for more devices is refused.
  Under tests a write is refused like a command (`commandsUnderTests`, `TestRun.CommandPolicy.appleWriteRefusal`),
  except for a demo organization.
- **A new software update category, `StatusCategory.notRead`** (“Status not read”, raw value `not-read`): a device whose
  status report couldn’t be read (a server error, a timeout, a refused read; not a 404) and whose inventory doesn’t
  show it on target. It isn’t measured, like `targetUnknown`: it is left out of `measured`, the counts and the progress
  figure, so a failed read no longer raises the share on target. Switches over `StatusCategory` need the new case; use
  `isMeasured` instead of comparing with `targetUnknown`. `DeviceInput` has `statusReadFailed`.

### Added
- `MDMCommand.ConfirmedAction` (`.deleteJamfProRecords`, `.moveToTrash`, `.apple(_:)`) and
  `Confirmation.confirming(_:destination:)`; `Approval.action`.
- `MDMCommand.unconfirmedMessage(on:)`: the “didn’t confirm the command, it may have been sent” text per product.
- `StatusCategory.isMeasured` and `StatusCategory.notReadWarning(_:)`, the dashboard’s warning for a refresh with
  unread status reports; `Reader.read` adds it to `problems`.
- `Reader.applicable(for:os:in:)` and `Reader.stepWarnings(_:osNames:)`; `Reader.read` adds a warning when several
  software update steps apply to the same devices.

### Fixed
- **A command canceled while its request is on its way is never “not sent”**, on any product: Wipe, Remove MDM Profile,
  Lock, Restart, Shut Down, Clear Passcode, Redeploy Framework, Renew MDM Profile and Blank Push on Jamf Pro, every
  Jamf School command and every Intune command now fail with `unconfirmedMessage(on:)`, as Lost Mode and Apple Business
  did. Canceled before its request left (during a read or a wait), the device is still `.skipped(.stopped)`.
- **The update step is picked per device:** a step whose predicate asks for another OS family, or excludes this one, is
  never used; a device no step applies to is Target unknown (“The Blueprint has no software update for macOS”), no
  longer measured against the first step. Among several steps for the same family, simple version comparisons in the
  predicate (`@status(device.operating-system.version) BEGINSWITH '26'`, `>=`, `<`, … joined by AND) choose the step.
  `Reader.block(for:os:in:)` takes the device’s OS.
- **A device without a contact date isn’t “Offline: no contact for more than 30 days”:** its newest status report counts
  as its last sign of life; with neither, it isn’t called offline.
- The activity log says “Lock Computer not confirmed for 1 device” for an unconfirmed command, and “Wipe Device didn’t
  reach the device” for one device, instead of “reached none of the 1 device”.
- The confirmation’s field limit reads “Keep each field to 500 characters or fewer.”
- Content caching: “Cache pressure 72% in the last hour” and “Moving its data (40%)”, without a space before %.
- A Jamf Pro record delete and `Graph.Client.send("DELETE", …)` repeated after a dropped connection count a 404 as done.
- The update checker removes its downloaded zip once the save panel closes, and reads a tag with a capital `V`.
- Redaction: keys with `passphrase` or `credential` are secrets; a header whose name looks like a secret’s key
  (`X-API-Key`, `X-Auth-Token`) is hidden; a `Location` header keeps no signature in its query.
- Connections settings: Test Connection’s success and “Unsaved changes” keep their text at full contrast, with the
  color on the symbol.

### Changed
- The bug-report export and its tooltip say that connection names and server addresses aren’t masked.
- `KeychainSecretStore.Accessibility` documents that the login keychain ignores it (it applies to the data-protection
  keychain only).
- Live checks: the ledger names Jamf Pro’s `static-groups` and `smart-groups` with their family
  (`computer-groups/static-groups`), so a computer group and a mobile device group with the same ID are different
  objects; a Classic scope’s `computer_group` or `mobile_device_group` must be a run’s group of that family; the JSON
  scope check also reads `smartGroup`, `groupId`, `targetGroupId` and similar keys.

## 1.17.3 (2026-12-17)
A patch release. Nothing to change in code written for 1.17.2.

### Changed
- **Lock Computer through Apple Business** goes only to supervised Macs, as Apple documents: `needsSupervision(on:)`
  is true for it on `.appleBusiness`, so a Mac known to be unsupervised is skipped (`SkipReason.notSupervised`). Its
  consequence now says where the unlock PIN is and what a locked Mac can’t take: “The Mac locks the next time Apple
  Business reaches it. Apple Business creates a six-digit unlock PIN, shown only in Apple Business: Devices › Inventory ›
  this Mac, Overview, “Device is locked”. While the Mac is locked it can’t be wiped: a Wipe waits until someone unlocks
  it with the PIN.”
- **Wipe Computer through Apple Business** says the Mac needs macOS again: its consequence now ends “macOS then has to be
  installed again before the Mac can be set up.”, after the PIN sentence. A Mac wiped this way, locked or not, is left
  without a working macOS.

### Added
- `MDMCommand.appleLockPINNote`: “The unlock PIN is in Apple Business, on this Mac’s page.”, for an app’s status line
  once the lock reached the Mac.
- Demo mode: the Mac in Apple’s built-in device management is supervised, like the iPhone and iPad, so Lock reaches it;
  the demo server refuses Lock to an unsupervised device with Apple’s 12064.

## 1.17.2 (2026-12-17)
A patch release. Nothing to change in code written for 1.17.1.

### Fixed
- **A Mac in Apple’s built-in device management is a Mac:** `ABM.ManagedDevice.isMac` now reads Apple’s
  `PRODUCT_FAMILY_MAC`, the family name `v1/mdmDevices` uses; only `MAC` was read before, so every Mac there counted as
  an iPhone or iPad. Demo mode’s list now names families as Apple does (`DemoWorld.Family.managedFamily`).
- **A server error for a device’s details is answered at once:** `appleManagedDeviceDetails(id:)` throws the new
  `ABM.ManagedDetailsUnavailable` (with Apple’s status) on HTTP 5xx instead of retrying after 5, 15 and 45 s. Apple
  answers this way for as long as a Mac is locked or being erased. A 404 is still nil.

### Changed
- **Wipe Computer through Apple Business** says where the unlock PIN is: its consequence now ends “Apple Business creates
  a PIN to unlock the Mac after the erase: Devices › Inventory › this Mac, Overview.”
- **A command Apple rejects without a reason** is now `.rejected(nil)`, and its line is the whole of
  `ABM.unexplainedRejection`: “Apple Business didn’t accept it and gave no reason. This happens when a device has only
  just enrolled, or when a Mac is already locked or has a lock waiting.” A rejection with Apple’s reason reads as
  before.

## 1.17.1 (2026-12-16)
A patch release. Nothing to change in code written for 1.17.0.

### Changed
- **Jamf Pro’s Lost Mode commands go through `v2/mdm/commands`** (`ENABLE_LOST_MODE` with `lostModeMessage`,
  `lostModePhone` and `lostModeFootnote`; `DISABLE_LOST_MODE`; `PLAY_LOST_MODE_SOUND`), directly and through the
  Platform API gateway (`/pro`), one request per device. Nothing depends on the Classic API’s `mobiledevicecommands` any
  more: Jamf Pro 11.28.0 removed Disable Lost Mode from it, which answered HTTP 400 “Invalid command”. As for Lock, a
  device needs its management ID (otherwise `SkipReason.noManagementID`), and
  `MDMCommand.privileges(for:)` now lists “View MDM command information in Jamf Pro API” next to “Send Mobile Device
  Lost Mode Command”. Enable Lost Mode’s request is still recorded without its contents.

### Fixed
- **Apple Business commands rejected without a reason:** when Apple answers a command execution with no ID and every
  device rejected (`devicesAccepted` 0, no error), each device is now `.rejected` instead of `.sent` with the warning
  “returned no command to follow”. A rejection without Apple’s reason reads `ABM.unexplainedRejection`: “Apple Business
  didn’t accept it: no reason was given. A device that has only just enrolled can take a few minutes to appear in Apple
  Business; try again shortly.”
- Demo Mode: Apple Business answers a command whose devices it all rejects the same way (no ID), Jamf Pro’s Lost Mode
  commands are answered on `v2/mdm/commands`, and the Classic API answers Disable Lost Mode with “Invalid command”.

## 1.17.0 (2026-12-12)
A minor release. Code that switches over `MDMCommand`, `MDMCommand.Product`, `MDMCommand.Outcome` or
`MDMCommand.SkipReason` exhaustively needs the new cases (see Added); everything else written for 1.16 compiles
unchanged. Demo Mode answers exactly as in 1.16.0 unless an app opts in.

### Added
- **Device commands through Apple Business’s built-in device management** (Apple Business API 2.9):
  `ABM.Client.send(_:to:approval:)` sends Lock Computer, Wipe Computer, Wipe Device, Clear Passcode and Lost Mode as
  `mdmCommandExecutions`, in groups of 100 serial numbers, and watches the status for up to 30 seconds (first read after
  2 seconds). `checkAgain(_:)` reads the status of an earlier send once more; `commandExecution(id:)` reads one
  execution (`ABM.CommandExecution`, with `StatusSummary` and `DeviceStatus`). A send is never repeated after a server
  error or a dropped connection: those devices are `.unconfirmed` (“Apple Business didn’t confirm the command. It may
  have been sent: check the device in Apple Business before sending it again.”), and so are devices whose send was
  canceled after its request left the Mac. A failure before it left (the sign-in, no network, a host that can’t be
  found or reached) reads as not sent, ending in “Nothing was sent.” A 429 is retried. A 403 names the
  permission “View and manage devices using built-in device management”; a 400, 404, 409 or 422 shows Apple’s detail.
  A device that answers Apple’s error 12078 reads “The device is in Lost Mode. Disable Lost Mode first.” Apple School
  Manager has no device commands. `ABM.commandType(_:)` maps a command to Apple’s type; Set Recovery Lock, Set
  Firmware Password and Rotate FileVault Key have none.
- **Lost Mode:** `MDMCommand.enableLostMode`, `.disableLostMode` and `.playLostModeSound`, for supervised iPhones and
  iPads in Apple Business and Jamf Pro (Classic `mobiledevicecommands`, directly and through the Platform API gateway;
  privilege `JamfPro.Privilege.sendMobileDeviceLostModeCommand`). Jamf Pro’s Lost Mode keeps its own defaults for
  enforcement and sound. Not available in Intune or Jamf School. `JamfPro.MobileDevice.Security.lostModeEnabled` reads
  the state; the message, phone number, footnote and location are never decoded, and their keys are masked in the log.
- `MDMCommand.Product.appleBusiness`, `MDMCommand.Target.appleBusiness(serial:kind:supervised:)` and
  `Target.supervised`: a device known not to be supervised is skipped for Lost Mode (and for Clear Passcode in Apple
  Business) with `SkipReason.notSupervised`.
- `MDMCommand.Parameters` (message, phone number, footnote): passed to `Confirmation.problem(…parameters:)` and
  `approve(…parameters:)`, carried by the approval and never shown in a description. Enable Lost Mode needs a message,
  a phone number or both.
- **Approvals bound to their destination:** `MDMCommand.Destination`, `Confirmation(…destination:)`,
  `Approval.destination`, `ABM.Client.commandDestination`, `JamfPlatform.Client.commandDestination` and
  `JamfPro.Client.commandDestination` (all `nonisolated`, so a caller on the main actor reads them without waiting). For Apple
  Business and Lost Mode the approval must name the organization or connection it is sent to, and is used once:
  every approval of one confirmation carries the confirmation’s identity, so answering it twice sends once.
  Approvals made without a destination keep working for Jamf Pro’s other commands.
- New outcomes: `.acknowledged`, `.waitingForDevice`, `.rejected(String?)`, `.unconfirmed` and `.reported(String)`, with
  `Outcome.line` and `reachedDevice`; `Result.executions` and `Result.statusSummary`. `Result.watchWasStopped`: the
  command was sent and the status watch was stopped (its devices stay waiting for the device); `checkAgain` clears it.
- `ABM.ManagedDeviceDetail.isSupervised`, `isInLostMode` and `isLocked`.
- `TestRun.CommandPolicy` and the `commandsUnderTests:` parameter of `ABM.Client`’s initializers: under tests, an Apple
  Business command is refused before anything is sent (`.refusedUnderTests(log:)`, the default), unless a unit test on
  a mock server passes `.allowed`. Only a client on a demo network’s session is exempt (a missing rate limit isn’t).
- A Jamf Pro Lost Mode command canceled after its request left the Mac reads as a failure with
  `MDMCommand.jamfProUnconfirmedMessage` (“may have been sent”), never as not sent.
- JTKitLiveCheck refuses every `mdmCommandExecutions` request (“Apple Business device commands are never run”) and
  every Lost Mode command (“Lost Mode is never sent in a live check”), also to listed test devices.
- Demo Mode, opt-in: `DemoAppleBusinessServer.addBuiltInDeviceManagement()` adds “Contoso Built-in Management” with
  `DemoWorld.builtInDevices` (43–45: a Mac, a supervised iPad that never answers, and a supervised iPhone in Lost Mode
  and Activation Locked) and answers sends and status reads; commands change these devices until the app quits.
  `setActivationLock(_:lockType:serial:)` sets what Apple reports for one device (USER or MDM; nil: no
  `isLocked`). The demo Jamf Pro reports
  `lostModeEnabled`, takes the three Lost Mode commands, and has `setLostMode(_:serial:)` and `isInLostMode(serial:)`.

### Changed
- `ABM.Client.activationLock(serial:)` returns nil when Apple’s answer has no `isLocked`: unknown, no longer “off”.

## 1.16.0 (2026-12-11)
A minor release. Code written for 1.15 compiles unchanged; a refused Jamf Platform API or Jamf Pro sign-in reads
differently (see Changed). Demo Mode’s Contoso answers exactly as in 1.15.1.

### Added
- **A second demo Jamf Platform organization, opt-in:** `Connection.demoJamfPlatformEurope`, “Contoso Europe (Demo)”, a
  second tenant of the same company with its own ID, environment and demo-network host
  (`contoso-europe-platform.demo.invalid`), served by `DemoMode.jamfPlatformEurope()` and `source(for:)` from its own
  server, `DemoMode.jamfPlatformEuropeServer`. An app shows it only by listing it among its demo connections
  (`DemoConnectionChoice`), so every other app’s Demo Mode stays as it was. Its server starts with two device groups
  and no Blueprints.
- `DemoSoftwareUpdate.Organization`: one organization’s software update samples (devices, groups, Blueprints, rules,
  history) with `install(on:now:)`, `deadline(now:)`, `macPairs`, `iPadPairs` and `pastRefreshes(now:)`. `.contoso`
  is the set the statics describe; `.contosoEurope` has three iPads and four Macs (serials `ZZDEMOE…`), an iPad
  Blueprint for 27.0.2, and a Mac Blueprint named “Contoso – Mac Update” like Contoso’s, with minor updates 14 days
  after release. `DemoSoftwareUpdateServer(now:organization:)` serves either.
- `DemoContentCaching.Organization` (`.contoso`, `.contosoEurope`) and `pastSweeps(of:now:)`: Contoso Europe’s caching
  Blueprint, one cache that is OK, an offline Mac in scope that hasn’t received it, and a cache without a caching
  Blueprint, all in Lyon Office (Berlin Office has no cache).
- **A “can’t be reached” switch:** `DemoJamfPlatformServer.isUnreachable`, which an app can flip while it runs. While
  on, every request to that server, the sign-in included, fails without an answer (“A server with the specified
  hostname could not be found.”, not retried); other demo servers carry on. `DemoResponse.unreachable` and
  `DemoResponse.failure` let any demo server answer that way. `DemoJamfPlatformServer.init` takes `environmentID:`
  and `organizationName:` for the environment it lists.
- `ConnectionRole.active(selection:all:demo:)`: the single role with “All” (an `AllConnectionsChoice`). The picker keeps
  its VoiceOver name, “Connection: …”, instead of “Active connection: …” for a role built by hand.
- `MDMCommand.privileges(for:)`: every Jamf Pro privilege a command needs, its own first (`privilege(for:)`, which
  stays): Redeploy Jamf Framework also “Read Computer Check-In”; the commands sent through `v2/mdm/commands` also “View
  MDM command information in Jamf Pro API”; Clear Passcode also “Read Mobile Devices”; Blank Push also “Send
  Declarative Management Command”. `JamfPlatform.Client.localAdminRotationTimePrivileges` lists the two of the LAPS
  settings read.
- `JamfPlatform.APIError.technicalMessage(appHints:)`: the text `message(appHints:)` gave in 1.15.

### Changed
- **A refused sign-in reads as one plain sentence.** `JamfPlatform.APIError.message()` (and `localizedDescription`)
  for a sign-in refused for its credentials (401, or 400 with OAuth’s `invalid_client`, `unauthorized_client` or
  `invalid_grant`) is now “Sign-in failed: the client ID or secret isn’t accepted.” (“the username
  or password” for a Jamf Pro user account), then the hints, instead of “Sign-in failed: HTTP 401 Unauthorized” and the
  server’s error lines. The technical text stays: `technicalMessage()` and `report` give it as before, and the token
  provider writes the status, the server’s error lines and the Trace ID to the activity log, as one warning on the
  refused sign-in (the sign-in’s own contents are never recorded). Other sign-in failures (another 400, a server
  error) and the Apple, Microsoft and plain `HTTPError` texts are unchanged. A test that checks a refused sign-in’s
  “HTTP 401” or the server’s words should check `technicalMessage()` instead.
- Redeploy Jamf Framework takes its two privileges from `privileges(for:)`; a refusal names the same two as in 1.15.1.

## 1.15.1 (2026-12-03)
A patch release. Code written for 1.15.0 compiles and behaves the same, except for the privileges named below.

### Fixed
- Redeploy Jamf Framework (`v1/jamf-management-framework/redeploy/{id}`) names both privileges Jamf Pro needs for
  it: “Send Computer Remote Command to Install Package” and “Read Computer Check-In”. A refusal now says “The API
  role is missing one of these privileges: …” with both, instead of only the first.
  `MDMCommand.privilege(for:)` still returns the command’s own privilege; its documentation names the second one.
- `JamfPlatform.Client.localAdminRotationTime()` (`v2/local-admin-password/settings`) names both privileges Jamf Pro
  needs for the read: “Read User-Initiated Enrollment” and “Update Local Admin Password Settings”. It still answers
  nil when the setting can’t be read.

## 1.15.0 (2026-12-03)
A minor release. Code written for 1.14 compiles unchanged, except a `switch` over `MDMCommand` without a `default`,
which needs the two new cases.

### Added
- `MDMCommand.restartComputer` and `.shutDownComputer`: Restart and Shut Down for Macs on Jamf Pro, sent as
  `RESTART_DEVICE` and `SHUT_DOWN_DEVICE` through `v2/mdm/commands` with each Mac’s management ID, directly and over
  the Platform API (`pro/v2/mdm/commands`, Jamf Account permission `device-actions:execute`). Privileges: “Send
  Computer Restart Command” and “Send Computer Shut Down Command” (new in `JamfPro.Privilege`), plus “View MDM command
  information in Jamf Pro API”. Like Restart and Shut Down Device: undoable, no PIN, no typed number, not shown as
  destructive. A Mac without a management ID is skipped. Jamf School and Intune keep Restart Device for Macs.
- Restart Computer can ask the user instead of restarting at once (Apple’s `NotifyUser`, macOS 11.4 and later; the
  user can dismiss the request): `JamfPlatform.Client.send(_:to:approval:notifyingUser:)`, off by default.
  `MDMCommand.canNotifyUser`, `consequence(on:notifyingUser:)` and `Confirmation(…, notifyingUser:)` with
  `Confirmation.notifiesUser` give the confirmation its text and keep the choice. Every other command ignores it.
- Jamf Pro 11.32’s inventory fields, nil when Jamf sends null or nothing: `Computer.General.awaitingConfiguration`,
  `Computer.Security.lockdownModeEnabled` (from the SECURITY section, which `computerSections` doesn’t ask for),
  `MobileDevice.General.awaitingConfiguration` and `.returnToServiceEnabled`, and
  `MobileDevice.Security.lockdownModeEnabled`. Demo Mode’s Jamf Pro answers them.
- `ABM.AuditEvent.category` and `.subjectType`, as Apple sends them (raw, so values Apple adds later come through).

### Changed
- **The User-Agent of every request JTKit sends** follows Jamf’s application header guidelines:
  “<product>/<version> <comment>”, the app’s bundle name percent-encoded (spaces were removed before), its short
  version, then `JTKit/<version>`, e.g. `Serial%20Number%20Reader/1.7.2 JTKit/1.15.0`. This is what Jamf, Apple,
  Microsoft and SOFA now see in their logs, for every API request and every sign-in. A bundle without a name uses the
  process name, one without a version `0`.
- `AppleReleases.Client`’s `userAgent` is optional and defaults to JTKit’s User-Agent. A value given is still sent as
  it is.

## 1.14.0 (2026-11-30)
A minor release: new API, all of it opt-in. Code written for 1.13 compiles unchanged, and without the new options
every client retries exactly as in 1.13.2.

### Added
- `JamfAvailability`, a connection’s shared “Jamf is unavailable” state, and `HTTPClient.useAvailability(_:)`. Only a
  client given one changes: a 503, or a web page on any server error, isn’t tried again; it marks the connection and is
  thrown without its body. While the connection is marked, reads are held back without being sent (`JamfUnavailable`,
  with the time of the next try) for 30, 60, 120 and then 180 seconds; when a hold ends, one read goes as the probe, and
  any real answer ends the hold. Writes are never held. Declaration Reporting’s 503 (`ddm/report/…`) is its throttle:
  thrown at once, the connection’s state left alone.
- `RetryRules.offlineIsADrop` (default true): false makes `.notConnectedToInternet` final, so a read fails at once
  instead of after the retries’ waits.
- `JamfPlatform.TokenProvider.scope`: the `scope` claim of the last OAuth token answer (the Platform API lists the
  integration’s Jamf Account permissions there), and `TokenProvider.scope(in:)` to read it from an answer.
- `JamfPlatform.Client.confirmedMissing`, put on every error the client throws as `APIError.confirmedMissing`: which of
  the error’s permissions the app knows are missing. Jamf’s 403 doesn’t say which one is.
- `JamfPlatform.PermissionCheck.allowedNotFoundCodes`: the error codes of a 404 only a reader with the permission gets
  (Security Cloud’s `SEARCH_DOMAIN_NOT_SET`), so the check counts as allowed.
- `JamfPlatform.Client.lenientMobileDeviceList(_:)`: the mobile device list (`v2/mobile-devices/detail`) with
  `exception-handling=LENIENT`, where one device Jamf Pro can’t process gives null sections instead of a 500 for the
  page. Opt-in per request: JTKit’s own lookups by serial number and UDID match on the hardware section, where a null
  section would read as “not found”, so they keep Jamf’s strict default.
- `JamfPro.Computer.OperatingSystem.fileVault2Status`: Jamf Pro’s “FileVault 2 Status” (`ALL_ENCRYPTED`, …), read
  from the OPERATING_SYSTEM section. `DiskEncryption.fileVault2Enabled` stays as Jamf sends it.
- `KeychainSecretStore.Accessibility.whenUnlockedThisDeviceOnly`, for new items an app chooses to keep out of backups
  and migrations. The default (`.systemDefault`) and existing items are unchanged.
- `MockResponse.delay` (`JTKitTestSupport`): an answer that comes later, while other requests run.

### Changed
- An error thrown for a server error (5xx) whose body is a web page carries no body, so no HTML or CSS becomes error
  text. The activity log keeps the answer as it came. JSON error bodies, and other statuses, are unchanged.
- Never recorded (`SensitiveRequests`): the Platform API sign-in (`/auth/token`), a LAPS account’s `…/audit`, the GSX
  connection, the SSO certificate, the SMTP server, Classic policies and configuration profiles (computer and mobile
  device), Security Cloud, Remote Assist and Jamf Protect’s history. The patterns are `NSRegularExpression`s.
- `Redaction` hides a script’s contents (`scriptContents`, `script_contents`, `script_contents_encoded`), as Jamf
  Pro’s script and extension attribute lists return them.
- `IdentifierMasker`: a Classic record’s `general` section (`computer`, `computer_history`, `mobile_device`,
  `mobile_device_history`) is the device, so a policy log’s Mac name is masked without its serial number.
- Demo Mode: the LAPS settings carry `autoRotateEnabled` and `autoRotateExpirationTime`, as a tenant answers them, and
  the demo Blueprint’s passcode component is in Jamf’s documented shape (`version`, each setting with `Included` and
  `Value`).
- Shared state that sat behind `nonisolated(unsafe)` or an `@unchecked Sendable` class (the test-run and demo
  networks’ routes, the demo Platform API servers, the Blueprint deploy baselines, the computer paths per server,
  `MockURLProtocol` and `MockServer`) is behind `OSAllocatedUnfairLock`.

## 1.13.2 (2026-11-27)
A patch release. Code written for 1.13 compiles unchanged.

### Fixed
- `Redaction.text` hides a Bearer or Basic credential in any letter case again (`bearer …`, `BEARER …`,
  `basic …`), and after a quoted `'authorization': 'bearer …'` as well as `"Authorization": "…"`. Sentence words
  such as “Basic authentication is disabled” or “Invalid bearer token” stay readable.
- `ABM.TokenProvider.token(beforeSigningIn:)`: a request that is cancelled while it waits for the shared sign-in
  (and its rate-limit slot) throws `CancellationError` at once. When no request waits any more, the wait for the slot
  ends and no sign-in is sent; a later request signs in afresh.
- `JamfPlatform.TokenProvider`: a sign-in refused for a non-HTTPS address no longer counts in `signInCount`.

### Live checks (`JTKitLiveCheck`)
- The rule against group and PreStage members (1.13.1) applies only to group and PreStage resources (for example
  `computergroups`, `computer-groups`, `static-groups`, `device-groups`, Graph `groups`, `computer-prestages`),
  not to any path that contains “group”, such as Graph’s `groupPolicyConfigurations` or Classic accounts.
  `0`, `false`, null and empty values name no members; a body that is neither JSON nor XML isn’t refused by this
  rule; removals such as `…/scope/delete-multiple` pass.

## 1.13.1 (2026-11-27)
A patch release. Code written for 1.13 compiles unchanged; one behavior is stricter (see Changed).

### Changed
- `JamfPlatform.Client.init(baseURL:…)` and `JamfPlatform.TokenProvider.init(tokenURL:…)` use `https://` only, as
  `HTTPClient`’s public init already did. With an `http://` (or any other non-HTTPS) address, every request is
  refused before it is sent and logged as Blocked (`HTTPError.invalidURL`, wrapped in `JamfPlatform.APIError` by the
  client), and the token provider throws `HTTPError.invalidURL` without reading the secret. The `init(connection:…)`
  forms are unchanged: `Connection.jamfBaseURL` never gives an `http://` address.

### Fixed
- `Connection.jamfBaseURL` drops a trailing `/api` from a Jamf Pro server address (as `JamfWebLink` and Jamf School
  already did), so `https://myorg.jamfcloud.com/api` no longer signs in at `/api/api/oauth/token`.
- `ABM.TokenProvider.token(beforeSigningIn:)`: requests that arrive while the first one waits for its rate-limit
  slot share that sign-in without taking a slot of their own, so a burst of requests with no token no longer fills
  Apple’s window with sign-in slots.
- `Redaction.text` keeps the words of a sentence such as “Basic authentication is disabled for this API” or “Invalid
  bearer token”. A Bearer or Basic value after `Authorization:` is still hidden; elsewhere `Bearer` and `Basic` (as
  written) hide what follows when it looks like a credential. (1.13.2 makes the match case-insensitive again.)
- `ConnectionStore.delete(id:)`: when the list can’t be saved after the secrets were deleted, the
  `ConnectionStoreError.couldNotSave` message says the connection is still listed and which secrets are already gone.
- `IdentifierMasker.identifiers(inPath:)` (the bug-report export) also collects a UUID after a device path segment
  (`devices`, `mobile-devices`, `computers-inventory`, `managedDevices`, …; Jamf School’s UDIDs), a serial of 10–12
  capital letters after such a segment, and the account name of a LAPS read (`…/account/{name}/…`).
- `Graph.TokenProvider` passes the client secret to the recorder as a known secret and removes it from the error it
  throws, as the Jamf and Apple providers do.
- A mobile device group’s `members(of:)` throws `pageLimitReached` after 1,000 pages instead of returning a list
  cut short.
- `KeychainSecretStore`: an item that isn’t UTF-8 text throws `SecretStoreError(status: errSecDecode)` instead of
  reading as “none stored”.
- `SoftwareUpdateRules.InspectWorkflow` keeps each device’s reads in one value and returns it once, so a Release
  build with Swift 6.4 can’t lose a device’s result (swiftlang/swift#93208).
- A session from `TestRun.refusingSession` no longer stays in memory after it is released. `OSVersion` builds its
  pattern once instead of on every read.

### Live checks (`JTKitLiveCheck`)
- A write to a group or PreStage that names members (`members`, `assignments`, `serialNumbers`, `computers`,
  `criteria`, Classic `<computers><computer>`, `<computer_additions>`, Graph `members@odata.bind`,
  `groups/{id}/members/$ref`, …) is refused, and so is a smart or dynamic group (`groupType` SMART, `is_smart`,
  a `smart-groups` path, Graph `DynamicMembership` or `membershipRule`). Empty member lists stay allowed.
- A mobile device’s own detail (`…/mobile-devices/{id}/detail`, which holds its unlock token) counts as a device
  secret and is never read; the detail list (`…/mobile-devices/detail`) stays readable.
- A device command that is decided but not sent (skipped or answered wrongly at the serial prompt, or the run
  stopped) no longer counts toward the three-device limit.

## 1.13.0 (2026-11-27)
A minor release. Code written for 1.12 compiles unchanged; only the wording of one health reason changes.

### Added
- `ContentCacheRules.CacheHealth.evaluate` takes `lastContact: Date? = nil`, the Mac’s last contact with Jamf Pro.
  When the inventory report is older than `warningReportAge`, the reason says why: a Mac in contact within
  `warningReportAge` reads “In contact today, but no inventory report for 11 days” (today, yesterday or N days ago);
  one out of contact for longer reads “No contact for 60 days”. Without a last contact the reason stays “No inventory
  report for N days”. The levels don’t change: the report’s age still decides Warning and Fault, with the same
  thresholds.

### Changed
- `ContentCacheRules.Sweep` passes each cache’s `lastContact` to `CacheHealth.evaluate`, so a sweep’s caches get the
  new reasons.

## 1.12.1 (2026-11-27)
A patch release. Code written for 1.12 compiles unchanged.

### Fixed
- `ContentCacheRules.Sweep` also asks the computer inventory for the `HARDWARE` and `OPERATING_SYSTEM` sections, in
  the same pages (no extra requests; a page of 100 Macs is about 40 % larger). A `CacheRecord` now has its
  `serialNumber`, `model` and `osVersion`, and a cache a caching Blueprint reaches is matched to its declaration
  reports by serial number again: its declaration reads as applied when it is, instead of not received with a
  Warning.
- `computer(serial:)`, `computers(serials:)`, `mobileDevice(serial:)` and `mobileDevices(serials:)` always ask for
  the `HARDWARE` section, which holds the serial number they match on, also when the `sections` passed leave it out.
- The demo servers answer an inventory list (`v4/computers-inventory`, `v2/mobile-devices/detail`) with only the
  sections asked for, and `GENERAL` when none is, as Jamf Pro does.

## 1.12.0 (2026-11-27)
A minor release: the content caching model, savings and health as their own product. Code written for 1.11
compiles unchanged and behaves the same.

### Added
- `JTKitContentCaching`, a library product that needs only Foundation, so an iOS app can use it without the rest of
  JTKit. It supports macOS 14 and iOS 17 or later (iOS for this product alone). It holds `ContentCaching` (the
  `CONTENT_CACHING` inventory section), `ContentCacheStatus` (the macOS 27 status items), `DDMStatusItem`, and
  `ContentCacheRules` with `Savings` and `CacheHealth`.

### Changed
- `JTKit` includes and re-exports `JTKitContentCaching`. `JamfPro.ContentCaching`, `JamfPro.ContentCacheStatus` and
  `JamfPro.StatusItem` remain available as type aliases of the new types. `ContentCacheRules`’ snapshots, series and
  sweep stay in `JTKit`.

## 1.11.0 (2026-11-26)
A minor release: content caching rules, read only. Code written for 1.10 compiles unchanged and behaves the same.

### Added
- `ContentCacheRules` (new area `ContentCaching/`), with the permissions the software update reader already needs
  (`devices:read`, `blueprints:read`, `device-groups:read`, `declarations:read`) and GET only. Saves nothing.
  - `Sweep(client:)` / `Sweep(jamfPro:platform:)` and `read(skipping:now:progress:)`: every Mac in
    `v4/computers-inventory` with the `GENERAL` and `CONTENT_CACHING` sections, sorted by ID (the list can’t be
    filtered on the cache: every Mac is read), keeping those whose cache is activated; after the first page the pages
    its `totalCount` announces are read at once, `pageReads` (16) at a time. Then each cache’s status report
    (`parallel`, 4), the Blueprints with a content caching declaration (a Blueprint in `skipping` with the same
    `updated` time is known to have none and isn’t read again), their computer groups and members, and the
    declaration’s reports. A failed inventory page or a refusal stops the sweep; anything else is a `problem` and the
    rest stands. `Result`: `caches` (`CacheRecord`), `cachingBlueprints` (`CachingBlueprint` with `configured`
    Macs, activated or not, and how the declaration stands on each), `unplanned` (the caches no caching Blueprint
    reaches, also those set up with a configuration profile or by hand), `notCaching` (to pass to the next
    sweep), `snapshots`, `healthBySite`, `problems`. Inventory pages are recorded in the activity log only when they fail.
  - `CacheHealth.evaluate(_:status:reportDate:declarationApplied:serverTimeZone:thresholds:now:)`: OK, Warning or
    Fault with the reasons. Fault: activated but not running, a cache or startup status other than OK, registration
    with Apple failed, every parent unhealthy, no inventory report for 7 days. Warning: registration pending, cache
    pressure of 50 % or more, a parent unhealthy, an alert in the last 24 hours, data moving to another volume or a
    failed move, no inventory report for 48 hours, the caching declaration not applied. How full a cache is is never a
    rule. `Thresholds` holds the numbers; macOS 27 status items newer than the inventory report decide first.
  - `Savings.compute(_:)`: bytes returned to clients, peers and children minus bytes stored from Apple, never below
    zero; personal (iCloud) bytes are shown beside it and never counted.
  - `CacheSnapshot` (Codable, what an app keeps per cache per sweep), `Series.deltas(_:)`, `isReset(from:to:)` and
    `total(_:since:cacheID:)`: a reset when the counters’ start moves, the cache’s GUID changes or a counter goes down.
  - `DeclarationState.state(configuration:activation:)`: applied, pending, awaiting sync, failed, invalid, not
    received, or not for this device when the activation reports `Info.Predicate`.
- `JamfPro.ContentCaching`: the inventory’s `CONTENT_CACHING` section (usage, limits, pressure, categories,
  counters since `totalBytesAreSince`, parents, alerts, registration, data migration); `JamfPro.Computer.contentCaching`
  and `JamfPro.InventorySection.contentCaching`.
- `JamfPro.ContentCacheStatus(items:)`: macOS 27’s `content-cache.info`, `.status`, `.parents` and `.peers` status items,
  flattened, as nested JSON or as `{key=value}` text. Within one item, keys more than a minute older than its newest
  key are ignored (`droppedKeys`); removed parents and peers are left out.
- `JamfPlatform.ContentCacheSettings` and `BlueprintDetail.contentCacheSettings`: Apple’s
  `com.apple.configuration.content-cache.settings` in any component that lists declarations (`com.jamf.ddm-strict`,
  `com.jamf.ddm.custom-declarations`), with the identifier Jamf gives it (`…_declaration_custom_<n>`).
  `Blueprints.cachingBlueprints(skipping:)`.
- `JamfPlatform.DeclarationReport.payloadType`; `JamfPro.GroupMember.siteName`; `JamfPro.Site.assignedName` (nil for
  Jamf Pro’s “no site”).
- `SoftwareUpdateRules.DeviceStatus.siteName`: the device’s Jamf Pro site, from its group member, saved with the device
  (`siteName`); a device saved before 1.11.0 reads without one. `DeviceStatus.init` takes it as a last parameter with a
  default.
- Demo Mode: `DemoContentCaching`, installed with `DemoSoftwareUpdate.install(on:)`: four caches (OK, Warning, Fault,
  and one no caching Blueprint reaches), a Mac the caching Blueprint configures that isn’t a cache, the Blueprint “Contoso – Content Caches” and
  its group, a site on every demo device, and `pastSweeps(now:)` with one counter reset.

### Changed
- The demo Platform API lists a fifth group (Content Cache Macs) and the caching Blueprint next to the two update Blueprints; the demo computer
  inventory answers without a filter (every Mac).

### What an app needs to do
- Nothing.

## 1.10.0 (2026-11-25)
A minor release: a faster Blueprint health step in the software update reader, with the same results. Code written
for 1.9 compiles unchanged.

### Added
- `SoftwareUpdateRules.Reader.pageReads` (16): page reads of the Blueprint’s declaration reports in flight at a time,
  shared by every declaration. After a declaration’s first page, the pages its `totalCount` announces are read at
  once; more pages follow one after another, as before, should devices have been added meanwhile or when the answer
  carries no count. The 5xx and `Retry-After` handling is unchanged.
- `SoftwareUpdateRules.BlueprintHealth.reads(blueprintID:statuses:blocks:)` and `Reads`: which of the Blueprint’s
  update declarations a refresh reads in full and which once. Devices keep reporting every declaration they ever
  received, so a cfg/act pair no device in scope holds active is read once, by its activation: its newest inactive
  report, which carries the predicate Jamf last gave the pair, as the catalogue would pick it from every report.
  `pairKey(_:)` names a pair. `Reader.declarationReports(_ reads:inputs:progress:)` returns `DeclarationReadings`
  (the reports, the samples, a problem); the `[String]` form reads everything in full, as before.
- `JamfPro.SoftwareUpdateStatus.activeDeclarationIdentifiers`: the declarations the device reports as active.
- `Reader.groupKinds(platformGroupIDs:platformGroups:)`: the reader lists only the Jamf Pro group kinds the
  Blueprint’s scope holds, so an iPhone-only Blueprint doesn’t list computer groups.

### What an app needs to do
- Nothing. The rows, the “others don’t apply” count, Inspect’s list of the Blueprint’s declarations and the
  coverage of each device are as before.

## 1.9.1 (2026-11-25)
A patch release: Inspect can read through two clients, as the reader does. Code written for 1.9 compiles unchanged and
behaves the same.

### Added
- `SoftwareUpdateRules.InspectWorkflow(jamfPro:platform:parallel:)`: the status reports go to `jamfPro`, the device and
  its declaration reports to `platform`, so an app can give each its own request limits. `jamfPro` and `platform` are
  public; `client` is now the Platform client.

### What an app needs to do
- Nothing. `InspectWorkflow(client:parallel:)` sends every read to its one client, as before.

## 1.9.0 (2026-11-25)
A minor release: the software update rules of Software Update Dashboard, shared, and request limits on the Platform
API client. Code written for 1.8 compiles unchanged.

### Added
- `SoftwareUpdateRules` (new area `SoftwareUpdate/`): what a Blueprint’s software update means for each iPhone, iPad and
  Mac it reaches, and why a device isn’t on target. `TargetRules` gives a device its target and deadline from the
  Blueprint’s rule and Apple’s release data, and reads what Jamf sent it; `Classifier` sorts each device into a
  `StatusCategory` with a plain diagnosis (`DeviceStatus`, Codable); `ReadinessCheck`, `BlueprintHealth`,
  `DeadlineZones` and `ServerTimeZoneCheck`; Inspect (`InspectFindings`, `InspectWorkflow`). `Reader` does a refresh’s
  reads (GET only) and measures every device: Jamf Pro reads go to one client and Platform API reads to another, so an
  app can give each its own limits. Nothing is saved by JTKit: what earlier refreshes remembered (`ReportedDeadlines`,
  the first public postings) comes in from the app, and what to keep goes back to it.
- `JamfPlatform.Client`: `maxConcurrent` and `rateLimit` on both initializers (nil: no limit, as before). With a
  window of a second or less, a rate-limit wait under a second isn’t written to the activity log or shown in
  `RequestWaits`; a per-minute limit logs every wait, as before.
- `JamfPro.SoftwareUpdateStatus.PendingVersion.targetLocal`: the deadline as a local date-time without an offset.
- `JamfPro.GroupMember.lastSeen`: the newer of the last contact and the last inventory update.
- `DemoSoftwareUpdate`: status times that line up with the last contact, two Macs that report their next install
  attempt after a missed deadline, a Mac installing with no contact since, a failure to get the bootstrap token,
  update files Apple no longer has, macOS 15.7.4 posted publicly again after its release, and a pilot iPad and Mac
  that were in scope two and three days back only (`formerDevices`, `PastRefresh.formerMembers`).

### Changed
- `PendingVersion.targetDate` and `targetOffset` also read a deadline written with a 12-hour clock
  (`2026-11-23 10:59:11 PM +0000`, any space before AM or PM; 12 AM is midnight). 24-hour texts read as before.
- `DemoSoftwareUpdate`: the Mac Blueprint’s time of day is 22:59 (`macDeploymentTime`), and the Studio Macs group has
  16 Macs.
- `DemoSoftwareUpdateServer`: the first read of each demo scope group in a launch also lists a pilot device
  (`formerDevices`: Pilot Mac 01 in Studio Macs, Pilot iPad 01 in Field iPads); later reads don’t.

### What an app needs to do
- Nothing to compile. An app that counts the demo Macs sees 16 Studio Macs instead of 11, and 17 on the first read of
  Studio Macs in a launch (with Pilot Mac 01); Field iPads has Pilot iPad 01 on its first read too.

## 1.8.1 (2026-11-17)
A patch release: no crash in Release builds made with Swift 6.4 when several reads run at once. Code written for 1.8
compiles unchanged and behaves the same.

### Fixed
- Swift 6.4’s optimizer can miscompile a task-group child that returns its value from both a `do` and a `catch`
  around a `try await` (swiftlang/swift#93208). In Release builds only, a result could be lost or arrive under the
  wrong key, and the app could crash. Each place a JTKit task-group child runs, and each JTKit function such a
  child calls, now keeps its result in a local and returns it from one place:
  - `JamfPlatform.Client.mobileDevices(serials:sections:recording:)`: the second read of records that never
    enrolled, and the Classic asset tag read behind it.
  - `computers(serials:)` and `mobileDevices(serials:)`: each 50-serial read, including the one-serial-at-a-time
    reads after a refused list filter (the first one still decides, as before).
  - `checkPermissions(_:maxConcurrent:)` (also `testConnection(checks:summary:)`): each check’s result.
  - `JamfPlatform.Client.send(_:privileges:)` and the Platform API read under the Declaration Reporting and
    software update status reads; `declarationReports(deviceID:filter:)` and
    `declarationReports(declarationIdentifier:filter:)`.
  - `ABM.Client`’s requests (also the ones that answer nil for a 404), and `Graph.Client`’s requests.

### What an app needs to do
- Nothing to compile. An app’s own task-group or `async let` children that return from both a `do` and a `catch`
  around a `try await` have the same problem: store the result in a local inside the `do`/`catch` and return once at
  the end.

## 1.8.0 (2026-11-11)
A minor release. Code written for 1.7 compiles unchanged; deleting a saved connection now stops when the Keychain
refuses.

### Changed
- `ConnectionStore.delete(id:)` deletes the connection’s secrets first and removes the record only when they are all
  gone; a secret that isn’t there counts as deleted. When the Keychain refuses one (locked, access refused), it throws
  `ConnectionStoreError.keychainRefused` and the record stays in the list, so the connection can be deleted again.
  Secrets deleted before the refusal stay deleted, and the error says which. Before, the record was removed first and a
  refused delete left the secret in the Keychain with no connection pointing at it. Demo connections never touch the
  Keychain, as before.
- `ConnectionStoreError.keychainRefused` has a second associated value, `deletion` (nil by default, so
  `.keychainRefused(status:)` still builds and compares as before): a `ConnectionStoreError.RefusedDeletion` with the
  connection’s name, the refused secret and those already deleted. Its message says the connection was kept.

### What an app needs to do
- Settings › Connections without its own `delete` closure: nothing; the error shows below the list.
- An app that calls `delete(id:)` itself: show the thrown error, and don’t treat the connection as gone when it
  throws.
- An app that removes a connection or its secrets by its own path: delete the secrets first with the throwing
  `writeSecret(nil, for:)` (not `setSecret(nil, for:)`, whose result is easy to ignore), and remove the record only
  when they are all gone.
- A `switch` that names `.keychainRefused(status: let status)` with its label needs the second value
  (`.keychainRefused(let status, _)`).

## 1.7.0 (2026-11-10)
A minor release: read-only additions. Code written for 1.6 compiles unchanged.

### Added
- `JamfPro.GroupMember.deviceOwnershipType` and `appleEnrollmentType`: how a mobile device enrolled, from the
  inventory already read (`general.deviceOwnershipType`, `general.appleEnrollmentType` of `v2/mobile-devices/detail`,
  or the same keys in a membership record). `isUserEnrollment` reads Apple’s type first, else Jamf Pro’s; nil when the
  inventory says neither.
- `DemoSoftwareUpdate`: an older pending version reported with the newer version’s deadline (`Device.deadlineOf`), a
  failed earlier step past its deadline, a Mac on an older release of a major it can’t leave (and a 15.7.3 sample
  release), an iPad enrolled with User Enrollment and a Mac that isn’t supervised. The demo inventory gives each
  device’s supervision and enrollment.

### Changed
- `DemoSoftwareUpdate`: the unsupervised iPad’s failed declaration gives a reason that holds for its enrollment (the
  device couldn’t reach Apple’s software update service) instead of a supervision requirement, which Apple doesn’t
  have for device-enrolled iPhones and iPads.

## 1.6.0 (2026-11-10)
A minor release: read-only additions for software update reporting. Code written for 1.5 compiles unchanged, and
existing functions behave as before, except that a declaration’s device list now sends the filter it needs.

### Added
- `JamfPlatform.Client.statusItems(managementID:kind:)`: every item of a device’s DDM status report, whatever the
  value’s type (text, number, boolean, object or list as compact JSON), each with its `JamfPro.StatusItem.valueKind`.
  Nil for a device without a report (404); a refusal (403) is thrown and names `devices:read`. `ddmStatusItems` is
  unchanged.
- `JamfPlatform.Client.devices(pageSize:)`: the Platform API’s device list (`devices/v1/devices`, every page by
  `page` and `page-size` until `hasNext` is false; `devices:read`), each with its Platform ID and serial number: one
  paged read instead of a lookup per serial. A refusal or a failed page is thrown, never read as an empty list.
- `JamfPro.SoftwareUpdateStatus.supplementalBuild` and `.supplementalExtraVersion` (a Rapid Security Response,
  `device.operating-system.supplemental.*`), `.batteryHealth` (`device.power.battery-health`) and
  `.declarationIdentifiers` (every identifier in `management.declarations`, from nested JSON, Jamf Pro’s
  `{key=value}` text or flattened keys, each once).
- `JamfPro.GroupMember.diskEncryption`: a Mac’s FileVault; `members(of:)` asks for the `DISK_ENCRYPTION` section.
  `JamfPro.Computer.DiskEncryption` has a public initializer.
- `JTKitUITestCase.saveInTestFolder()` and `SavePanelNotInTestFolder`: an open Save panel is moved to the test’s
  own folder and saves only once it shows that folder; otherwise it is canceled and the test fails.
- Demo: `DemoSoftwareUpdate` answers Declaration Reporting per declaration (400 without a filter, as Jamf does);
  the Mac Blueprint sends a configuration and activation pair per version range with its predicate
  (`macPairs`, `iPadPairs`); an invalid and a failed declaration, devices awaiting sync and pending, an unsupervised
  iPad, a Mac with a Rapid Security Response, battery health and FileVault, a Mac whose bootstrap token isn’t
  escrowed, a Mac on a version no range covers and a Mac on a beta of an unreleased major (no target); each device’s
  status report lists its declarations. `DemoSoftwareUpdate.pastRefreshes(now:)` gives earlier states for a history
  (another rule, a pilot group in the scope). `DemoMode.appleReleaseServer` with `isUnreachable` makes the demo
  release feeds fail. The demo answers the whole Platform device list, a page at a time, and writes
  `passcode.is-present` as a boolean, as Apple’s item is.

### Changed
- `declarationReports(declarationIdentifier:filter:)` sends `active==true,active==false` when no filter is given:
  the list answers 400 to a request without one.

## 1.5.0 (2026-11-09)
A minor release: read-only calls for software update reporting, Apple’s release data, and public data sources
in the release check. Code written for 1.4 compiles unchanged, and existing functions behave as before.

### Added
- `JamfPro.SoftwareUpdateStatus`: a device’s DDM status items read as a software update status (install state,
  pending version, failure, install reasons, beta, OS version and build, model, board ID, passcode, newest time),
  from flattened keys or Jamf Pro’s `{key=value}` text. `JamfPlatform.Client.softwareUpdateStatus(managementID:kind:)`
  returns nil for a device without a report (404) and throws a refusal (403), naming `devices:read` on the
  Platform API. `JamfPro.serverDate(_:timeZone:)` reads a time Jamf Pro writes in its own local time. The install
  reasons are read from Jamf Pro’s flattened `softwareupdate.install-reason.reason` too; the pending version has
  `updated` (when it was reported), `targetDate` and `targetOffset` (a deadline written with an offset).
- `JamfPro.Computer.security` (`bootstrapTokenEscrowedStatus`, `bootstrapTokenAllowed`), read when the `SECURITY`
  section is asked for; `members(of:)` asks for it, so `GroupMember` has a Mac’s bootstrap token. Other reads are
  unchanged.
- Jamf Pro groups: `JamfPro.DeviceGroup`, identified by kind and number together (`id`, a `DeviceGroup.ID`;
  `groupID` is Jamf Pro’s number, which a mobile device group and a computer group can share), with
  `DeviceGroup.ID(_:)` for the Jamf Pro group a Platform API group stands for;
  `mobileDeviceGroups()`, `computerGroups()`, `jamfProGroups(_:)` and `members(of:)`, which
  returns `JamfPro.GroupMember`s with their inventory: a mobile group from its membership pages, a smart computer
  group from its member IDs and a static one from the Classic API, then the computers from `v4/computers-inventory`
  in batches of 100. A mobile membership that holds only IDs and names (as the Platform API answers it) is filled
  in from `v2/mobile-devices/detail`. Membership pages are read until one adds no new device, so an answer
  without a total or a next-page flag can’t repeat forever or count a device twice.
- Declaration Reporting: `declarationReports(deviceID:filter:)` and `declarationReports(declarationIdentifier:filter:)`,
  every page, typed (`JamfPlatform.DeclarationReport`), with the Blueprint and step an identifier comes from.
  Without a filter a device’s report asks for every declaration, then for the Blueprints’ when that’s refused.
- `BlueprintDetail.softwareUpdateBlocks` and `Blueprints.softwareUpdate(blueprintID:)`: every software update
  enforcement of a Blueprint with its step and activation predicate (manual, latest, semantic, or Apple’s
  declaration in a custom-declarations component, with its build), read only.
- `BlueprintDetail.softwareUpdateSettings`: a Blueprint’s software update settings components (deferrals,
  recommended cadence, automatic actions, standard-user updates, notifications, Rapid Security Responses, beta),
  only what the Blueprint includes, with each component’s step and activation predicate.
- `AppleReleases` (SOFA and GDMF) with `OSVersion`: the latest release per major, builds, supported models or
  board IDs per major, the last version a model can run, marketing names. `Catalog.supports(release:model:boardID:)`
  checks one release’s own device list, for a release Apple published for some devices only: by the device ID
  first, then the model, and only when Apple lists that ID for the release’s major (nil when the release has no
  list or the device isn’t recognized, such as an Intel Mac reporting `X86LEGACYAP`). `Release.postings` keeps
  every GDMF entry of a version (build, devices, posting date, public or not); `Catalog.publicPosting(of:model:boardID:)`
  gives the public posting meant for a device and `build(of:model:boardID:)` its build. A release’s date is the
  first any source gives. A source that can’t be read is named in `problems`; the rest is used. `OSVersion` reads
  version strings only (up to three parts, optionally after a name and with a Rapid Security Response’s letter);
  a build, a model identifier or four parts give nil.
- `JamfPlatform.APIError.permissions`: a refusal can name several Platform API permissions (`permission` stays,
  as the first of them). `JamfPlatform.Permission` names the read permissions; `PermissionCheck.devicesRead`.
- Demo: `DemoSoftwareUpdate.install(on:)` adds sample iPads and Macs in every update state, their groups, status
  and declaration reports, and two Blueprints, to the demo Platform API for an app that asks for them; the
  Contoso world and every other app’s demo are unchanged. `DemoAppleReleaseServer` answers the release feeds
  on the demo network’s own hosts. Release dates are relative to now; the demo iPad
  Blueprint asks for a specific version, the Mac Blueprint enforces minor updates seven days after their release.
- Release check: the allow-list may list `publicHosts`. A request to one is sent only as a GET without a body,
  credentials, cookies, an authorization header or a credential in the query; every other host is decided as
  before. A public host must be a plain host name (not an address) and never a tenant’s or a sign-in service’s;
  `LiveCheckPolicy` applies the same rule to an allow-list built in code. A public host’s redirect is handed back,
  never followed. `LiveCheckRun.record` masks every step name and note (`LiveCheckRun.redacted`: UUIDs, long hex,
  serial-shaped words), and `neverReport(_:)` adds values a test read: names and serials are masked anywhere, a
  numeric Jamf Pro ID where it stands as an ID (after `id`, `group`, `device` and the like, or in a path), so counts,
  dates, versions and builds stay readable.
- Demo: a demo Mac’s pending update reports the Mac Blueprint’s deadline, with an offset as Macs write it.

## 1.4.0 (2026-11-03)
A minor release: UI tests survive a fresh test runner, and three additions for the Blueprint apps. Code written for
1.3 compiles unchanged, and existing functions behave as before.

### Fixed
- `JTKitUITestCase`: a test whose first event is a key press (⌘, in `openSettings()`, as `checkSettingsTabs` and
  `checkConnectionsEditor` start) no longer stops a fresh UI test runner in CoreGraphics
  (`CGS_REQUIRE_INIT`). Before a test’s first event, once per runner, JTKit clicks the title bar of the app’s
  window (`clickBeforeFirstEvent()`, in `setUp`, `relaunch` and `launchLive`, before `didLaunch()`). The runner’s
  CoreGraphics starts with that click; XCTest’s own screenshots start it otherwise, but a scheme with
  `systemAttachmentLifetime = "keepNever"` takes none. The click lands near the window’s top-left corner (40
  points in, 4 down: above the window buttons, left of any toolbar item), which assumes the first window has a
  standard title bar. It waits up to `firstWindowTimeout` (20 s, overridable; 0 for an app that opens no window)
  for a window, and once a launch in the runner showed none, later launches don’t wait again.
- `JTKitUITestCase.record(_:)`: a failure is printed first (`UITEST-FAILURE file:line: message`) and flushed at
  once, so the log keeps it whatever happens next. The failure screenshot is taken only after the runner’s first click; before it, the
  failure is recorded without one instead of stopping the runner.
- `JTKitUITestCase.record(_:)`: an issue that doesn’t fail the test, such as a runtime warning the app logs
  (`[Security] … This method should not be called on the main thread`, of warning severity), gets no screenshot and
  no `UITEST-FAILURE` line, and no longer uses up the test’s one failure screenshot. Under `keepNever` that
  screenshot stopped the runner, so the release check reported a test that hadn’t failed as failed.

### Added
- `JamfPlatform.BlueprintDetail.isUnchangedInStepsAndScope(in:)`: the stricter check before a write or a deploy.
  The same Blueprint, the same steps and the same scope, both compared in full, and the same `updated` time when
  both copies have one. The scope is always compared, so a deploy can’t go to a scope the user didn’t confirm;
  fields such as the deployment state, which change without an edit, don’t count. `isUnchanged(in:)` stays as
  it is.
- `JamfPlatform.Blueprints.startDeployment(id:check:)`: runs `check` on the Blueprint it reads just before the
  deploy. Whatever stops it before the deploy request is sent is thrown as
  `JamfPlatform.Blueprints.DeploymentNotStarted`, with the error inside (`underlying`) and where it stopped
  (`stage`: `.read` when reading the Blueprint failed or was canceled, `.check` when `check` threw): nothing was
  sent, so nothing started. Any other error is the deploy request’s own, thrown as it is: unless it is a 4xx
  answer, the deployment may have started. The deployment is then watched with `watchDeployment` as before.
  `startDeployment(id:)` is unchanged and still throws the read’s own error.
- `JamfPlatform.APIError.divisionLocked`, the sentence for a Blueprint assigned to a division (the same text as the
  standard hint after a 409 `DIVISION_PATCH_NOT_ALLOWED`), for an app to show when
  `BlueprintDetail.isDivisionLocked` before any request; and `divisionLockMessage`, that sentence for such an
  error, nil for any other.

### Moving an app to 1.4.0
- Remove the click before the first key press: Serial Number Reader’s title-bar click in
  `DemoSmokeUITests.didLaunch()` and `LiveUITests.didLaunch()`, and AppSettings2Blueprint’s in
  `DemoSmokeUITests.didLaunch()`. JTKit clicks first. A `didLaunch()` that only made that click can go. Until
  then the app’s own click does no harm: it lands elsewhere in the title bar, so the two don’t make a
  double-click.
- Jamf Deployer: remove the `print` before `super.record(issue)` in `DeployerUITestCase.record(_:)` (and the
  override, which does nothing else); JTKit prints the failure first. With that, its release-check scheme can take
  `systemAttachmentLifetime = "keepNever"` as 1.3.2’s notes ask.
- AppSettings2Blueprint (and the other Blueprint apps): `BlueprintWriter.isUnchanged(loaded:latest:)` can become
  `loaded.isUnchangedInStepsAndScope(in: latest)` (stricter: a scope changed by someone else now also counts as a
  change), and `DeployModel.isUnchanged(confirmed:latest:)` the same call, which already compares the scope.
  `DeployModel` can deploy with `startDeployment(id:check:)` instead of reading the Blueprint and taking its last
  start itself: throw its own "changed" error from `check`; catch `DeploymentNotStarted` as "nothing was sent"
  (its `.check` stage with the app’s error shows the changed Blueprint, a `CancellationError` inside is "you
  stopped waiting"); and keep "may or may not have started" for any other error that `wasNotWritten` doesn’t
  rule out. `JamfWriteModel.divisionText` can be `JamfPlatform.APIError.divisionLocked`.

## 1.3.3 (2026-11-02)
A patch release for the release checks: a live check can upload an Intune app package. Code written for 1.3.2
compiles unchanged.

### Added
- Live checks (`JTKitLiveCheck`), rule 9: the guarded network allows uploads (PUT) to Azure Storage only at the exact
  address (host and path) Graph handed out in a content file of an app the run created
  (`…/mobileApps/{id}/…/contentVersions/{v}/files/{f}`, `azureStorageUri`). Every other Azure Storage request is
  refused, and so is any upload for a read-only or production tenant or while writes are off. An upload counts as
  a change to that app in `writes.jsonl`.

## 1.3.2 (2026-11-02)
A patch release: a command stopped during a wait keeps what it sent. Code written for 1.3.1 compiles unchanged,
unless it switches over `MDMCommand.SkipReason` (none of the eight apps does): add `.stopped`.

### Fixed
- Jamf Pro, Jamf School and Intune commands sent one request at a time: when a wait before a retry is stopped
  (`RequestWaits.cancelAll()`) or the task is canceled, `send` returns what it already sent, marks the other devices
  `.skipped(.stopped)` (“not sent, stopped.”) and throws no `CancellationError`. Before, the whole result was thrown
  away and an app could report devices that had received the command as failed.

- `JamfWebLink`: a Jamf Pro address keeps its path (an on-premises server under `/jamf`), without a trailing `/api`;
  before, the link went to the origin only and such a server answered 404.

- `JTKitUITestCase`: a live UI test (`launchesLive`) attaches no failure screenshot and prints no element dump: it
  shows a real tenant. An app also sets `systemAttachmentLifetime = "keepNever"` on its release-check scheme’s test
  action so XCTest keeps no automatic screenshots.

### Added
- `MDMCommand.SkipReason.stopped`; `MDMCommand.Result.stopped` and `wasStopped`.
- Live checks: the launch file marks the connections whose role lists test devices for the run
  (`receivesCommands`, after `READ_ONLY_ROLES`), and `LiveLaunch.receivesCommands(_:)` tells an app under the
  switch, so it can let a device command through those connections only. The gateway still decides every command.
- The Action entry of a stopped command reads “<Command> stopped: n sent, m not sent”, names each device not sent
  to, and is a warning, not a failure.

### Moving an app to 1.3.2
- Show a stopped result as such (`wasStopped`): its `sent` devices received the command, never report them failed.

## 1.3.1 (2026-11-02)
A patch release for the release checks: live UI tests can use an app’s own saved connections. Code written for
1.3.0 compiles unchanged.

### Changed
- The live gateway takes credentials handed over by a test process (`LiveGatewayClient.provide(_:)`, the gateway’s
  `provide` command, with its token): for roles of the run only, only the release check’s item names (client ID
  and secret, username and password, Network ID and API key, key ID and private key, and the `jamfpro-` ones),
  never in place of a credential the release check read itself or one already handed over. They are kept in
  memory; the launch file is written again so an app launched afterwards gets its connections with their IDs.
- `LiveGatewayClient.testDevices(role:)`: the allow-list’s test devices of a role of the run, for a UI test runner
  that can’t read the allow-list (a sandboxed app’s runner).
- `Scripts/release-check-lib.sh`: `HOST_CREDENTIALS_TEST`, optional. A test in the app’s test host that reads the
  app’s saved connections for the run’s roles and hands them to the gateway, run after the gateway starts for each
  live UI test (also with `--only`), before the app is launched.

### Moving an app to 1.3.1
- Nothing to change. An app whose live UI tests need its own saved connections (Checkpoint keeps one Keychain item
  per connection and its IDs in its settings) sets `HOST_CREDENTIALS_TEST` and hands the items over from its test
  host.

## 1.3.0 (2026-11-02)
A minor release for the release checks: test devices on a production allow-list entry, a hard rule for the Mac the
check runs on, and a quick mode for fixing one test. Code written for 1.2 compiles unchanged.

### Added
- Allow-list version 3. `AllowList.Entry.productionTestDevices`: a production entry that sets it may list
  `testDevices`, and those get non-interruptive commands only (Blank Push with its DDM sync, Update Inventory,
  check-in), never an interruptive one, also with `--include-production`; reads stay GET only and writes stay
  refused. Without it a production entry still takes no test devices. `AllowList.TestDevice.interruptive`: `false`
  means that device never gets an interruptive command, on any entry. A list that uses either key must say
  `"version": 3`; an older JTKit refuses such a list as a whole instead of reading it without them.
- `release-check.sh --only <test>`: a partial run while fixing one test. It reuses the last build of the same source
  (the app’s commit and uncommitted changes, and JTKit’s with `--local-jtkit`; otherwise it builds), skips the
  sign-in step, the unit tests and the demo UI tests, and runs only the named test: a `LIVE_TESTS` entry (in full or
  by its last part, e.g. `tenantA()`) as a live step with the same allow-list, rules, gateway, ledger and cleanup;
  the sign-in test; a smoke test by name; or any `Target/Class/test` selection. Its report is titled "Partial run,
  not a release check", and its result is never plain "passed". Not combined with `--fault` or
  `--stop-before-live`.

### Changed
- No interruptive device command ever goes to the Mac the release check runs on (its serial number, read with
  IOKit, is compared with the command’s devices), whatever the allow-list says and whatever is typed at the serial
  prompt. If the Mac’s serial number can’t be read, no interruptive command is sent at all.

### Moving an app to 1.3.0
- Nothing to change in the app. An app’s release check reads an allow-list of version 3 only once the app is on
  1.3.0; on an older JTKit it stops at the allow-list.
- A role in `READ_ONLY_ROLES` still loses its test devices for that app’s run: remove the role from it only if the
  app should send commands to its devices.

## 1.2.0 (2026-11-01)
A minor release: the in-app Appearance choice is removed, plus two fixes. Code written for 1.1 still compiles; what
is replaced is deprecated.

### Changed
- Settings › General no longer has the Appearance choice (Light / Dark / System): apps follow the Mac’s own setting,
  as Apple’s guidelines advise. A choice saved under "appearance" is ignored, so an app that was set to Light or
  Dark follows the Mac from its first launch on 1.2.0.
- The General tab is shown only when the app passes general settings of its own (`general:`). An app that passes
  only `tabs:` has no General tab: its own tabs come first, Updates stays last. Such an app’s Settings window opens
  on its first tab, and `SettingsTabLink` and the unsaved-changes question work as before.
- `JTKitUITestSupport`’s `checkSettingsTabs(_:)` accepts a list without "General"; when "General" is in it, it must
  still be first, and "Updates" last.

### Fixed
- Settings › Connections: choosing Save in the “Save the changes?” question when closing Settings now closes the
  window after saving. It stayed open before (the window can’t close while the question’s sheet is still on it; it
  now closes as soon as the sheet is gone). Discard Changes closes it the same way.
- Live UI tests of a sandboxed app (`TEST_HOST_CONTAINER`): the live gateway now also writes its launch file and
  token to the run folder’s `live/` (`JTKIT_LIVE_RUNNER_DIR`, mode 700, files 600, removed when the gateway
  stops), where the UI test runner can read them; it can’t read the app’s container. It also keeps a copy of the
  run’s ledger there (`ledger.json`, refreshed before each answer), so a UI test can read which objects the app
  made the same way as for an app that isn’t sandboxed. The app is still launched
  with the folder in its container. Neither file holds a secret: secrets still reach test processes and the app
  only through the gateway, on a request with its token. `LiveGatewayClient(runFolder:gatewayFolder:)` reads them
  from the runner folder; `JTKitUITestCase.liveGateway()` does so by itself. Its `runFolder` is now the folder the
  runner can read (with the ledger copy); the folder the app is launched with is the new `appRunFolder`.

### Deprecated
- `AppAppearance` (its `apply()` does nothing; `saved(in:key:)` only reads what an earlier version saved).
- The `appearanceKey:` parameter of `SettingsWindow` and `SettingsTabs` (ignored) → leave it out.

### Moving an app to 1.2.0
- Remove any mention of Appearance from the app’s own Settings comments, help and docs; if it passed
  `appearanceKey:` or uses `AppAppearance`, remove that (it has no effect now).
- An app without general settings of its own (of the eight: Blueprint Managed Preferences Editor, JamfMigrator,
  Profile2Blueprint, Serial Number Reader) loses its General tab: take "General" out of its smoke test’s
  `checkSettingsTabs([...])` list, and out of anything else that opens Settings › General.
- A UI test that worked around the Settings window staying open after Save in the unsaved-changes question
  (JamfMigrator’s `test10UnsavedProtectedAsks`) can now expect it to close.
- A sandboxed app with live UI tests (JamfMigrator) can list them in `LIVE_TESTS` again; nothing else changes in
  its `Scripts/release-check.sh`.

## 1.1.0 (2026-11-01)
A minor release: additions and fixes. Code written for 1.0 still compiles; what is replaced is deprecated, with its replacement named.

### New
- Connections: `JamfPlatform.Client.testConnection(checks:summary:)` (sign-in, permission checks, “Connected · …”);
  `ConnectionsSettingsTab` takes `deleteRefusal` (− disabled, the reason shown), `deleteTypedName` (Delete only
  once the connection’s name is typed) and `deleteMessages` (the confirmation per connection);
  `Connection.serverOrigin(_:)` and a public `Connection.isWebAddress(_:)`.
- Jamf: `JamfWebLink` (read-only pages of computers, mobile devices, configuration profiles, Blueprints and Jamf
  School devices); `JamfPlatform.Client.platformGroups()` over `pro/v2/groups` (platform IDs, on Jamf Pro direct
  too); `JamfSchool.Device.lastCheckInText`; a public `JamfSchool.moveBatchSize`; the Platform API’s check-in
  device action.
- Apple: `ABM.Client.devices(serials:)` reads several devices with `filter[serialNumber]` in batches of 50,
  following `links.next` as given; where the filter is refused (400), not applied, or leaves out a device Apple
  has, it reads one serial at a time and doesn’t use the filter again for that organization.
- Microsoft: `MicrosoftToken.tenantID`, `EntraToken.tenantID(ofAccessToken:)`, `EntraTenant.isSame` and
  `Graph.TokenProvider.tenantID()`: compare tenants by the sign-in’s tenant ID, not as typed.
- Shared: a public `HTTPClient` for an app’s own services (https only, no token needed);
  `TimestampedBackupStore` with `BackupRetention`; `FileCopies.keepUnreadableCopy(of:)`; `ReleaseVersion` and
  `GitHubReleases.latest(owner:repo:)`, which skip drafts, prereleases and tags that aren’t a version.
- Views: `StatusBadge` styles `colored(_:)`, `success`, `attention`, `failure` and `info` (primary text on a wash
  of the color, stronger under Increase Contrast); `JamfPlatform.BlueprintState.badgeStyle`; `WarningLabel`.
- Retry waits: `RequestWaits` shows every wait before a retry (“Jamf asked to wait 40 s”) and ends them at once;
  the longest wait is 60 s.
- Activity log: Copy Log (masked or not), a larger `ActivityLog(capacity:)`, and `RequestRecorder.recordsBodies`
  for requests whose bodies carry nothing secret.
- Apple private keys can be pasted, or imported from any text file.
- Demo mode: `DemoScenario.rateLimited` and a per-app tooltip (`DemoMode(help:)`, `DemoMode.help`).
- Live checks: allow-list version 2 (`disposable`/`read`, `customer` refused, `testDevices`, `productionReads`;
  version 1 still reads); the launch switch `-JTKitLiveCheck` (`LiveLaunch`) with the `jtkit-live-gateway`
  process, so a live UI test drives the real app against the release check’s tenants; `JTKitUITestSupport`’s
  `launchLive(roles:)`, `waitForNetwork()`, `requireRunObjectsGone()` and `LiveJamfPlatformAPI`;
  `LiveLaunch.appFilesFolder(_:)`; `LiveBlueprintDeployCheck`; the report lists the writes per tenant. Device
  commands go only to listed test devices (at most 3 a run, never on production); interruptive ones are refused
  until a serial prompt exists. The roles’ secrets reach only the gateway, which hands them to test processes on
  a request with its token: none is in a test runner’s or app’s environment.

### Fixed
- A Keychain that can’t be read is reported as such, not as “no secret”; a connection conversion tries again at
  the next launch instead of finishing without the secret.
- Changing a Platform API connection’s region keeps its stored secret usable; the editor says before Save when a
  change of service or sign-in method removes the stored secret.
- Server addresses: one saved without a scheme gets `https://`; `http://` is refused (“Use an https:// address”).
- Settings asks Save / Discard / Cancel before closing, or switching tabs, with unsaved connection edits; a
  connection made with + becomes the one in use on its first Save, and + asks about unsaved edits first.
- An identifier with other characters is “not found”, not an error.
- Jamf Pro older than 11.30.0 gets the `v1` computer paths, decided by the server’s version (asked once, shared
  by requests at the same time); the app’s allow-list decides on its own `v4` request.
- An Environment ID that isn’t a UUID is shown under its field; uppercase is sent lowercased.
- Blueprint deploy: without `lastDeployment` the Blueprint’s own state decides, and a redeploy of a deployed
  Blueprint isn’t reported done before the watch has seen it change.
- A refused Platform device action names `device-actions:execute`; `platformGroups()` names its Jamf Pro privileges.
- The update check falls back to the highest version when GitHub’s latest release tag isn’t a version.
- `TimestampedBackupStore` leaves the permissions of a root folder it didn’t make alone.

### Deprecated
- `ConnectionStore.secret(_:for:)` → `readSecret(_:for:)` (or `requiredSecret(_:for:)`; `copySecret` for conversions).
- `KeychainSecretStore.secret(for:)` → `readSecret(for:)`.

### Moving an app to 1.1.0
- Replace `secret(_:for:)` / `secret(for:)` with `readSecret` (or `requiredSecret`) and show its error: a
  Keychain that can’t be read is no longer an empty secret.
- Give the clients’ recorders a `RequestWaits` (`RequestRecorder(waits:)`) and show `statusText` with a way to
  stop, so retry waits are visible.
- Under the live-check switch (`LiveLaunch.isSwitched`), write the app’s own files (backups, exports, journals,
  reports) to `LiveLaunch.appFilesFolder(_:)`, never their usual place.
- Two app unit tests check 1.0 behavior and change with the move: Profile2Blueprint’s longest retry wait (now
  60 s, was 120 s) and Checkpoint’s message for an `http://` address.
- Release checks need allow-list version 2 and 1.1.0’s `Scripts/release-check-lib.sh`: JTKit 1.0 can’t read a
  version 2 list. An app’s allow-list no longer needs JTKit’s Jamf Pro version probe or the `v1` computer paths.
- If the app switches over `DemoScenario` or `StatusBadge.Style`, add the new cases (none of the eight apps does).

### Other
- `Scripts/check-versions.sh`: run from an app’s folder at the start of a
  conversation. Prints the app’s resolved JTKit version against JTKit’s
  latest tag on GitHub (with the CHANGELOG entries in between) and, for
  information, the number of unreleased commits since the app’s latest
  GitHub release. Reads only; exits 1 only when the JTKit version is behind
  the latest tag, 2 when it couldn’t be checked. Nothing an app ships changes.

## 1.0.0 (2026-10-31)
The first stable release: semantic versioning from here (patch: fixes, minor: additions, major: breaking changes), and no deprecated API. Apps must have cleared every deprecation warning before moving to 1.0.0; all eight have, on 0.13.3.
- Deprecated API removed (26 declarations), each with its replacement:
  `licence` / `licenceName` / `init(…licence:…)` of `Acknowledgement` and
  `AboutCopyright` → `license` / `licenseName` / `init(…license:…)`;
  `Acknowledgement.msalLicence` → `msalLicense`; `JamfTokenProvider`,
  `JamfPlatformError`, `JamfSchoolError`, `EntraTokenProvider`,
  `GraphError`, `IntuneManagedDevice`, `JamfPro.Match` →
  `JamfPlatform.TokenProvider`, `JamfPlatform.APIError`,
  `JamfSchool.APIError`, `Graph.TokenProvider`, `Graph.APIError`,
  `Graph.ManagedDevice`, `DeviceMatch`; `ABM.Client.verify()` and
  `intuneTestConnection()` → `testConnection()`; `HTTPRequest`’s
  `safeToRepeat:` / `notFoundAfterRepeatIsDone:` init and properties →
  `repeating:` (`.safe`, `.safeNotFoundIsDone`); the command senders without
  a confirmation (`send(_:to:pin:)` on Jamf Pro, `send(_:to:)` on Jamf
  School and Intune, `perform(_:intuneDeviceID:)`) →
  `send(_:to:approval:)` / `perform(_:intuneDeviceID:approval:)` with
  `MDMCommand.Confirmation.approve(...)`; `JamfPlatform.Client.ErrorStatus`
  `.returned` → read the thrown `JamfPlatform.APIError`’s status (the
  `errorStatus:` parameter is gone with it); `Ledger.markRemoved` → only a
  delete’s read-back marks an object removed; `LiveCheckRun.legacyPrefixes`
  and `isLegacyTestObject` → gone (the one-time sweep is over).
- “Apple Business”: Apple renamed Apple Business Manager, so every text
  JTKit shows names it “Apple Business” (`ABM.Service.label` and `portal`,
  `Connection.Service.displayName`, the activity log’s service, error,
  refusal and rate-limit texts, the connections editor, demo data); Apple
  School Manager keeps its name. Code names, Codable values and addresses
  are unchanged. Apps whose tests expect “Apple Business Manager” from JTKit
  update those expectations when they move to 1.0.0.
- UI tests: a failing test gets a screenshot of the app’s frontmost window
  (the whole app or the screen when there is none), “Window at failure”,
  attached once and kept only on failure (`.deleteOnSuccess`); the
  labels-only element dump stays. Smoke tests run in demo mode, so it shows
  sample data only.
- Tests use a made-up Jamf School Network ID (999001).

## 0.13.3 (2026-10-31)
A Jamf Pro lookup fix, found in Serial Number Reader’s release check. No app has to change.
- A never-enrolled mobile device (Jamf’s device list leaves out its general
  section) gets its asset tag back. Since 0.13.0 the lookup completes such a
  record from `v2/mobile-devices/{id}` (never `…/detail`, which carries the
  unlock token), and on a real Jamf Pro that answer has the name but no
  asset tag. When it has none, the lookup now reads the asset tag from the
  Classic API’s General section,
  `proclassic/mobiledevices/id/{id}/subset/General` (only that subset, never
  the whole record or its Security subset; same “Read Mobile Devices”
  privilege). If that read fails, the record is kept with its name and
  without an asset tag, as before. For one device and for many at once.
- Demo mode matches a real Jamf Pro: `v2/mobile-devices/{id}` has no asset
  tag, and a mobile device’s Classic General subset is answered (404 for a
  computer or unknown ID, 403 in the `missingPermission` scenario).

## 0.13.2 (2026-10-31)
A release-check fix, found while moving JamfMigrator to 0.13.1. Nothing an app ships changes, and no app has to change.
- `Scripts/release-check-lib.sh`: since 0.13.0 the “one release check per
  Mac” lock was a `zsystem flock` held by the script’s own shell. While a
  zsh script holds such a lock, its EXIT trap reads every `$(…)` as having
  succeeded, and the cleanup, the “after” fingerprint and the report run
  there. So a setting that isn’t there read as “there, empty” (JamfMigrator:
  “saved connections changed”), and a failed cleanup test could have read
  as passed. The lock is now held by a small helper process (`lockf`), which
  ends within a second of the check (also after kill -9). Release checks
  run on 0.13.0 and 0.13.1 should be run again.

## 0.13.1 (2026-10-31)
Fixes in the release check, found while moving Jamf Deployer to 0.13.0. Nothing an app ships changes, and no app has to change.
- `JTKitLiveCheck`: the read-back before a test changes or deletes an
  object copied the write’s `Content-Length` header into its GET, and Jamf
  Pro refuses such a GET with HTTP 400, so the write was refused. Every
  read-back now carries the sign-in but nothing of the write’s body (no
  body, `Content-Type`, `Content-Length` or `Transfer-Encoding`).
- `Scripts/release-check-lib.sh`: an app that leaves `FINGERPRINT_DEFAULTS`
  (or `FINGERPRINT_PATHS`, `KEYCHAIN_PREFIXES`) unset got one empty entry,
  and the fingerprint read an empty setting name, whose answer can change
  during a run (“saved connections changed”). Empty entries are skipped.
- The report names JTKit by its own `JTKit.version` and commit, e.g.
  “0.13.1 (abc1234)”, instead of the nearest git tag, which a package
  checkout may not have (0.13.0 showed as “0.12.6-4-g5be67d9”).

## 0.13.0 (2026-10-30)
The step 12 review: safer live checks and release check, security and correctness fixes, a tidier public API, and consistent text. Apps don’t have to change to build: every renamed or replaced call still works, marked deprecated, and the next round of app updates clears those warnings.
- Release check and live checks:
  - Deleting a Jamf device group through the fallback now picks the right
    kind (mobile device or computer) from the group’s device type, reads the
    object back and requires the ledger’s name before deleting, and goes
    through the safety rules and the ledger like every other request.
  - A test step counts as passed only when it really ran at least one test
    with none skipped (read from the result bundle first, then the log,
    including Xcode 27’s per-test lines); live and cleanup steps also need
    their own line in the results. A live test or the cleanup is never retried after a crash, so
    nothing is written twice. Under the release check, a missing setting in a
    UI test fails instead of skipping.
  - Jamf writes are checked for scope like Graph writes: never all
    computers, all mobile devices or all users, and only groups this run
    made. The ledger reads an object back before it trusts its name, and the
    sweep only touches a short list of object types.
  - Earlier runs’ ledgers are picked up for every app, sandboxed or not; a
    left-over object that can’t be adopted fails stage 1. A create that
    answers without an ID, or a ledger that can’t be saved, fails the run.
  - UI smoke tests launch in demo mode by default and check the demo and
    sandbox launch settings before acting. The release-check lock can’t be
    taken by two runs at once, the allow-list can’t be redirected by an
    environment setting, credentials are read only when a stage needs them,
    and a failed UI test logs labels only and clears the clipboard only after
    a paste.
  - The one-time sweep of older test prefixes is removed: an app’s
    `LEGACY_PREFIXES` is ignored.
- Security and correctness:
  - Updates: only a download from the app’s own GitHub releases is
    accepted, redirects are checked on every hop, and the saved file gets
    macOS’s quarantine mark, so Gatekeeper checks what you install. A sandbox
    launch never checks for updates.
  - Settings › Connections: Test Connection and Load Environments ask for
    the secret again when the address, service or sign-in method differs
    from the saved connection, so a saved secret never goes to a mistyped
    server. Changing the service or sign-in method clears the old secret.
  - Logs and bug reports hide more: any key that looks like a secret
    (`clientSecret`, `apiKey`, `privateKey`, `accessToken`…), unredacted
    response headers in errors, and Jamf Pro device names in the masked
    export. More secret calls are never recorded (FileVault lists, LAPS
    history, Activation Lock bypass codes).
  - Demo mode is enforced where it matters: a demo connection’s requests
    never leave the demo network, and choosing a saved connection or “All”
    in the toolbar picker or the Connection menu goes through the app’s
    “discard unsaved changes?” question (Cancel changes nothing). The demo
    Jamf Pro’s group list splits `deviceType` (COMPUTER, MOBILE) and
    `groupType` (SMART, STATIC), as the Platform API does.
  - Jamf: a lookup of a never-enrolled mobile device no longer reads the
    call that carries its unlock token; every JTKit call treats an error
    answer as an error; Blueprint “unchanged” checks compare IDs and content;
    a batch lookup falls back to one request per serial only when it must.
  - An Intune device ID with `?`, `#` or `/` is refused before anything is
    sent; Keychain read failures are told apart from “no secret”; a failed
    save puts the Keychain back; requests waiting for a turn can be
    canceled; Apple’s sign-in counts toward its 18-a-minute budget (the
    sign-in and 17 requests fill the minute); and several smaller leaks
    and edge cases are fixed.
- Public API (before 1.0.0):
  - Removed what no app uses (old privileges and error codes, unused
    initializers, demo and test helpers), and made about 50 JTKit-only
    symbols internal.
  - New: `TestRun` (`isUnitTestHost`, `isSandboxLaunch`, `AttemptLog`, a
    refusing session) replaces the copies in Checkpoint, Intune Deployer,
    Serial Number Reader and JamfMigrator.
  - Deprecated, still working, for the apps’ next update:
    `JamfTokenProvider` → `JamfPlatform.TokenProvider`, `JamfPlatformError` →
    `JamfPlatform.APIError`, `EntraTokenProvider` → `Graph.TokenProvider`,
    `GraphError` → `Graph.APIError`, `IntuneManagedDevice` →
    `Graph.ManagedDevice`, `JamfSchoolError` → `JamfSchool.APIError`,
    `JamfPro.Match` → `DeviceMatch`; `verify()` and `intuneTestConnection()`
    → `testConnection()`; sending a command without an approval from
    `MDMCommand.Confirmation.approve(...)`; `HTTPRequest`’s `safeToRepeat`
    and `notFoundAfterRepeatIsDone` → `repeating:`; `ErrorStatus.returned`
    (use `.thrown` and the error’s status); `Ledger.markRemoved`,
    `LiveCheckRun.legacyPrefixes` and `isLegacyTestObject`;
    `Acknowledgement.licence`, `licenceName` and `msalLicence`, and
    `AboutCopyright.licence` → the American `license`, `licenseName` and
    `msalLicense`.
  - Safer by design: irreversible commands need a confirmation’s approval,
    a Graph POST can’t be marked safe to repeat, rules and allow-list
    entries can’t be changed after they’re made, and a live request prints
    only its method, host and path.
- Text:
  - American spelling and contractions with a curly apostrophe (doesn’t,
    can’t) in every message, comment and document; macOS title case for
    labels (Host Override, Jamf Pro Web Address, Protect Client ID, Protect
    Client Secret, Read Device Groups, Unnamed Connection); “server URL”,
    “username”, “MDM server”, “Private key” for the Apple sign-in and “Apple
    Business Manager” in full, also as the activity log’s service name.
  - One sentence per condition: “Enter a 6-digit PIN.”, the Entra wording
    for a client ID that isn’t a UUID, “Network error: …”, “Sign-in failed:
    HTTP 401 Unauthorized” (also Apple’s), “Unexpected response from
    <service>: …”, the `ApplePrivateKey` wording for an Apple key that
    can’t be used, one sentence for an Environment ID that isn’t a UUID,
    per-device lines as lowercase fragments after “SERIAL: ”, and Apple’s
    limit stated once.
  - Clearer messages: “GitHub answered with HTTP 404.”, “Installed: 1.2.”
    in the update window, its own message for a key file that can’t be read,
    its own message (not Apple’s) when checking on an Apple write fails
    (`ABM.ActivityOutcome.watchFailed`), the Keychain’s error code in the
    message when it refuses a secret (`ConnectionStoreError.keychainRefused(status:)`,
    `SecretWriteError`, `SecretStore.writeSecret(_:for:)`), and “1 result” or
    “3 results” instead of “result(s)”.
  - Command confirmations say what will happen, without comparing
    vendors (“The Jamf management framework … will be reinstalled …”), and
    a command the Platform API can’t carry says so by name: “Renew MDM
    Profile doesn’t work over the Platform API. Use a Jamf Pro connection.”
  - Apps’ tests that compare the old sentences word for word are updated in
    the apps’ next update.
  - Comments no longer carry roadmap steps, version tags or who decided
    what; README, ROADMAP and CLAUDE.md match the code.

## 0.12.7 (2026-10-30)
Release check: a check that can't run fails the run, by name; Entra's recycle bin in the live checks. No app has to change.
- `Scripts/release-check-lib.sh`: 0.12.6's "not removed fails the run" check
  never ran: its Python line used a backslash inside an f-string, which the
  Mac's `/usr/bin/python3` (3.9) refuses. (No run's result changed: every
  ledger was empty, and each app's cleanup test checks it too.) Fixed.
- `Scripts/release-check-lib.sh`: any check that can't run fails the run and
  the report names it ("a check couldn't run: …", and its own section):
  a Python block that fails, an unreadable fingerprint file or folder, a
  Keychain that can't be listed, the test host's Keychain names after the
  run, deciding the finished live folders, reading the cleanup's results or
  the ledger, the roles from the allow-list (stops the run), and the report
  itself (a short FAILED report is written instead). Only a file that isn't
  there yet counts as "none"; no Python block catches every error any more.
  A run stopped before its first fingerprint says so instead of "changed".
- JTKit test: every Python block in the template (heredocs and `-c`, each
  call of `$RC_PY` accounted for) compiles with `/usr/bin/python3`; the
  template is valid zsh; the report fails, naming the check, for a ledger it
  can't read, and names an object a read-back still finds.
- `JTKitLiveCheck`: a permanent delete from Entra's recycle bin is read back
  for up to two minutes (`ReadBack.recycleBinAttempts`); still shown, it is
  recorded as not confirmed (an app reports it as a note).
  `LiveCheckRun.adoptDeletedGroupForPurge(role:id:name:)`: the sweep may
  permanently delete a group an earlier run left in the recycle bin, only on
  an Intune tenant the run may write to, only with writes on, and only when
  its name starts with `JTKTEST `.

## 0.12.6 (2026-10-30)
Live checks: a delete counts only once a read-back confirms the object is gone. No app has to change.
- `JTKitLiveCheck`: after every delete the guarded network reads the object
  back (GET on the same address, retried for about a minute: Jamf removes some
  objects in the background) and marks it removed only when the read-back
  finds it gone (404 or 410, or Graph's and Jamf's "not found" in a 400 body).
  The delete's own answer, 200 or 404, never counts; an error answer (422 has
  dependencies, 5xx) isn't read back, the object stays outstanding. The
  client hears the delete's answer after the read-back, so the ledger is
  already up to date. Found on 2026-10-30: jamf-test-a answered 404 to the
  Platform API's delete of a test device group that it still listed (the
  ledger counted it removed; a later sweep found and removed it).
- `JTKitLiveCheck`: a Jamf Platform device group counts as gone only when
  Jamf's group list (`pro/v2/groups`) no longer has it. If it's still listed,
  it's deleted once more through the gateway's Jamf Pro (Classic) API, only
  for a group in this run's ledger, matched by its Platform ID and exact name,
  then read back again.
- `ReadBack`, `DeleteOutcome`, `LiveCheckNetwork.deletes` and
  `deletes(in:)`: every read-back is written to the run's `deletes.jsonl`.
  `LiveCheckRun.notRemoved` and `requireNothingLeft()` (throws, naming every
  object a read-back still finds).
- `Scripts/release-check-lib.sh`: any ledger object not confirmed removed
  fails the run and the report names it; the report counts the confirmed
  deletes and the Jamf Pro fallbacks.

## 0.12.5 (2026-10-30)
Step 11, for Intune Deployer, the first app writing to Intune in a live check. Additions and stricter rules in the live-check tools and the Microsoft sign-in; no app has to change.
- `MicrosoftSignIn.silentToken(for:tenantID:scopes:forceRefresh:)`: a token
  from MSAL's cache (or a silent refresh) only; when MSAL needs its window it
  throws the new `MicrosoftSignInError.interactionRequired` instead of opening
  it. For unattended runs, which stop and say to sign in once in the app.
- `MicrosoftSignIn.account(strictlyFor:identifier:)` and
  `strictlyCachedAccount(in:tenantID:homeTenant:)`: the one cached account of
  exactly this tenant ID, without the "only account" fallback of
  `savedAccount`; a saved identifier counts only when its account is that
  tenant's.
- `JTKitLiveCheck`, Graph writes: assignments (`/assign`, any body with an
  assignment target) only to a group this run created (not one an earlier
  run left) and only with a filter it created; All devices, All users, any
  other group and any other target type are refused. A compliance action
  other than "block" (retire, wipe, lock, notifications) is refused. Graph
  `$batch` is refused by name (its requests can't be checked one by one).
- `JTKitLiveCheck`: a permanent delete from Entra's recycle bin
  (`DELETE …/directory/deletedItems/{id}`) only for a group this run created
  and has already deleted; nothing else there.
- `LiveCheckRun.adoptForSweep`: on a create-and-remove tenant only an object
  with one of the run's legacy prefixes (so only on the first run), never a
  `JTKTEST` one; `isLegacyTestObject(_:)`. `Ledger.item(target:resource:id:)`
  (the ID compared without case).
- `LiveCheckRun.recordHostKeychainNames(services:accessGroups:)`: the
  Keychain item names of these services, and of the access groups ending in
  `accessGroups`, as the app's test host sees them, in the login and the
  data-protection keychain, written as hashes only (`host-keychain.<label>`),
  never a value. MSAL's cache lives in the data-protection keychain in its own
  access group (`com.microsoft.identity.universalstorage`, names like
  `accesstoken-…`, not "Microsoft Credentials"), which `security` can't list.
- `JTKitUITestSupport` `checkActivityLog(alsoAllowedHosts:)`: the selected
  entry may also be on one of those hosts (before, only `*.demo.invalid`):
  demo mode's Intune server answers inside the app under Microsoft's own
  hosts.
- `Scripts/release-check-lib.sh`: `HOST_KEYCHAIN_TEST="<selection>"` runs that
  test after the build and after cleanup (also without stage 4); the two
  must be equal or the report fails, and it shows the count and a hash. An
  earlier run's ledger may hold a legacy object its sweep adopted.

## 0.12.4 (2026-10-30)
Step 11, for Checkpoint, the first app reading Apple Business and Apple School Manager in a live check. Additions and stricter rules in the live-check tools, and a lookup fix; no app has to change.
- `JamfPro` `mobileDevices(serials:)` (many serials at once): a record that
  never enrolled (device type "Unknown") now has its name, asset tag and
  other general values, read once more by ID as `mobileDevice(serial:)` does
  since 0.12.3. A detail that can't be read leaves the record found without
  them. Found by Checkpoint's live check, which showed such a record without
  a name.
- `ABM.Client.firstDevices(limit:)`: the first devices of an organization in
  one request (no further page), for a small sample where
  `organizationSnapshot` would read the whole organization.
- `JTKitLiveCheck`: every request to an Apple organization, sign-in
  included, waits until fewer than 9 were sent in the last minute (Apple
  allows about 18), and once 40 were sent in a run the next is refused
  (`AppleRequestBudget`). The count is shared by the run's test processes in
  its `apple-requests.jsonl` (role and time only); `LiveCheckRun.appleRequestCounts`
  and the report show it per role.
- `JTKitLiveCheck`: device secrets are refused on every tenant, for every
  app: the FileVault key, Recovery Lock password, lock PIN and local admin
  password (Jamf Pro rotates one once viewed), and Graph's FileVault key,
  BitLocker keys and Windows LAPS. The LAPS settings and account list stay
  readable.
- `JTKitLiveCheck`: device commands named that were refused only because they
  named no test object: Jamf Pro blank push, Renew MDM Profile and DDM sync,
  Jamf School's refresh, restart, wipe and unenroll, and any change to an
  Intune managed device (its actions and Delete Record). Also on a device
  record the run created.
- `Scripts/release-check-lib.sh`: `READ_ONLY_ROLES=(…)` keeps roles read only
  for one app's run, whatever the allow-list grants (stricter only, never
  looser); `LiveCheckRun.readOnlyRoles`, `AllowList.readingOnly(_:)`. The
  report names them and lists the Apple requests per role.
- `AllowList.Entry.hosts` is public, so an app's tests can match a saved
  connection to its role.

## 0.12.3 (2026-10-29)
Step 11, for Serial Number Reader, the first app with read-only tenants and a device record. Additions and fixes in the live-check tools and one lookup fix; no app has to change.
- `JamfPlatform.Client.mobileDevice(serial:)` and `mobileDevice(udid:)`: a
  record that never enrolled (device type "Unknown") now has its name, asset
  tag and other general values. Jamf's device list leaves out its whole
  general section, so the lookup reads that one record by ID once more
  (`v2/mobile-devices/{id}/detail`). Found by Serial Number Reader's live
  check on Jamf Pro 11.33; enrolled records are read once, as before.
- `JTKitLiveCheck`: erase, unmanage and remove-MDM-profile (`…/erase`,
  `…/unmanage`, `…/remove-mdm-profile`) and Jamf Platform device actions
  (`device-actions/…`) are refused like every other device command, also on a
  device record the run created itself. Before, they counted as a change to a
  ledger object and were let through.
- Refused requests are kept for the whole run: the guarded network appends
  each one to the run's `refusals.jsonl` the moment it happens. Before, each
  test process overwrote `refusals.json` with its own when it recorded a step,
  so the report could miss refusals from earlier tests (or from a test that
  recorded none). `LiveCheckRun.runRefusals` reads them all; the report shows
  the count. A `LiveCheckNetwork` an app makes itself passes `refusalsFile:` to
  join in.
- `Scripts/release-check-lib.sh`: an app's production roles take part only
  with `--include-production`; otherwise they are left out (named in the log)
  and their Keychain items aren't read. `APP_FAULTS=(…)` adds an app's own
  `--fault` cases. `SMOKE_FILE` is in the header comment.
- The report no longer says "cleanup failed" when the cleanup test removed
  every test object and then failed on a check of its own (an app's last
  "nothing attempted under tests" step): the cleanup line says everything was
  removed and names that check, and so does the result when nothing else failed.

## 0.12.2 (2026-10-28)
Step 11, for Profile2Blueprint, the first sandboxed app. An addition; no app has to change.
- `Scripts/release-check-lib.sh`: `TEST_HOST_CONTAINER="<bundle ID>"` for an
  app whose test host runs in the App Sandbox and so can't reach the
  allow-list or the run folder. The live folder (a copy of the allow-list, the
  ledger and the results) is then a folder of the run's inside the app's
  container, readable by you only (checked), copied back to the run folder
  for the report. At the end the allow-list copy must be unchanged, or the run
  fails. A folder an earlier run left (a crash, or a cleanup that didn't
  finish) is read at the start: its outstanding objects join this run's
  ledger (only `JTKTEST` names; anything else stops the run), and the folder
  is deleted only once this run has removed them.
- One release check per Mac at a time, for every app: a lock in `state/`
  beside the allow-list (the running check's process). A second check stops
  before it reads a credential or reaches a tenant; a lock whose process has
  ended (a killed run) is taken over. Closes the step 12 item about two checks
  on one tenant removing each other's `JTKTEST` objects.
- Stage 3 fails when the smoke-test file is missing or has no tests (it
  passed with none before).
- A live-check test for Classic macOS configuration profiles and computer
  groups through the Platform gateway (creates need the prefix in the first
  `<name>`; scope changes and deletes need the ledger).

## 0.12.1 (2026-10-28)
Step 11, for AppSettings2Blueprint. An addition; no app has to change.
- `Scripts/release-check-lib.sh`: `FINGERPRINT_DEFAULTS=("<domain> <key>" …)`
  fingerprints single UserDefaults values (a hash of each, never the value),
  for apps whose saved connections share a preferences file with window
  frames and other state macOS changes while the UI smoke tests run.
- `JTKitUITestSupport`: `checkConnectionsEditor(service:fill:)` also finds an
  unlabelled name field (by the new connection's name), and `fill` lets an app
  fill in made-up values its editor needs before Save is enabled.

## 0.12.0 (2026-10-27)
Step 11, for Jamf Deployer: autonomous testing and the release check. Additions; no app has to change.
- `JTKitUITestSupport` (new product, UI test targets only): `JTKitUITestCase`
  with Jamf Deployer's general helpers (launching the Debug build, `field`,
  `any`, `anyContaining`, `element(identifier:)`, `dialogButton`, `tap`,
  `type`, `paste`, `scrollIntoView`, `waitUntilGone`, `openSidebar`,
  `saveInChosenFolder`, `goToFolder`, `relaunch`, a folder per test, the
  failure dump plus a screenshot) and the shared demo checks
  `launchInDemo(scenario:)`, `checkAbout()`, `checkSettingsTabs(_:)`,
  `checkConnectionsEditor(service:)`, `checkConnectionsEditorOpens()`,
  `checkActivityLog()` and `checkDemoTitles()`. Its launch arguments are
  checked against `DemoMode`'s by a test.
- `JTKitLiveCheck` (new product, apps' unit test targets only, never
  shipped): the allow-list (`AllowList`, a private file outside every git work
  tree), `LiveCheckPolicy` (deny by default; read-only tenants GET only plus
  sign-in and sign-out; Apple activities never; creates only with the run's
  `JTKTEST` prefix; changes and deletes only of objects in the run's ledger;
  device commands never; the Graph token's tenant checked; every tenant read
  only until stage 4), `Ledger` (on disk after every change),
  `LiveCheckNetwork` (a session for the app's `RequestRecorder` that decides
  each request before it's sent and never follows a redirect) and
  `LiveCheckRun` (the run's settings, credentials, engine check, sweep,
  report lines, and the `--fault` points that test the check itself).
- `Scripts/release-check-lib.sh` and `release-check-setup.sh`: the
  five-stage release check each app's `Scripts/release-check.sh` loads (build
  and sign in, unit tests, UI smoke tests in demo mode, live checks with
  cleanup on every exit, a report with the before-and-after fingerprint of
  the app's connections and Keychain item names); `--local-jtkit`,
  `--tenants`, `--include-production`, `--stop-before-live`, `--fault`.
- Demo mode: a window whose title is set after JTKit has seen it (the
  Settings window names its tab) gets "— Demo" back straight away.

## 0.11.7 (2026-10-27)
Step 10, for Jamf Deployer. Additions; no app has to change.
- The Platform demo server answers the gateway's `/pro/…` (Jamf Pro API) and
  `/proclassic/…` (Classic API) from a Jamf Pro object store of its own
  (`DemoJamfPlatformServer(jamfPro:)`, `jamfPro`; "Contoso (Demo)" gets
  `DemoJamfProObjects.contosoPlatform()`: Contoso's objects with Automated
  Device Enrollment, Apps and Books and Self Service branding set up). An
  app's own `route(_:to:)` still comes first.
- Setup pages in `DemoJamfProObjects`, as Jamf answers them: volume purchasing
  locations (list; create keeps no token and reads back Apple's details),
  macOS Self Service branding (list, create), the Jamf Pro server address,
  App Catalog titles, the v1 computer and mobile device group lists, the ADE
  public key and token upload (makes an instance; the token isn't kept), and
  the Jamf Protect link (read, register; the password isn't kept).
- `DemoJamfProObjects.add(_:at:)`: an app's own sample objects at a Jamf Pro
  API list path.

## 0.11.6 (2026-10-27)
Step 10, for JamfMigrator. Additions; no app has to change.
- `DemoJamfProObjects`: a general Jamf Pro object store behind a demo Jamf Pro
  server (`DemoJamfProServer(objects:)`), for every type JamfMigrator copies, on
  both APIs. Classic: JSON or XML lists, XML details, create with `…/id/0`
  answering the new ID, `PUT` merged into the stored object (an icon-only PUT
  keeps the rest), `DELETE`, accounts groups by `groupid`, 409 "Duplicate
  name" and 404 as Jamf's HTML pages, written passwords read back as
  `password_sha256`. Jamf Pro API: paged lists, create answering `id` and
  `href`, `PUT`, merge-patch `PATCH`, `DELETE`, duplicate names refused, the
  settings pages (passwords never read back), the version. Jamf's special
  cases: PreStage version locks (409 `OPTIMISTIC_LOCK_FAILED`), profile UUID
  and nested IDs, no admin or Recovery Lock password; patch titles created by
  subscribing through Classic and patched with merge-patch only (415
  otherwise); patch policies created under their title; icon upload and
  download; ADE instances; `/api/v2/groups`.
- Two demo tenants, `Connection.demoJamfProSource` ("Contoso Source (Demo)",
  a golden master with objects of every type that refer to each other) and
  `Connection.demoJamfProDestination` ("Contoso Destination (Demo)", a fresh
  tenant with Jamf's built-ins, one identical object, a few that differ and one
  only there), direct Jamf Pro on `*.demo.invalid`, in `demoConnections`;
  their servers are `DemoMode.jamfProSourceServer` and
  `jamfProDestinationServer`. The `missingPermission` scenario refuses the
  destination's webhooks and single sign-on with 403.
- "Contoso Jamf Pro (Demo)" is unchanged.

## 0.11.5 (2026-10-27)
Step 10, for Intune Deployer. Additions; no app has to change.
- `DemoIntuneServer` holds a general Graph store for "Contoso Intune (Demo)":
  the Intune lists Intune Deployer uses (Settings Catalog, configurations,
  compliance, shell scripts, custom attributes, filters, apps), groups, `me`,
  the organization with its MDM authority, APNs certificate and ADE token, and
  the Settings Catalog. Lists with paging (`@odata.nextLink`), `$filter`
  (`eq`), `$select` and `$expand`; create, PATCH, PUT, DELETE, `/assign`,
  `scheduleActionsForRules`. Graph's own behaviour is kept: beta-only lists
  refuse v1.0, script lists leave out `scriptContent`, a policy's settings
  are their own list, compliance rules only with `$expand`. Checkpoint's
  `managedDevices` is unchanged.
- App uploads: content versions and files whose states move on when read
  (nothing waits), commit, `renewUpload`, publishing; the content goes to a
  fake storage host, `DemoIntuneServer.storageHost` (`*.demo.invalid`), on
  the same demo network. A commit without the uploaded blocks fails, as
  Graph's does; the encryption key in the commit isn't kept.
- `DemoMode.microsoftSignIn()` (`DemoMicrosoftSignIn`): in place of MSAL's
  interactive sign-in, a fixed token the demo tenant accepts
  (`DemoIntuneServer.delegatedToken`), its account
  (`demo.sample@contoso.example`) and the demo network's session.
- `DemoIntuneServer.add(_:to:)`, `objects(at:)`, `add(definitions:)`
  (`DemoSettingDefinition`), `uploadedBytes`, `storeRequestCount`.
- `-JTKitDemoScenario missingPermission` now also refuses every write to the
  demo tenant with Graph's real 403 (Intune's "Forbidden" naming the scope;
  Entra's `Authorization_RequestDenied` for groups); reads still work.
- `Connection.isDemo` is also true for a tenant ID or client ID in the fake
  range, so an exported demo tenant imported under a new ID is still refused
  by `ConnectionStore`.

## 0.11.4 (2026-10-27)
Step 10, for Serial Number Reader. Additions; no app has to change.
- `DemoWorld` device 42: `ZZDEMOP42RX`, Contoso's iPhone 16 (asset tag
  CT-1042), sent by Apple Business Manager to "Contoso Jamf Pro" and in the
  demo Jamf Pro, so an app can show an iPhone Jamf Pro knows. Devices 1–41
  are unchanged; Contoso now has 31 devices (an app that counts them, e.g.
  Checkpoint's demo test, sees 42 in all).
- `ConnectionRole.active(selection:demo:)`: the single-connection role can
  offer demo connections (`DemoConnectionChoice`), as `ConnectionRole(…, demo:)` does.

## 0.11.3 (2026-10-27)
Step 10, for Profile2Blueprint. Additions; no app has to change.
- `DemoJamfPlatformServer.add(groups:)`: an app adds its own sample device
  groups after Contoso's (one with an ID already there replaces it), e.g. a
  second group with the same name.
- `DemoJamfPlatformServer.route(_:to:)`: requests under a path the app
  names (e.g. `proclassic`) go to the app's own `DemoServer`, on the same
  demo network, so an app's requests there run through JTKit's real client
  like the rest. Sign-in stays the Platform server's; the longest path wins.

## 0.11.2 (2026-10-27)
Step 10, for Blueprint Managed Preferences Editor. Additions; no app has to change.
- `DemoJamfPlatformServer.add(_:)`: an app adds its own sample Blueprints to
  the demo server (`demo.jamfPlatformServer`), stored the way the service
  stores them, so an unchanged payload comes back byte for byte after a patch.
- The demo switch can ask first: set `DemoMode.asksBeforeSwitching` (e.g.
  "has unsaved edits") and add `confirmsDemoModeSwitch(_:)` to the window;
  `DemoModeToggle` then waits for "Turn on/off Demo Mode and discard unsaved
  changes?" (`requestSwitch(to:)`, `pendingSwitch`, `confirmSwitch()`,
  `cancelSwitch()`). `DemoModeToggle(demo:whenAsking:)` brings the window
  with the question forward from the Connection menu.
- `ConnectionPickerLabel.demo(_:)`: the picker names the demo connection,
  e.g. "Contoso (Demo)", as Checkpoint's does.

## 0.11.1 (2026-10-27)
Step 10, second part: demo mode for Checkpoint. Additions; no app has to change.
- `DemoWorld`: one shared set of 41 sample devices, the same in Apple
  Business and School Manager, Jamf Pro, Jamf School and Intune: Contoso
  (Apple Business Manager, Jamf Pro and Intune) and Contoso Academy (Apple
  School Manager, Jamf School), with the gaps a real fleet has, each checked
  by a test: three iPhones missing from Intune, expired AppleCare, an
  unassigned iPad, a Mac released by Apple but still in Jamf Pro, a Mac not
  heard from in months, a Mac in no Apple organization.
- Demo servers on the same private network, each run by JTKit's real
  clients in its tests:
  - `DemoJamfProServer`: API client sign-in, version, inventory by serial
    (batched filters), ADE instances with Apple's server IDs, PreStages and
    their scope, sites, departments, buildings, Classic groups, DDM status,
    commands, asset tag and site, unmanage, delete; FileVault, Recovery Lock,
    PIN and LAPS read back obviously fake values.
  - `DemoJamfSchoolServer`: fleet, groups, locations, ADE placeholders,
    commands, asset tag, move, trash; errors in the body as the service does.
  - `DemoIntuneServer`: Entra sign-in and Graph `managedDevices` (paging,
    actions, delete), answered on Microsoft's addresses inside the app.
  - `DemoAppleSignInServer` and `DemoAppleBusinessServer`: Apple's signed
    sign-in, checked against the public key; devices, organization read, MDM
    servers, AppleCare, Activation Lock, assigned server, audit events, and
    the writes as activities (in progress, then completed).
- `DemoMode.source(for:)`: what a client needs for a demo connection
  (`Connection.demoConnections`: Contoso and Contoso Academy in Apple
  Business and School Manager, Contoso Jamf Pro, Contoso Intune, Contoso
  Academy on Jamf School); nil for any other connection. Apple's sign-in key
  is made for each launch and kept in memory only, never saved.
- `DemoConnectionChoice` and `ConnectionRole(…, demo:)`: while demo mode is
  on, a role's picker and the Connection menu list its demo connections and
  "All" above the saved ones, the picker reads e.g. "Contoso (Demo)" with a
  test tube, no saved connection is checked, and choosing one leaves demo
  mode. Session only, never saved.
- `ABM.rateLimit(for:)` and `ABM.Client(…, rateLimit:)`: Apple's limit is off
  for a demo organization only, decided by the connection, never by the demo
  switch; every real organization keeps it (the default).
- `DemoScenario.missingPermission`: Jamf Pro, Jamf School, Intune and Apple
  refuse device reads and commands with 403.

## 0.11.0 (2026-10-27)
Step 10, first part: demo mode, for AppSettings2Blueprint. Additions, and one
safeguard for every app.
- `DemoMode` (`Demo/`): the shared "Demo Mode" switch, saved under the app's
  key. Launch arguments for UI tests: `-JTKitDemo YES` (on for this run, not
  saved), `-JTKitSandbox YES` (in-memory connections and secrets via
  `sandboxDefaults()` and `SandboxSecretStore`, no public lookups),
  `-JTKitDemoScenario jamfSchool`. `scratchDirectory`: a temporary folder per
  launch for what an app saves in demo mode. `jamfPlatform()` gives a
  `DemoSource` (connection, secret, session) in place of a saved connection.
- "— Demo" is added to every window's title while demo mode is on.
- `DemoNetwork`: a private session that answers every request inside the
  app; a host without a demo server fails, so nothing reaches the network.
- `DemoJamfPlatformServer` (from Profile2Blueprint's `DemoBlueprintServer`):
  sign-in, device groups, environments, Blueprints (paged list with search
  and sort, detail, create, merge-patch, deploy, report) with the behaviour
  seen live: no steps without a scope (400 NotBlank `scopeId`), division
  lock (409), Out of Date after a change, deployments that finish over a few
  reads, configuration-profile payloads stored as the service stores them.
- `DemoSamples`: Contoso's device groups and six Blueprints; IDs only in the
  reserved fake range, invented identifiers, checked by a test.
- `DemoModeToggle`, `ConnectionPickerLabel.demo`, and a note above Settings ›
  Connections ("These are your real connections") when the app passes its
  `DemoMode` into the environment.
- `DemoSecretStore` (never writes), `InMemoryConnectionStorage`.
- **Every app:** `ConnectionStore` refuses to save a demo connection (an ID in
  the fake range or an address on `.demo.invalid`) or to read or write its
  secret (`Connection.isDemo`).

## 0.10.0 (2026-10-26)
Step 9: Apple Business Manager and Apple School Manager, for Checkpoint (the
only app that uses them). Additions, and three safeguards for every app.
- `ABM` (`ABM/`): the two services (`ABM.Service`: address, sign-in scope,
  Release in Business only, the names in messages), serial numbers checked
  before they go into an address or a query (letters and digits; lowercase
  made uppercase).
- `ABM.TokenProvider`: the private-key sign-in (OAuth client credentials with
  an ES256-signed client assertion, 20 minutes, a new one each sign-in), the
  key read at each sign-in and kept nowhere, renewal 60 s before expiry, one
  shared sign-in, the EC-labelled PKCS#8 key from Apple School Manager. A
  refused sign-in shows only Apple's `error` and `error_description`.
- `ABM.Client` on `HTTPClient`: device, AppleCare coverage, Activation Lock
  (Apple's documented server error is no answer), assigned server, servers,
  the organization snapshot, built-in management devices and details, audit
  events. Lists follow `links.next` only on Apple's own address; an answer
  without `data` is an error, and so is reaching 1,000 pages. In a snapshot,
  a server whose list can't be read is skipped with a warning and the devices
  that may be on it get an unknown assignment (`Snapshot.unknownAssignments`).
- `ABM.Error`: the shared format (status line, `CODE: title — detail`,
  Apple's Error ID, the app's hints, then the standard ones).
- Typed, tolerant records: `OrgDevice`, `AppleCareCoverage`, `ActivationLock`,
  `MDMServer`, `ManagedDevice`, `ManagedDeviceDetail`, `AuditEvent`,
  `Snapshot`.
- The six writes (`ABM.ActivityType`, `ABM.Activity`) beside `MDMCommand`,
  with its `Confirmation`: every dialog names the organization; Release,
  Assign with Migration Deadline and Update Migration Deadline ask for the
  number from two devices; Release and Cancel Migration are red; Update
  Migration Deadline warns when the deadline is earlier. Checked before
  sending (Release in School, a missing server or deadline, more than 90
  days). Never repeated after a server error or a dropped connection, only
  after a 429. `watch`/`perform` follow Apple's job for up to 2 minutes and
  read its outcome (`ActivityOutcome`) from Apple's documented values.
- `HTTPClient`: `rateLimit` (at most N requests in a rolling window, every
  attempt counted; waits logged, Cancel stops them), `RetryRules.fixedWaits`
  and `everyNetworkErrorIsADrop` (`RetryRules.appleBusiness`: 5, 15, 45 s),
  `HTTPRequest.serverErrorIsAnAnswer`.
- `MDMCommand.Confirmation` gains `asksNumber`; Action entries can carry a
  warning (`isWarning`).
- **Every app:** the token a client sent is taken out of an error answer, the
  error message and the log wherever it appears (`RequestRecorder.send`'s
  `knownSecrets`, `Redaction.removing`); free text loses PEM private keys
  (also cut short) and signed tokens (JWTs, recognised only by their `eyJ`
  start); Apple's signed download address (`downloadUrl`, `Signature=`) is
  hidden; Apple's sign-in is a sensitive call (only method, path, status and
  duration recorded). Found by Checkpoint's tests: a sign-in error repeating
  the signed request, or an API error repeating the token, reached the log,
  the bug-report export and the message.

## 0.9.1 (2026-10-26)
Step 8 for Checkpoint: Intune devices and commands. Additions; one label change.
- `IntuneManagedDevice` (`Intune/IntuneDevices.swift`): a typed, tolerant
  device record (only `id` required) with Checkpoint's 13 fields and its
  derived values: kind (Macs and Windows are computers), ADE, still managed,
  iPhone/iPad, compliance in words, the admin center link. Dates stay as
  Graph writes them.
- `Graph.Client.intuneDevices()` and `intuneDevicesBySerial()`: the whole
  tenant with those fields, 1,000 per page, the answers recorded in the
  activity log (`list`/`listRaw` gain `recordsBodies`). By serial: any case,
  the first record wins, devices without a serial left out.
  `intuneTestConnection()` reads one device ID.
- `MDMCommand`: Intune is a product (`.intune`). Intune's own texts; its own
  names for two commands, "Sync Device" and "Retire Device" (`title(on:)`;
  confirmations use it). Which commands reach which Intune devices, each
  command's Graph request (`intuneRequest(deviceID:)`) and permission
  (`intunePermission`): PrivilegedOperations.All for every device action,
  ReadWrite.All for the new `deleteRecord` (Intune only). Wipe, Retire and
  Delete Record can't be undone: the connection is named and, from two
  devices, the number typed. No PIN on Intune.
- `Graph.Client.send(_:to:)` and `perform(_:intuneDeviceID:)`: one request per
  device; never repeated after a server error or a dropped connection, only
  after a 429; Delete Record is repeated (a 404 then means done). A refusal
  names the command's permission.
- **Changed:** Graph requests show "Intune" in the activity log's Source
  column, not "Graph" (ROADMAP step 8, "Activity log"). Intune Deployer
  shows it too once it builds against 0.9.1.

## 0.9.0 (2026-10-26)
Step 8 for Intune Deployer: Microsoft Graph and Microsoft's sign-in.
Additions, plus a new optional product. The Intune device list and commands
follow with Checkpoint (0.9.1).
- `Graph.Client` (`Intune/`) on JTKit's `HTTPClient`, so the shared retry
  rules apply (4 attempts, waits at most 120 s, `Retry-After` also as a
  date, a 401 gets a new token and one more try). v1.0 and beta addresses,
  queries such as `$select` and `$filter` sent as written, a new
  `client-request-id` with every request, at most 4 requests at a time.
  Updates (PATCH, PUT) are safe to repeat, and so are deletes, where a 404
  after a repeat counts as already gone; creates never are, `/assign` only
  when the app says so. Activity log: category "Graph", service "Intune".
- Paging: `@odata.nextLink` is followed only to `https://graph.microsoft.com`
  (anything else is refused before the token goes there); an answer without
  `value` is an error; reaching 1,000 pages is an error.
- `GraphError`: the Jamf errors' format (status line, `code: message`,
  Request ID and date, the app's hints, the standard hints). A 403 names the
  missing permission from `Graph.Permission`'s table and who grants it
  (delegated: accept at sign-in or admin consent; application: API
  permissions and admin consent). The Request ID stays visible in the
  bug-report export.
- `EntraTokenProvider`: an app registration's client secret (client
  credentials, `.default` scope, Microsoft's public cloud). Renews 60 s
  before expiry, one shared sign-in, the secret read at each sign-in, forget
  token, redirects only to HTTPS on the same host. Refused sign-ins show
  Microsoft's error code and Trace ID, with hints for a wrong or expired
  secret, an unknown app and an unknown tenant. `Graph.Client(connection:…)`
  builds both from an Intune connection.
- Never recorded, in every app: an app upload's `commit` (the app's
  encryption key), FileVault and BitLocker recovery keys, LAPS passwords.
- `HTTPClient`: `maxConcurrent` (a request keeps its turn while it waits to
  be retried); `HTTPRequest.encodedQuery` (refused if not correctly encoded)
  and `notFoundAfterRepeatIsDone`.
- New product `JTKitMSAL`, the only one depending on MSAL (pinned exactly to
  2.16.0, the newest release on 2026-10-26): `MicrosoftSignIn`, one per
  client ID. Silent token first, then Microsoft's sign-in window; one window
  at a time, shared by requests for the same permissions, while a request
  for other permissions waits for it to close and then asks again (decided
  by Jordy); after an expired sign-in the window is for the saved account;
  the saved account found again at launch; sign-out; forced refresh.
  `MicrosoftTokenSource` hands its tokens to `Graph.Client`.
  `Acknowledgement.msal` is the notice for the pinned version. Apps without
  JTKitMSAL ship nothing of MSAL, but resolve it (it is in `Package.resolved`).

## 0.8.5 (2026-10-26)
Step 7 for Jamf Deployer: the privileges its preflight and Day 0 calls
need. Additions only.
- `JamfPro.Privilege`: Read JSS URL, Create Device Enrollment Program
  Instances, Read and Create Volume Purchasing Locations, Read and Create
  Self Service Branding Configuration, Read Jamf Protect Settings, Read Jamf
  Protect Deployments and Update Jamf Protect Settings. Each is on Jamf Pro
  11.33.1's privilege list and in its API description for the call Jamf
  Deployer makes (checked by the existing privilege test). Jamf Pro has no
  privilege for App Installers, so those calls name none.

## 0.8.4 (2026-10-26)
The privilege table checked against Jamf Pro's own privilege list. One
correction every app sending Update Inventory gets, and two names removed.
- **Fixed: Update Inventory names "Send Inventory Requests to Mobile
  Devices"**, the privilege Jamf Pro has; "Update Inventory for Mobile
  Devices" doesn't exist, so a refused Update Inventory pointed to a
  privilege nobody could add. `sendInventoryRequestsToMobileDevices` is new;
  `updateInventoryForMobileDevices` is deprecated and now holds the correct
  name.
- **Removed:** `updateLocalAdminPassword` ("Update Local Admin Password") and
  `sendComputerRemoteCommand` ("Send Computer Remote Command"). Neither is a
  Jamf Pro privilege and no app used them (decided by Jordy; removed rather
  than deprecated).
- The privilege test also checks every name in the table (apart from the
  deprecated ones) against the 525 privileges Jamf Pro 11.33.1 offers for an
  API role (`Fixtures/jamf-pro-11.33.1-privilege-names.json`, names only,
  read from a test instance). Every other name, JamfMigrator's Classic-only
  ones included, is on it.

## 0.8.3 (2026-10-26)
Step 7 for JamfMigrator: the privileges its objects need, the "what to
grant" sentence, several privileges on a paged list, and requests recorded
without contents. Additions, plus one fix every app on 0.8.1 or later gets.
- **Fix: a password in a Classic API error page could show in the error
  message** (apps on 0.8.1 or later). Since 0.8.1 an HTML or XML error page
  reads as its message, but the tags were taken out before secrets were
  hidden, so `<password>…</password>` no longer marked the value as one. The
  page is now redacted first, then read. Found by JamfMigrator's own
  redaction test.
- `JamfPro.Privilege`: Read, Create, Update and Delete for every object
  JamfMigrator copies (sites, categories, buildings, departments, network
  segments, extension attributes, scripts, packages, distribution points,
  LDAP servers, accounts, users and user groups, directory bindings, software
  update servers, smart and static groups, advanced searches, configuration
  profiles, Mac and mobile device applications, eBooks, classes, restricted
  and licensed software, printers, Dock items, policies, patch titles and
  policies, enrollment customizations, PreStages, webhooks) and Read and
  Update for its settings (check-in, inventory collection, SMTP server, Self
  Service, re-enrollment, LAPS settings, onboarding, SSO). Those on the Jamf
  Pro API match Jamf Pro 11.33.1's description; the Classic-only ones are
  listed as explained exceptions in the privilege test. Added: Read Patch
  External Source and View License Serial Numbers; `viewLicenseSerial`
  ("View License Serial") is deprecated for the latter.
- `JamfPlatform.PermissionCheck.hint(for:on:signIn:)`: one sentence naming
  what to grant for several missing checks: the permissions in Jamf Account,
  or on a Jamf Pro server the privileges, on the API role for an API client
  and on the user account for a username and password.
- `allPages`, `page` and `json` take `privileges:` for a list that needs
  several; a refusal names them all. The one-privilege forms are unchanged.
- `HTTPRequest.withholdsContents` (and `RequestRecorder.send(withholdsContents:)`):
  the app marks a request to be recorded like JTKit's built-in sensitive
  calls, only method, path, status and duration, also when it fails.
  JamfMigrator uses it for licensed software, whose writes carry licence
  serial numbers.

## 0.8.2 (2026-10-26)
Step 7 for Checkpoint, part two: its remaining Jamf Pro calls, the secret
rules, copying a secret, and the privilege table checked against Jamf Pro's
own API description. Additions, plus three corrections every app gets.
- PreStages (list, scope, add, remove with the version lock), Automated
  Device Enrollment (Apple's server IDs, serial → token), compliance (feature
  switch, per device, recorded), the DDM status report (`ddmStatusItems`,
  recorded) and Jamf Pro's flattened declaration text
  (`JamfPro.flattenedDeclarations`), one declaration (`declaration(id:kind:)`,
  never recorded), sites, site moves (safe to repeat, decided by Jordy),
  department and building names (more than ten pages is an error, never a
  list cut short).
- The four secrets: `fileVaultKey`, `recoveryLockPassword`, `deviceLockPIN`,
  `localAdminAccounts`, `localAdminPassword`, `localAdminRotationTime`.
  Never recorded with contents. **A failed read carries only the status and
  JTKit's hints, never the server's text** (`JamfPlatformError.withoutServerText`,
  decided by Jordy): Checkpoint's tests showed a failed read's Action entry
  could carry the secret in the server's words.
- `JamfPro.Secret`: each secret's title, privilege and Action entry text;
  only the LAPS password `rotatesWhenViewed`, with the question to ask first.
- `SecretPasteboard.copy`: a secret on the clipboard is marked concealed
  (`org.nspasteboard.ConcealedType`), kept on this Mac (not Universal
  Clipboard), and cleared after 60 seconds if the clipboard still holds it.
- Privileges checked against Jamf Pro 11.33.1's API description (a saved
  extract of its `x-required-privileges` in the tests). Corrected:
  **Blank Push** needs "View MDM command information in Jamf Pro API" (there
  is no "Send Blank Push"; `sendBlankPush` is deprecated); **MDM commands**
  (`v2/mdm/commands`) now name both that privilege and the command's own;
  the **LAPS rotation setting** names "Read User-Initiated Enrollment", as the
  description does. Added: Read Computer and Read Mobile Device PreStage
  Enrollments. DDM status and declarations name Read Computers or Read
  Mobile Devices, by device.
- `JamfPlatformError.privileges`: a request can name several; the hint lists
  them ("one of these privileges: …"). `privilege` still reads and sets the first.

## 0.8.1 (2026-10-26)
Step 7 for Checkpoint: the MDM command list, the Platform API device calls
deferred from step 6, the Classic API basics, and Jamf School's commands,
Move to Trash and moving location. Additions, plus three changes every app
gets: more calls never recorded with their contents, Classic error pages
read as their message, and a trailing slash allowed in a request path.
- `MDMCommand`: one list of the commands (Lock and Wipe Computer, Lock,
  Wipe, Restart and Shut Down Device, Clear Passcode, Update Inventory,
  Blank Push, Renew MDM Profile, Redeploy Jamf Framework, Remove MDM
  Profile), each with its title, consequence (per product), whether it can
  be undone, its PIN, whether it works over the Platform API, the kinds of
  device it reaches and its Jamf Pro privilege.
- `MDMCommand.plan(for:on:)`: which devices receive a command before it is
  sent, and why the others don't (wrong kind of device, no management ID, no
  UDID), with the sentence the confirmation shows ("5 selected, 3 will
  receive the command; 2 have no management ID.").
- `MDMCommand.Confirmation`, the rules decided by Jordy: something that can't
  be undone (wipe, Remove MDM Profile, deleting a record) always names the
  connection, also for one device; from two devices the number has to be
  typed; a PIN is typed twice. Another action can name its connection
  without being irreversible (Jamf School's Move to Trash). `problem(…)` says
  what is still missing.
- Sending to Jamf Pro (`JamfPlatform.Client.send(_:to:pin:)`), directly or
  through the Platform API, as Checkpoint routed it; results per device
  (sent, failed with the message, not processed, skipped with the reason).
  Never repeated after a server error, only after a 429. A refusal names the
  command's privilege. `deleteComputer(id:)` (v4) and `deleteMobileDevice(id:)`
  (Classic API).
- `ActivityLog.recordCommand`: one Action entry per command, counting the
  devices it reached and naming every other one with the reason; failed when
  a device failed, a warning when devices were only skipped.
- Never recorded with contents, in every app: `v2/mdm/commands` (PIN, unlock
  token), the mobile device erase, and the Classic computer and mobile device
  commands (they can carry a passcode).
- Platform API devices: `device(serial:)` (refused, `DeviceMismatch`, when no
  returned serial matches exactly), `declarations(deviceID:)` with their
  reasons and Blueprint ID, `restart(deviceID:)` and `shutDown(deviceID:)`
  (a 422 is `DeviceActionRefused`). Refused on a direct Jamf Pro server.
- `JamfClassic`: paths (`…/id/{id}`, create on `/id/0`), the new `<id>`, the
  message of an HTML or XML error page, list unwrapping, and groups and their
  members (asked for as JSON). `JamfPlatformError` shows a Classic error
  page's message instead of its markup, in every app.
- Jamf School: commands (`refresh`, `restart` with `clearPasscode=false`,
  `wipe` with `clearActivationLock=false`, `unenroll`), Move to Trash
  (`DELETE devices/{udid}/`) and moving location (JSON, twenty per request,
  per-device outcome). `recordsDeviceAnswers` records the device list and
  details also when they succeed (Checkpoint's lookups).
- Privileges added: View MDM command information in Jamf Pro API, Unmanage
  Mobile Devices, Send Command to Renew MDM Profile, Send Computer Remote
  Command to Install Package.
- `RequestPath` allows one trailing slash (Jamf School's Move to Trash).

## 0.8.0 (2026-10-26)
Step 7 for Serial Number Reader: Jamf Pro lookups, Jamf School and Action
entries. Additions, plus two changes to wording every app shows. The MDM
command list, the Platform device calls and the Classic API basics follow
with Checkpoint.
- `JamfPro`: device lookups on `JamfPlatform.Client` (direct or through the
  gateway): a computer (`v4/computers-inventory`) or mobile device
  (`v2/mobile-devices/detail`) by serial or UDID, as a `Match` (none, one,
  several). Only a record whose serial or UDID is the one asked for counts
  (ignoring case). Serials and UDIDs with other characters than letters,
  digits and hyphens are refused before sending (`validatedIdentifier`,
  error kind `.invalidIdentifier`).
- Batches: `computers(serials:)` and `mobileDevices(serials:)`, 50 quoted
  serials per `=in=` filter, 4 requests at a time, one by one when Jamf Pro
  refuses the filter (HTTP 400); failures per serial.
- Typed, tolerant records `JamfPro.Computer` and `JamfPro.MobileDevice`:
  every section and field optional; a value of an unexpected type reads as
  nil instead of failing the lookup. v4 names (`lastCheckIn`), with v1's
  `lastContactTime` still read. "-1" department, building and site IDs are nil.
- A lookup can record its successful answer (`recording: .results`), trimmed
  to the record's ID and the sections asked for; the default stays "errors only".
- Asset tags: `setAssetTag(_:computerID:)` (`v4/computers-inventory-detail`)
  and `setAssetTag(_:mobileDeviceID:)` (`v2/mobile-devices`), safe to repeat.
- `jamfProVersion()` (`v1/jamf-pro-version`).
- `JamfPro.Privilege`: one table of the Jamf Pro privileges the apps need.
  Requests carry theirs (`send(_:privilege:)`, also on `get` and `json`).
- Hints (changed wording): on a Jamf Pro server, a refused request (403)
  names the missing privilege, pointing to Settings › API Roles and Clients
  for an API client and to Settings › User Accounts and Groups for a user
  account. A refused sign-in on a Jamf Pro server mentions no region or Jamf
  Account: "Check the username and password." or "Check the client ID and
  client secret, and that the API client is enabled in Jamf Pro under Settings
  › API Roles and Clients." The Platform API's wording is unchanged.
  `JamfPlatformError` gains `signIn` and `privilege`; the client sets them.
- `JamfSchool.Client` on JTKit's `HTTPClient`: Network ID and API key
  (Basic, shown as "Basic <redacted>"), 429 retried for every request, server
  errors and network drops for reads; failures read from the status, the
  body's `code` and known failure messages (also under HTTP 200). Device by
  serial (a `Match`) or UDID (nil for "DeviceNotFound"), fleet, devices in
  groups, groups, locations, ADE placeholders, asset tag, Test Connection.
  `JamfSchool.Device` reads both shapes of the answer (flags as booleans or
  0/1, the check-in in the instance's time zone). `JamfSchoolError` with
  Checkpoint's explanations and standard hints.
- Action entries: `ActivityLog.recordAction` and `ActivityLogEntry.action`,
  category "Action", with the devices it was about masked in the bug-report
  export.

## 0.7.2 (2026-10-26)
Step 6 for Profile2Blueprint. Additions only.
- `JamfPlatform.PermissionProblem`: Test Connection's message when signing in
  worked but a read permission is missing or couldn't be checked, built from
  `checkPermissions`' results. Moved from AppSettings2Blueprint's
  `ConnectionTestProblem` (also copied in Blueprint Managed Preferences
  Editor), unchanged; those two keep their copies until their next update.

## 0.7.1 (2026-10-26)
Step 6 for JamfMigrator. Additions; nothing an app calls today changes.
- `JamfPlatform.Client` also reaches a Jamf Pro server directly
  (`JamfPlatform.Server.jamfPro`): built from a Jamf Pro `Connection`, or with
  `server: .jamfPro` and `.organization` scope. Gateway-form paths are mapped
  (`pro/…` → `api/…`, `proclassic/…` → `JSSResource/…`); Platform-only paths
  are refused before sending. `server` tells which one a client uses.
- `JamfPlatform.Client`: `headers:` for headers of the app's own on every
  request, and `recorder` for the few requests that don't go through the
  client (e.g. an image on another host).
- The "forbidden" hint depends on where the request went: on a Jamf Pro
  server it says a privilege is missing and points to Settings › API Roles
  and Clients, on the Platform API to Jamf Account. `JamfPlatformError.server`
  carries it; the client sets it. `PermissionCheck.jamfProHint` names the
  privilege and points to the same place; `hint(on:)` picks the right hint.
- JTKit sends "AppName/version" as the User-Agent of every request it makes
  (`JTKit.userAgent`: the bundle name without spaces), unless the request
  sets its own: the request recorder, sign-ins and the update checker.

## 0.7.0 (2026-10-26)
Step 6: the Jamf Platform API, built with AppSettings2Blueprint. Additions,
plus one new option in the shared connection editor. The device, DDM and
device-action calls follow in a later 0.7.x.
- `LosslessJSON` (`Core/`): JSON that keeps key order, duplicate keys and the
  exact text of numbers, with its reader, writer, paths, `isSemanticallyEqual`
  and `aligned(to:)`. Moved from AppSettings2Blueprint's `JSONValue`, renamed
  so it doesn't collide with the copies still in other apps. Reads invalid
  UTF-8 as an error on macOS 14 too.
- Everything else is under `JamfPlatform` (`Jamf/Platform/`), for the same reason:
  - `JamfPlatform.Client`: built from a `Connection` (region gateway or host
    override, `X-Environment-Id` checked as a UUID before anything is sent),
    or with `.legacyTenant` (`X-Tenant-Id`) or `.organization` scope. On
    `HTTPClient`; the app's allow-list stays the app's. Redirects only to
    HTTPS on the same host and port. `errorStatus: .returned` hands an error
    status back instead of throwing (Jamf Deployer's preflight). `hints` adds
    the app's own hints to every error it throws.
  - `JamfPlatformError`: one reader for the gateway's, the benchmarks' and
    the sign-in's error shapes (`JamfPlatform.ErrorBody`), named codes
    (`JamfPlatform.ErrorCode`), one message format (status line,
    `CODE (field): description`, Trace ID, the app's hints, the standard
    hints), a copyable `report`. Messages go through `Redaction`; the Trace
    ID stays visible in the bug-report export.
  - `JamfPlatform.Poller` and `PollingPolicy`: from 2 s growing ×1.5 to 10 s,
    for at most 5 minutes (shorter if an app sets it); Cancel stops at once;
    the app names the errors that mean "not ready yet".
  - `checkPermissions`: reads only, 4 at a time; allowed, missing permission
    (403 only), not found, failed, unreachable; "Add the … permission" hints.
  - `JamfPlatform.Page` and `allPages`: stop on `hasNext`, then `totalCount`,
    then a short page; reaching the page limit is an error.
  - `JamfPlatform.Blueprints`: list (search, sort), detail, create, change
    steps (merge-patch), change scope, deploy, report, delete;
    `startDeployment` and `watchDeployment`, which tells the new deployment
    from the previous one by its start time. Models keep unknown states.
    `BlueprintDetail` holds the exact bytes and the lossless JSON.
  - `deviceGroups(filter:sort:)` and `JamfPlatform.RSQL`; `DeviceGroup` keeps
    unknown device and group types.
  - `JamfPlatform.environments(for:secret:recorder:)`: lists an
    organization's environments; an integration scoped to one environment
    gets `cannotListEnvironments`, which says so and where to find the ID.
- `ConnectionsSettingsTab(environments:)`: a "Load Environments" button below
  the Environment ID, then a picker; typing the ID still works, also when
  the list can't be loaded. Reviewed with the apple-design skill: the
  button's tooltip is short and a failure shows the editor's warning symbol.

## 0.6.4 (2026-10-26)
For Intune Deployer's adoption of step 5. Additions only.
- `Redaction`: an Azure Storage upload address hides its signature (`sig` is
  a secret field, in addresses, forms and text), and GitHub tokens (`ghp_`,
  `gho_`, `ghu_`, `ghs_`, `ghr_`, `github_pat_`) are hidden anywhere in free
  text, also inside a recorded error answer. A codeload address's `?token=`
  was already hidden; now tested. An `Authorization: token …` header keeps
  only the word "token", as every scheme does; now tested.
- `RequestRecorder.download(_:)`: downloads to a temporary file, as
  `URLSession.download` does, and records the request. The file is never
  recorded; an error answer is, as with `send`.
- `RequestRecorder.send(recordsOnlyFailures:)`: adds an entry only when the
  request fails, e.g. for the blocks of an upload the app sums up itself.
- `RequestRecorder.note(duration:)`: a note can carry a duration, e.g. an
  upload's summary.

## 0.6.3 (2026-10-26)
Fix, found while Jamf Deployer adopted step 5 (decided by Jordy: the default
in every app, not an option).
- `JamfTokenProvider`: the sign-in follows a redirect only to HTTPS on the
  same host and port (`RedirectRule.sameHostHTTPSOnly`). Before, it followed
  every redirect, and a 307 or 308 sends the POST again, with the client
  secret, to wherever it points. A username and password sign-in is covered
  too. Requests after the sign-in keep the client's own redirect rule.
- `JTKitTestSupport`: `MockResponse.redirect(_:to:)` answers with a real
  redirect, so a client's redirect rule can be tested. Other responses
  behave as before.

## 0.6.2 (2026-10-26)
For Checkpoint's adoption of step 5. Additions only.
- `Redaction`: Jamf Pro extension attributes (`extensionAttributes`,
  `extension_attributes`) are hidden whole, like the personal blocks: they
  hold whatever an administrator's script reports, so they can hold a secret
  no key list finds.
- `HTTPRequest.recordedJSON` (and `RequestRecorder.send(recordedJSON:)`): an
  app can trim a JSON body before it is redacted and recorded, e.g. to keep
  only the inventory sections it asked for. The answer the app receives is
  unchanged; identifiers are collected from what is recorded. With a filter,
  a body that isn't JSON can't be trimmed, so it isn't recorded at all.

## 0.6.1 (2026-10-26)
Fix, found while Serial Number Reader adopted step 5.
- `IdentifierMasker`: "Export for Bug Report…" now also masks identifiers in
  a recorded address, where they follow a percent escape (a Jamf Pro lookup
  `filter=serialNumber%3D%3D%22ZZTESTMAC001%22` left the serial visible) or
  are themselves encoded (`jane%40corp.example`).
- `RequestRecorder`: a recorded error answer (status 400 and up) also gets the
  free-text cleaning the on-screen message already gets, so a secret inside
  the server's message (`client_secret=…`, `Bearer …`) is hidden in the log
  and its exports too. Before, JSON answers were cleaned by key only.

## 0.6.0 (2026-10-26)
ROADMAP step 5: Jamf sign-in, HTTP basics and the shared activity log, first
adopted by Profile2Blueprint. Additions only; apps that don't use them work as
before (Jamf Deployer and Intune Deployer get the new window look when they
next update).
- `Core/`: `RequestRecorder` sends one request, times it, redacts it and adds
  an entry to the activity log. Request bodies are never recorded, response
  bodies only for errors, unless a request is marked safe (`recordsBodies`).
  Bodies over 256 KB aren't recorded; text is cut at 20,000 characters.
  Sensitive Jamf calls (unlock token, erase, FileVault key, lock PIN, Recovery
  Lock and LAPS passwords) record only method, path, status and duration.
- `Core/`: `HTTPClient` on top of it: bearer token, the app's headers, the
  app's list of allowed requests (paths with `..` or encoded slashes always
  refused), redirect rules, write spacing, Jamf Pro direct path mapping.
  `RetryRules`, the same in every app: at most 4 attempts; 429 for every
  method; server errors and network drops for reads and edits marked safe to
  repeat; `Retry-After` in seconds or as an HTTP date; doubling waits with a
  little randomness; no wait over 120 s; one new sign-in after a 401. Each
  wait is logged and cancelling stops it at once.
- `Jamf/`: `JamfTokenProvider`: API client (Platform API and Jamf Pro) and
  username/password, both token formats, renewed 60 s before expiry, one
  shared sign-in, made from a `Connection` (`Connection.jamfBaseURL`).
- `Core/`: `Redaction` (headers, forms, JSON at any depth, XML elements, free
  text, query parameters, error messages) and `FormEncoding`.
- `Core/`: `IdentifierMasker`: serials, UDIDs, IMEI/MEID/EID, MAC and IP
  addresses, emails, usernames, full names and device names, replaced with
  stable placeholders in the bug-report export.
- `Core/`: `ActivityLogEntry` gains `isWarning`, `service`, `connection`,
  `request` (`ActivityRequestDetails`) and `identifiers`. `ActivityLogWindow`
  (⇧⌘L) with search, Problems Only, a detail pane, Clear, "Export for Bug
  Report…" and "Export Unmasked…" (`ActivityLogExport`, with app and macOS
  versions), also in the menu bar; ⌘C copies an entry. Failed statuses show a
  failure symbol, warnings a warning symbol.
- `AppShell/`: `ConnectionPicker`, `ConnectionMenuItems` and
  `ConnectionCommands` take the app's own items below the connections
  (`extraItems`); the picker takes a `label` shown instead of the connection.
- `Core/`: `KeychainSecretStore.deleteSecrets(withAccountPrefix:)` (also in
  `InMemorySecretStore`).
- `JTKitTestSupport`: `MockServer`, a fake server per session, so tests using
  different servers can run at the same time.

## 0.5.5 (2026-10-25)
From adopting ROADMAP step 4 in Intune Deployer. Additions only; apps that
don't use them work as before.
- `AppShell/`: `ConnectionsSettingsTab(importer:)` adds "Import…" to the +
  menu (`ConnectionImport`): the app reads a connection from a file, e.g. a
  tenant profile exported on another Mac; JTKit shows the open panel, saves
  and selects it. An import never replaces a saved connection with the same
  id: it is refused with a plain message. With an importer, + is always a
  menu, also for one service or with `add:`.

## 0.5.4 (2026-10-25)
From adopting ROADMAP step 4 in Jamf Deployer. Additions only; apps that
don't use them work as before.
- `AppShell/`: `ConnectionsSettingsTab(readOnlyFields:)` shows chosen shared
  fields of a connection as text, e.g. what was fixed when it was made
  (`ConnectionField`: sign-in method, region, server URL, Environment ID,
  client ID, username).
- `AppShell/`: `protectServices:` limits the Jamf Protect add-on to some
  services, e.g. Jamf Platform API connections only.
- `AppShell/`: `delete:` replaces what deleting does, for an app that removes
  more than the record and its secrets (it may take a while and fail with a
  message); `deleteMessage:` gives the confirmation its text. The list is
  read again afterwards.
- `Core/`: after a save, `ConnectionStore` reads the list back from its
  storage, and the editor continues from what was saved. For the built-in
  JSON file and UserDefaults storage nothing changes; an adapter that keeps
  more than the records (Jamf Deployer's) can rely on it.
- `Core/`: `JSONFile.encode` gives the exact bytes `JSONFile.save` writes, to
  check that a file on disk is still in that format before changing it.

## 0.5.3 (2026-10-25)
From adopting ROADMAP step 4 in Checkpoint. Additions only; apps that don't
use them work as before.
- `AppShell/`: "All" for a connection role (`ConnectionRole(…, all:)` with an
  `AllConnectionsChoice`), e.g. Checkpoint's "All Organizations". The picker
  and the Connection menu list it below the role's connections, dimmed until
  there are two or more. The same in every app: "All" lasts for the session
  only and is never saved; the app saves only the single connection chosen,
  so at launch the role falls back to the last one used. Choosing a single
  connection ends "All".
- `AppShell/`: a role can be limited to some services (`services:`), so one
  list can hold connections for different roles (Checkpoint's Apple and
  MDM). `ConnectionPicker(store:role:…, help:)` shows one role's picker.
- `AppShell/`: `ConnectionsSettingsTab(serviceGroups:)` lets a saved
  connection switch service only within its group, and gives the + menu a
  section per group. `signInMethods:` limits the sign-in methods offered for
  a service, e.g. Intune with an app registration only.
- `AppShell/` and `Core/`: the Apple private key is imported from its .pem
  file (`ApplePrivateKey`) and never shown: the editor has an "Import .pem
  File…" / "Replace Private Key…" button and a status line instead of a text
  box. Files that aren't an unencrypted private key are refused with a plain
  message.

## 0.5.2 (2026-10-25)
From adopting ROADMAP step 4 in AppSettings2Blueprint.
- `AppShell/`: the shared connection picker and "Connection" menu, a new
  standard for every app with a connection picker. `ConnectionPicker` is the
  toolbar control, named after the connection in use (an "Add Connection…"
  button while none are saved). `ConnectionCommands` adds the "Connection"
  menu to the menu bar. Both show `ConnectionMenuItems`: the saved
  connections with the one in use checked (a section per role when there are
  several), then "Edit Connections…", which opens Settings › Connections
  (`SettingsWindow(opensTabsByName: true)`).

## 0.5.1 (2026-10-25)
From adopting ROADMAP step 4 in Profile2Blueprint.
- `AppShell/`: `SettingsTabLink` opens the Settings window on a named tab,
  e.g. "Edit Tenants…" opening Connections. Apps turn it on with
  `SettingsWindow(opensTabsByName: true)` once every tab has a name:
  `SettingsTab` is named by its title, `ConnectionsSettingsTab` is
  `SettingsTabName.connections`, other tabs use `settingsTabName(_:)`. Off by
  default, so apps with unnamed tabs keep working as before.
- `AppShell/`: when Test Connection fails, the editor shows "Connection
  failed" with the error's full text below it, selectable for copying: its
  description, failure reason and recovery suggestion. Apps put details such
  as the HTTP status or trace ID in `failureReason`.

## 0.5.0 (2026-10-25)
Keychain and saved connections (ROADMAP step 4, first adopted in JamfMigrator).
- `Core/`: `SecretStore` and `KeychainSecretStore` (from JamfMigrator):
  login-keychain items under the app's own service name, with its
  accessibility and label, and the optional move from the data-protection
  keychain JamfMigrator needs.
- `Core/`: `Connection`, one record for every service (Jamf Platform API,
  Jamf Pro, Jamf School, Intune, Apple Business/School Manager) with sign-in
  methods and an optional Jamf Protect add-on. Apps keep their own record type
  and file format through `ConnectionRecord`.
- `Core/`: `ConnectionStore` with `JSONFileConnectionStorage` and
  `UserDefaultsConnectionStorage`, reading and writing each app's list where
  it already is. Safety rule: an unreadable list is copied aside, reported,
  and never saved over. The first save makes a one-time backup next to the
  original (`<file>.backup`, `<key>.backup`).
- `AppShell/`: `ConnectionsSettingsTab`, the shared Connections tab: a list
  of several services beside an editor with Save and Revert, Test Connection,
  "Use This Connection" or "Use as …" roles, a delete confirmation and an
  unsaved-changes confirmation. Secret fields start empty (stored secrets are
  never shown); the Delete key deletes the selected connection.
- `JTKitTestSupport`: `InMemorySecretStore`. JTKitTestSupport now depends on
  JTKit.

## 0.4.4 (2026-10-25)
- `AppShell/`: `Acknowledgement(licenceName:)` sets the label under which
  a licence folds out in About. Use it for texts that open with a copyright
  line instead of the licence's name (OpenTofu's MPL-2.0, Go's BSD-3-Clause),
  found adopting step 3 in Jamf Deployer. Without it the label is still the
  text's first line.

## 0.4.3 (2026-10-25)
- `AppShell/`: `SettingsTabs { … }` with only tabs works again, as in 0.4.1
  (the General tab then has Appearance alone). 0.4.2 dropped that form and
  broke Serial Number Reader's Settings preview.

## 0.4.2 (2026-10-25)
App shell: General tab with Appearance, wider Settings (ROADMAP step 3, from adopting it in Checkpoint).
- `AppShell/`: `AppAppearance` (System / Light / Dark). The Settings window
  now always opens with a General tab whose first item is the Appearance
  picker; apps pass their own general settings to `SettingsWindow(general:)`
  and they appear below it. JTKit applies the choice to the whole app, at
  launch and as it changes, and saves it under "appearance" (Checkpoint's
  key). Apps that only pass `tabs` get a General tab with Appearance alone.
- `AppShell/`: `SettingsLayout.width` is 680 points instead of 520, the width
  AppSettings2Blueprint and Blueprint Managed Preferences Editor already use,
  with room for a list beside an editor (Checkpoint's Apple and MDM tabs, and
  the connections tab in step 4).

## 0.4.1 (2026-10-25)
App shell consistency (ROADMAP step 3, from adopting it in Serial Number Reader).
- `AppShell/`: `AboutCopyright`. The About window writes the copyright line
  itself, "© 2026 Jordy Thery. Released under the MIT License.", from
  `AboutConfiguration.copyright` (licence defaults to MIT). It no longer reads
  `NSHumanReadableCopyright`; apps that don't pass `copyright` show no line.
- `AppShell/`: `SettingsWindow`, `SettingsTabs` and `SettingsTab`, the shared
  Settings window: tabs in the toolbar, the app's tabs first and Updates always
  last, every tab `SettingsLayout.width` (520 points) wide.

## 0.4.0 (2026-10-25)
App shell (ROADMAP step 3), from AppSettings2Blueprint. JTKit is now macOS 14 only.
- `AppShell/`: `AboutWindow`, the shared About window. It opens only from the
  app menu, is left out of the Window menu, and has only a working close
  button (minimize and zoom are dimmed). It shows the app icon, name,
  "Version x (build)", the copyright line from the app's Info.plist and what
  the app passes in `AboutConfiguration`: author, summary, links, disclaimer
  and acknowledgements.
- `AppShell/`: `Acknowledgement` and `AcknowledgementsView`: each project's
  credit, links and full licence text, folded away under the licence's name.
- `AppShell/`: `AppInfoCommands`: "About [App]", a separator, then
  "Check for Updates…" in the app menu.
- `Updates/`: `UpdateSettingsSection`, the "Check for updates daily" switch for
  Settings. It uses the checker's `automaticCheckKey` and store, so saved
  choices keep working.
- iOS removed: no iOS platform in `Package.swift`, no `#if os(macOS)` guards.

## 0.3.1 (2026-10-25)
- `Core/`: `ActivityLogEntry` takes an optional `failedWithoutStatus` for
  requests that never got a response. Such entries count as failed and show a
  red "—" in the activity log (VoiceOver: "Failed, no response"). Entries
  without a status that aren't marked stay as before: not failed, empty cell.

## 0.3.0 (2026-10-25)
Folds in Jamf Deployer's DeployerKit (ROADMAP step 2). Still macOS 14 / iOS 17.
- `Core/`: `ActivityLog` and `ActivityLogEntry` (capacity now a parameter,
  default 1,000), `ActivityLogView` (macOS), `JSONFile`, `TextExportDocument`.
- `AppShell/`: guided tour (`TourState`, `TourStep`, `.tourAnchor`,
  `.guidedTour`, macOS) and the shared components `StatusBadge`,
  `StatusIndicator`, `DetailHeader`, and `SheetFrame` (macOS).
- Accessibility, without changing the look: Escape skips the tour; VoiceOver
  stays inside the tour card and reads "Step 1 of 8"; with Reduce Motion the
  tour card fades between steps instead of sliding; failed statuses in the
  activity log are spoken as failed; spinners and headers are labelled, and
  DetailHeader's decorative symbol is hidden from VoiceOver.
- `Updates/`: a release is only offered when its download and page are on
  GitHub over HTTPS (from DeployerKit). Otherwise the manual check says so and
  the automatic check stays silent.

## 0.2.0 (2026-10-25)
- `Updates/`: GitHub-release update checker and update sheet, moved from
  AppSettings2Blueprint (the most recent copy). Each app passes an
  `UpdateConfiguration` with its GitHub repository and display name; the
  `UserDefaults` keys default to the names all apps already use, so saved
  preferences keep working. The sheet is macOS-only.
- `JTKitTestSupport`: `MockURLProtocol` and request/response helpers for
  network tests without real network calls.

## 0.1.0 (2026-10-25)
- Initial package scaffold. No shared components yet.
