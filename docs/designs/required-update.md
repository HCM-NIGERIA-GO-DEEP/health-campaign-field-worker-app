# Required update for the in-app updater

* **Author:** amitverma-egov
* **Status:** Final design, 2026-12-18 (draft 6). The first build (draft 5) is commit 76d7b33f4 (section 14). The change of 2026-12-18, the Home lock (D8) and no Cancel in the app (D9), is not built; section 15 gives its build order and tests.
* **Changed on 2026-12-28:** updates come from the DIGIT server, not from GitHub. See [the new design](app-updates.md). It replaces ruling P4 and the rule for a release of another server or tenant (section 6.9, "End"). It also replaces "only a newer release ends a lock": the publisher can now also unlock and stop a release. And it replaces "an older answer is ignored while a confirmed card is shown": a phone now also follows a record that offers an older release. `tools/github_publish.sh` is now `tools/release/filestore_publish.sh`. The rest of this document still holds; file names and line numbers are those of its commit.
* **Base:** branch `smc-mc-base-push-apk-updates`, commit 76d7b33f4.
* **Records (repo root):** briefs `concepts_brief_required_update.md`, `concepts_brief_home_lock.md`, `concepts_brief_lock_no_cancel.md`; review reports `goldfish_review_report.draft5.md` (draft 5), `zoom_out_report.md`, `comprehension_report.md`, `goldfish_review_report.md` (draft 6); draft 5 itself is `docs/designs/required-update.draft5.md`.

How to read this document:

- `lib/…` and `test/…` are under `apps/health_campaign_field_worker_app/`. Paths that start with `packages/` or `tools/` are from the repo root.
- Line numbers are at commit 76d7b33f4. Where a line would go stale, the text names the function or field instead.
- INFERRED marks a statement that was not read in code or measured on a phone. It is there so a reader knows what to check.
- Button names: the text uses "Back to Home", "Stop waiting", "Try again". The app's button widget (`DigitButton`) writes every word with a capital, so on screen they read "Back To Home", "Stop Waiting", "Try Again"; quoted worker texts use the on-screen form.

## 1. Problem

The field-worker app updates itself from a GitHub release. Every update was optional. The worker taps "Update now"; if records are not synced, a popup offers "Update anyway".

Some releases fix a bug in logic, a bug that loses data, or a business rule. For those the owner wants a **required update**: the worker must sync first, cannot work while it runs, and is reminded until the phone is updated.

Some of these releases must also stop new work on the old build. The owner's goal is to stop work started from Home on a build with a known bug until the phone is updated. The goal has two known limits: screens already open are not closed (ruling 11), and builds already in the field cannot be stopped (section 9). The publisher chooses, per release, whether a required release locks Home.

The owner also asked that a required update, once started, has no Cancel in the app: a started update is finished in one sitting, and the worker leaves it only when it cannot go on (connection lost, or no progress). Android's own Cancel on its install screen stays.

Success is judged by the phones below the required build that reach the new build, and, for a release that locks Home, by no new work started from Home on them meanwhile.

The decisions are D1 to D9 in section 3.

## 2. Terms

| Term | Meaning |
| --- | --- |
| Manifest | `manifest.json` on the latest GitHub release. The app reads only this one file. |
| Version code | The build number of an APK (`125` in `2.2.125+125`). It rises with every release. |
| N | The manifest value `requiredBelowVersionCode`. |
| Required | An offered update is required on a phone when N is above the phone's installed version code (`isRequired`, section 6.1). |
| Lock switch | The manifest value `lockHome`. The publisher sets it per release; it is not carried to a later release (section 6.2). If the name changes when building, the script variable `LOCK_HOME`, the script's reader and the tests change with it. |
| Home locked | Worked out each time, never stored: the manifest requires this build, the release is not refused, its lock switch is on, and the update state is not `UpdateIdle` (`homeLock`, section 6.9). |
| `requiredNow` | The card shows a required update, and that release is not refused (section 6.3). The tag and the reminder use it. |
| Card shown | The card is visible (`isVisible`): it is hidden while the state is idle, checking, up to date or installed, and after a failure the worker did not start. The private getter `_shown` is the manifest while the card is shown, else null. While Home is locked the card's own visibility test also shows it (section 6.9); the controller's `isVisible` and `_shown` do not change. |
| Required run | One attempt at a required update, from the tap until it ends (section 6.3). |
| Blocked | A required run is active. The layer covers the app. Not the same as "Home locked". |
| Layer | The full-screen widget `RequiredUpdateLayer`, drawn above the whole app while blocked. |
| Exit | A button on the layer that ends the run: "Back to Home" at once in the waiting phase (and when a run has no phase), or "Stop waiting" after 5 minutes with no progress in every other phase (section 6.4). The layer has no Cancel. For a required update the worker cancels only on Android's install screen. |
| Phase | One value of `RequiredPhase`: one row of the second table in section 6.4. An unqualified "state" means an `UpdateState` of the installer; widget, form and sync state are named as such. |
| Working | The controller's private `_working`: a download, a file check or an install is running (state `UpdateInitializing`, `UpdateDownloading`, `UpdateVerifying` or `UpdateInstalling`, or the saved file is being checked). While it is true, the card's buttons are off and a check answers "busy". |
| Busy | The controller's private `_busy`: a tap is being handled. |
| Saved update | The last update found, kept in the phone's settings store so it survives a restart. `usableSavedUpdate` decides at start whether it may still be offered; `_fromSaved` says the card shows it from that copy. |
| Unsynced records | The number from `SyncBloc.pendingSyncCount(userUuid)`: rows of the sync queue (the "op-log") of the logged-in user, of the record types listed in `getSyncCount` (`lib/data/sync_service_mapper.dart:111-157`), not yet sent, or sent and not yet confirmed by the server. Complaints, user locations and user actions count only until they are sent. |
| Card | The update card on Home (`lib/installer/installer_card.dart`). |
| Controller | `AppUpdateController` (`lib/installer/app_update_controller.dart`), one object for the life of the app process. |
| Refused | The APK of a release was checked on this phone and belongs to another app, signing key, server or tenant (the server's account name for a state), `isRefused`. The card shows the refusal view. |
| Results | "busy", "skipped", "records waiting" and "done" are values of `UpdateOutcome`, which `runAction` and the update checks return. |
| `readyToContinue` | A getter of the controller: the file is verified and `_request` is for that release, so the card may start the install step. |
| Production build | A build whose environment type is not QA, dev or UAT (`envConfig.variables.envType`). |

## 3. Owner's decisions and how each is checked

The decisions are fixed. D8 and D9 were added on 2026-12-18; D1, D2, D4 and D7 were edited to match (section 15 lists the edits). The checks are the author's. The rulings are in section 12.

| # | Decision | Acceptance check |
| --- | --- | --- |
| D1 | Normal updates stay exactly as today. | Every test of a normal update under `test/installer/`, all tests of `packages/digit_installer` and all cases in `tools/test/github_publish_test.sh` pass with no edit to the test body, compared with 76d7b33f4. Tests that end a required run through Cancel change; section 15 names each one. Shared test helpers get the additions sections 6.2 and 7 name. |
| D2 | Before the tap, and after "Back to Home" or "Stop waiting" before the copy, the worker works as usual, unless the release locks Home (D8). | Controller tests: a required update on the card with no tap leaves `blocked` false, also when Home is locked. `blocked` is false right after "Back to Home". |
| D3 | A required update starts only from Home, with zero unsynced records. No "Update anyway". | Controller tests: with a count of 1, or an unknown count, every action that can end in an install returns "records waiting", downloads nothing and installs nothing; `updateAnyway` and `installAnyway` do nothing for a required update. A search shows that only `InstallerCard` calls `runAction` with `update`, `install` or `retry`. |
| D4 | From the tap until Android closes the app to install it, the app is blocked. An exit (D9), Android's Cancel, a failure or a user change ends the block. | Layer widget test: while blocked, a tap on a button under the layer does nothing. Controller tests: each exit of D9 ends the block in the phases where it shows; in the confirm phase a cancel on Android's screen ends it (ruling 5). |
| D5 | Download and install are one tap. | Controller test: tap, the download ends, `readyToContinue` is true while blocked, and the install step calls `install()` once with no second tap. Unit test of the card's gate `mayContinueNow`. |
| D6 | Until the phone is updated, the app reminds the worker. | Controller tests: `requiredNow` is true in every state of a required update except a refused release; `reminderDue` is true for a user, in the states of section 6.7, until `markReminded` for that user. The tag and the popup are checked on the phone (section 10). |
| D7 | The app deletes no data. No change to existing flows, except: Home tiles do not open while Home is locked (D8), and while locked the production Sync tile syncs without waiting for the background service's permission, except while a background sync is running (ruling 10, ruling P9). The stuck-record runbook (ruling P7) may clear storage, which deletes data, as a supervisor's last step. | The D3 tests, and a layer widget test in which a child with its own state keeps that state when `blocked` goes true and back to false. Per-test comparison against 76d7b33f4 with 0 verdicts changed apart from the tests section 15 names. `git diff --name-only 76d7b33f4` lists only files of section 7 and documents, apart from the five local files that are never committed (`lib/pages/login.dart`, `lib/blocs/project/project.dart`, `lib/widgets/stock_balance/stock_balance_card.dart`, `pubspec.yaml`, `pubspec.lock`). |
| D8 | Home lock. When the manifest requires this build and its lock switch is on, Home tiles are greyed out and open nothing, except the Sync tile (ruling P1). The card (with its own "Sync now", ruling P10) and the side menu stay usable. The lock starts as soon as the app reads the release, also after a restart and while offline. It ends when the phone is updated, a newer release has the switch off, the release is refused, or the server answers 404 or "up to date" (ruling P4). Screens already open are not closed (ruling 11). | Unit tests of `isHomeLocked` and `tileLocked` for each input. Controller tests: locked after a restart before the saved file is checked; unlocked by a newer release with the switch off and by a 404 or "up to date" answer; `blocked` false while locked. Widget test of the tile wrapper: a locked tile ignores taps, says why and reads as disabled; Sync stays tappable. Script tests for the switch (section 6.2). |
| D9 | No Cancel in the app. For every required update, lock on or off, the layer has no Cancel. In the waiting phase it shows "Back to Home" at once, which ends the run. In every other phase it shows "Stop waiting" after 5 minutes with no progress, which ends the run. Android's Cancel on its install screen stays. | Layer test: the only buttons are "Back to Home" in waiting (and with no phase), "Stop waiting" when `canStopWaiting`, and "Open install screen" in confirm. Controller tests: `cancelRequiredUpdate()` ends the run only in waiting or with no phase; "Stop waiting" shows after the no-progress time in each phase but waiting, and not while the received bytes rise. |

## 4. Goals and non-goals

**Goals**

1. A release can be marked required for every build below a version code, and the mark survives later normal releases.
2. For a required update: zero unsynced records at the tap and again at the install, on every button that can install.
3. For a required update: the app is blocked while it runs. The worker leaves it only by an exit (D9), by Android's Cancel, or by killing the app.
4. A reminder on Home and a "Required" tag on the card.
5. A release can lock Home until the phone is updated (D8); the publisher chooses it per release.
6. Every phase has an exit: "Back to Home" at once in waiting, "Stop waiting" after 5 minutes with no progress elsewhere. A download that still receives bytes is progress (accepted risk, section 6.4).

**Non-goals**

- Locking the whole app, closing screens already open, or locking side-menu pages. Only Home tiles lock (D8).
- A grace period or an offline exemption for the lock.
- An exit for a download that is slow but still moving.
- A phone notification while the app is closed.
- Telling a server which phones have not updated or are locked.
- Enforcing anything on builds already in the field (section 9).
- Stopping a download. An exit ends the run; a download still running finishes in the background, and nothing installs without a new tap (section 6.3).
- A way round the zero-records rule for a record that can never sync (section 6.6; ruling 2; section 13, item 1).
- A Cancel button in the app, in any phase (D9). A one-tap Cancel in the app while Android's screen waits stays for later (section 13, item 17).
- Translating installer texts. The whole installer is English today.
- Marking an already published release as required or locked (section 9).
- The "All releases" page. No screen opens it today.
- Fixing the native download's handling of a connection that closes part-way (`packages/digit_downloader/android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt:619-633`). It exists today and is a separate change.

## 5. What exists today

### 5.1 Before the first build (commit a449df882)

- `runAction(action, …)` in the controller handles every tap that downloads or installs: internet check, a fresh manifest request (up to 15 s), then `_perform`. "Open install screen", "Cancel install" and "Open settings" do not go through it.
- "Update now" (`UpdateAction.update`) checks the install permission and the unsynced count, then starts the download. The controller keeps a private record of the tap, `_request` (release key, user, agreed count).
- When the file is verified, the **card** starts the install (`UpdateAction.continueUpdate`), but only when Home is the top screen and the app is in the foreground (`routeChainIsCurrent`, the card's `_tryContinue`). It looks once a second while an install waits.
- `_request` is dropped at the start of the install step (top of `runAction`) and on every failure that does not restart by itself (`_afterUpdateFailure`).
- A dropped download restarts by itself up to 3 times. The restart is marked as waiting at once (`_resumePending`); its timer starts only when a connection exists or comes back (`_autoResume`).
- "Install now", and "Try again" after a failed install, reach an install without `_request`. "Resume download", and "Try again" after a failed download, send `update` and set a new `_request`. All of them could reach the "anyway" popup.
- `continueAllowedFor(userId)`: the card asks it before each install step. For any user but the one who tapped, or for no user, it drops `_request` and notifies.
- With unsynced records, the card's popup offers "Update anyway" / "Install anyway".
- The install closes the app. Android shows an "Update installed, tap to reopen" notification when notifications are allowed; otherwise the worker opens the app from its icon.
- `UpdateManifest.mandatory` existed; the card showed a "Required" tag for it in one view only, and the publish script always wrote `false`.
- No app code calls `pauseDownload` or `cancelDownload`. A pause leaves the native download stream open (`packages/digit_downloader/lib/src/engine/native_background_bridge.dart:48-55`), so a later "Resume download" would receive every event twice and "Install now" could wait for ever. This design does not use pause.

### 5.2 At commit 76d7b33f4 (the first build)

- The required update of sections 6.1 to 6.8 is built, with Cancel on the layer in checking, preparing, downloading, waiting and verifying.
- Cancel in the waiting phase ends the run and the automatic restart: `_endRequiredRun` → `_clearRequiredRun` → `_dropRequest` → `_cancelAutoResume` (`app_update_controller.dart:391-409`, `887-890`, `936-943`). The test "while a stopped download waits to restart: it does not restart" (`test/installer/app_update_controller_test.dart:2075`) checks it.
- The "Stop waiting" timer runs only in copying, confirm and installing (`app_update_controller.dart:431-443`). Every installer state restarts it (`_onState`, `:1151`).
- `_working` is true for `UpdateInitializing`, `UpdateDownloading`, `UpdateVerifying` and `UpdateInstalling` (`:300-309`).
- A background check is skipped while a confirmed update is on the card (`_check`, `:567`). "Check for updates" in the side menu (`checkNow`, `:561`) and a restart (the card then comes from the saved copy) fetch anyway. Sync ticks check at most every 10 minutes (`_onSyncTick`, `:543-553`); a check when Home opens has no limit.
- `start()` is reached from the card's `initState`, through `checkForUpdate()` (`installer_card.dart:47`), and from "Check for updates" in the side menu, through `checkNow()` (`installer_card.dart:403`). `_attach` notifies only after `_restoreSaved`, which awaits the file check `_isDownloaded` (`app_update_controller.dart:489-521`).
- `_manifest` is only ever assigned (`:514`, `1049`, `1142`), never cleared. A 404 or "up to date" answer sets `UpdateIdle` and forgets the saved copy but keeps `_manifest` (`:1032-1036`). An "older" answer is ignored while a confirmed card is shown (`:1025`).
- `download()` is called without `await` at `:771`, `:780`, `:848`, `:966` and `:1195`. Inside the package it runs `await for` with no `try` (`packages/digit_installer/lib/src/digit_installer.dart:169-184`), so a stream that throws sends no failure state. The package has `UnknownFailure(error)` (`packages/digit_installer/lib/src/state/update_failure.dart:149`).
- Home builds its tiles in one place: `filteredLabels.map((label) => homeItemsMap[label]!)` (`lib/pages/home.dart:2779`). Tiles come from the server's role actions (`:2747-2755`); the app also adds the summary report for distributors (`:2765-2768`) and two database tiles that only production release builds remove (`:2753-2754`, `:2773-2776`). `HomeItemCard` has no enabled state; with `onPressed: null` it greys only a Material icon, not SVG icons or the label, and tells screen readers nothing (`lib/widgets/home/home_item_card.dart:37-82`).
- On production builds the Sync tile syncs only when the background service's last event had `enablesManualSync == true`; otherwise it shows "Sync in progress" (`lib/pages/home.dart:2383-2400`). The tile reads that event through its own `StreamBuilder` on `FlutterBackgroundService().on('serviceRunning')` (`:2357-2389`); the controller subscribes to the same event (`app_update_controller.dart:484-486`) but keeps no value. The service sends `false` when its sync starts and `true` when it ends (`lib/utils/background_service.dart:173`, `216`, `288`, `338`).
- The side menu holds the profile QR, Home, "View downloaded data" (distributors), "Check for updates" (only when a release host is configured) and Logout (`lib/pages/authenticated.dart:577-670`). Logout needs a connection (`:665-668`). `buildLanguage` (`:766`) has no caller, so there is no language item.

## 6. Design

**Parts.** The manifest (6.1) carries N and the lock switch. The publish script (6.2) writes them. The controller (6.3) decides whether an update is required, runs a required update and works out the lock. The layer (6.4, 6.5) covers the app during a run. The card (6.6, 6.7) starts runs and shows the tag, the reminder and the lock line. The tile wrapper on Home (6.9) applies the lock.

**Flow.** Manifest → controller (`requiredNow`, `blocked`, `requiredPhase`, `homeLock`) → card, layer and Home tiles. The cases of 6.8 include the lock; the lock itself is specified in 6.9. Alternatives are in section 8, risks in section 9.

### 6.1 Manifest and the "required" rule

- Optional key in `UpdateManifest` (`packages/digit_installer/lib/src/models/update_manifest.dart`): `requiredBelowVersionCode`. It is read leniently: `raw is int && raw > 0 ? raw : null`. A wrong type means "not set"; a hard cast would make a wrong type look like "server not reached" and stop every update.
- `toJson` writes it when set. The saved update is this JSON, so the value survives a restart.
- It is not part of the release key (`manifestKey` = version code + checksum).
- One pure function in `lib/installer/update_decisions.dart`:

```dart
/// A required update: the manifest's number is above this phone's build.
/// Unknown on either side means not required.
bool isRequired(UpdateManifest manifest, int? installedVersionCode) {
  final below = manifest.requiredBelowVersionCode;
  return below != null && installedVersionCode != null && installedVersionCode < below;
}
```

- The controller's own build number defaults to 1 when unreadable (`_currentBuild`). The required rule uses the private getter `_buildOrNull` (`int.tryParse(…)` with no default), so an unreadable build number is "not required", not "below every N".
- New builds do not read `mandatory`. The card's header shows the tag from `requiredNow` (section 6.7).
- **The lock switch.** A second optional key, `lockHome`. It is on only for the JSON value `true`; anything else is off. `toJson` writes it only when on, so the saved update keeps it across a restart. It is not part of the release key and is not `mandatory`, which builds in the field read as the tag. A saved update from 76d7b33f4 has no key and reads as off.
- A second pure function in `update_decisions.dart`:

```dart
/// Home is locked: a required release that is not refused, with its lock switch on.
bool isHomeLocked(UpdateManifest manifest, int? installedVersionCode, {required bool refused}) =>
    manifest.lockHome && !refused && isRequired(manifest, installedVersionCode);
```

### 6.2 Publish script

`tools/github_publish.sh` writes the manifest from a template and copies nothing from the live one.

**Requirement (built).**

1. **Read the live values.** Globals with an empty first value beside `RELEASE_ID=""` (the script runs with `set -u`): `LIVE_REQUIRED_BELOW`, `LIVE_VERSION`, `LIVE_VERSION_CODE`, `NEWEST_TAG`, `REQUIRED_BELOW`. In `check_against_live`, only for HTTP 200 and before the "no identity fields" return, the `LIVE_*` values are set from the live manifest: `json_raw requiredBelowVersionCode` (the value as written), `json_string version`, `json_number versionCode`. With no live manifest (`FIRST_RELEASE=yes`) they stay empty, and so does `NEWEST_TAG`.
2. **Stop on a stale live manifest.** GitHub can serve the old `/latest` manifest for a while after a publish. `check_live_is_newest`, called after `check_against_live`, asks GitHub's API for the latest release (`GET $API/repos/$APK_REPO/releases/latest`) when `LIVE_VERSION` is set, and stops on any answer but HTTP 200 ("Could not read GitHub's latest release (HTTP <code>). Nothing was published.") or when its `tag_name` is not `v$LIVE_VERSION` ("The download address serves v… but GitHub's latest release is …. Wait a minute and run again."). The "latest" release is the one the script marks itself (`make_latest`). That the API answer is fresh while the download address is stale is INFERRED; the summary shows both values.
3. **Ask once.** `required_choice ANSWER` is pure: `yes` for `y`, `Y`, `yes`; `no` for empty, `n`, `N`, `no`; `clear` for `clear`; anything else stops. Its caller uses a plain assignment, not `local choice=$(…)`, which would hide the stop. `ask_required` takes `REQUIRED` when it is set and not empty; else, when stdin is a terminal, the reply to "Is this release required for every older build? [y/N]"; else empty. A wrong `REQUIRED` value stops the script before the build.
4. **Work out N (`REQUIRED_BELOW`).** Yes: N = this APK's version code. No: N = `LIVE_REQUIRED_BELOW`, or empty; with `REQUIRED=no` the script stops if the live value is not a build number up to this release's (a hand-edited 0, a leading zero, or a number above this release would otherwise be carried into every later release). Clear: empty; it is the way back from a wrong "yes".
5. **Write.** When `REQUIRED_BELOW` is set, `write_manifest` writes `  "requiredBelowVersionCode": N,` directly after the `"mandatory"` line, and `"mandatory": true`. When it is empty the line is left out and `"mandatory"` is `false`. `"publishedCertSha256"` stays the last key.
6. **Show.** The confirm summary has `Live now` (version and version code, or `none`), `Newest release` (`${NEWEST_TAG:-none}`) and `Required`: "for builds below <code>", "no", or "no (requirement below <live N> removed)".
7. **Read back.** `check_required_written FILE EXPECTED` reads the key from the written file and stops if it differs.

**Lock switch (this change).**

8. **Ask for the lock.** Two new globals with an empty first value: `LIVE_LOCK_HOME`, set in `check_against_live` from the live manifest with `json_raw lockHome`, and `LOCK_HOME_CHOICE`, the yes/no result that `write_manifest`, the read-back and the summary use. `main` checks `lock_choice "${LOCK_HOME:-}"` beside the early check of `REQUIRED`, so a wrong value stops the script before the build. `lock_choice ANSWER` is pure: `yes` for `y`, `Y`, `yes`; `no` for empty, `n`, `N`, `no`; anything else stops. `ask_lock`, called right after `ask_required`:
   - When `REQUIRED_BELOW` is empty there is no question and the lock is off; `LOCK_HOME=yes` then stops the script: "A release can lock Home only when it is required. Nothing was published."
   - When `REQUIRED_BELOW` is set, also when N is carried by `REQUIRED=no`: the answer is `LOCK_HOME` when set and not empty; else, when stdin is a terminal, the reply to "Lock Home on older builds until they update? [y/N]"; else empty, which means no (ruling P8), except that the script stops when the live release locks Home: "The live release locks Home. Set LOCK_HOME=yes or LOCK_HOME=no. Nothing was published." So no unattended run that keeps a requirement removes a lock. `REQUIRED=clear` removes the lock with the requirement.
   - The switch is never read from the live manifest to keep it: each release decides again.
9. **Write and read back.** When the lock is on, `write_manifest` writes `  "lockHome": true,` directly after the `requiredBelowVersionCode` line; when off, the line is left out. The value is read with `json_raw lockHome` and is on only when it prints exactly `true` (`"true"` in quotes is off, as on the phone). `check_lock_written FILE EXPECTED` (EXPECTED `true` or empty), called after `check_required_written`, stops the script if the written value differs.
10. **Show.** The summary gets a `Lock Home` line: "yes (builds below <N> cannot start work from Home until they update)" or "no". When the live release locks Home and this one does not: "no (the live release's lock is removed)".

The publisher never types a number. Pressing Enter keeps an earlier requirement, and never keeps a lock.

**Test helpers** in `tools/test/github_publish_test.sh`: `setup_case` exports `REQUIRED=no` and `LOCK_HOME=no`, so no case waits at a prompt, and writes a fixture `latest.json` with `"tag_name": "v2.2.113"`. `rules_happy` has one rule for the API request, `GET|api.github.com/repos/egov/hcm-releases/releases/latest|200|latest.json`; every case uses this full pattern, because the fake `curl` takes the first rule whose text is in the URL and the short text `releases/latest` is also in the manifest's URL. A lock-line helper is added beside `expect_required`.

### 6.3 The required run

Private fields of the controller. The run is separate from `_request`, because `_request` is dropped when the install starts.

```dart
typedef _RequiredRun = ({String key, String userId});
_RequiredRun? _requiredRun;
bool _installCalled = false;  // install() was called and has not returned
bool _confirmed = false;      // the worker confirmed on Android's screen

int? get _buildOrNull => int.tryParse(_packageInfo?.buildNumber ?? '');
bool get blocked => _requiredRun != null;
bool get requiredNow {
  final shown = _shown;  // null while the card is hidden
  return shown != null && !isRefused && isRequired(shown, _buildOrNull);
}
```

Public members, used by the layer, the card, Home and `lib/app.dart`:

| Member | Use |
| --- | --- |
| `bool get blocked` | The layer and the Back handling follow it. |
| `bool get requiredNow` | The card's tag, its one-button popup and the reminder (sections 6.6, 6.7). |
| `RequiredPhase? get requiredPhase` | The layer's text and buttons (section 6.4). |
| `bool get canStopWaiting` | The layer shows "Stop waiting" (section 6.4). |
| `void cancelRequiredUpdate()` | "Back to Home" on the layer. Ends the run in the waiting phase and when there is no phase; does nothing in every other phase. |
| `void stopWaitingForInstall()` | "Stop waiting" on the layer. |
| `ValueListenable<bool> homeLock` | Home's tile wrapper and the card's lock line (sections 6.7, 6.9). |
| `bool? get lastEnablesManualSync` | The `enablesManualSync` value of the last `serviceRunning` event the controller received (null before the first). The card's "Sync now" reads it (section 6.9). |
| `void endRequiredRunUnlessUser(String? userId)` | Called from `lib/app.dart` when the logged-in user changes. |
| `bool reminderDue(String? userId)`, `void markReminded(String userId)` | The reminder popup (section 6.7). |

**Start.** A run starts in `runAction` when all of these hold: the action is `update`, `install` or `retry`; `isRequired(tap, _buildOrNull)` for the manifest of the tap (`shownAtTap ?? _manifest`); a user id was passed; and the guards pass (the installer exists, and neither `_busy` nor `_working` is set).

- For such a tap, `runAction` checks the guards with no `await`, then sets `_requiredRun` and `_busy` and notifies, and only then awaits `start()`, inside its `try/finally`. Before the first build `await start()` came first; it can still be pending for seconds when Home is rebuilt while the saved file is checked, and a worker could open a form in that time and then be blocked on it. The installer guard cannot fail for a real tap, because the installer is attached before any button shows.
- Every other tap keeps the order of statements it had.
- A guard that fails returns its result ("busy" or "skipped") and starts no run.
- A required tap with no user id starts no run and returns "records waiting" with an unknown count, right after the guards: before the internet check, and without setting `_busy`.

**End.** One function, `_endRequiredRun()`: drops `_request` (this also stops the automatic restart), clears `_requiredRun`, `_installCalled` and `_confirmed`, stops the "Stop waiting" timer, and notifies. It never stops a download. Because `_request` is gone, nothing new installs after a run ends without a new tap; an install already handed to Android (copying, confirm or installing) can still finish. If an install waits on Android's screen when the run ends (`installer.waitingForInstallConfirmation`), it also calls `cancelInstall()`, without waiting for the answer (rule 5).

| Cause | What the worker sees next |
| --- | --- |
| "Back to Home" (waiting phase, or no phase) | Home, locked when the release locks Home. The card shows the failure view and "Try again". |
| A check at the tap refuses: no internet, server not reached, another, older or no release on the server, install permission off, unsynced records, unknown count, or a background check from before the tap that is still working ("busy") | Home, with the message for that cause. For records: the popup of section 6.6. |
| A failure that does not restart by itself, including the fourth drop after 3 restarts | Home. The card shows the failure view and "Try again". |
| The install step cannot confirm the release: no internet, server not reached, another release or none on the server | Home, with the message for that cause. The card shows "Install now", or what the server offers now. |
| The count at install time is not zero, or unknown | Home, popup of section 6.6. |
| The logged-in user is not the user who tapped | The login screen when no one is logged in, else Home. A download goes on. An install that waits on Android's screen is dropped (rule 5). Nothing new installs without a new tap; an install the worker already confirmed can still finish. |
| Android reports an install failure, or the worker cancels on Android's screen | Home. The card shows "Update cancelled" or the failure view, with "Try again". |
| "Stop waiting" before the copy | Home, locked when the release locks Home. If the state is still `UpdateInitializing` or `UpdateVerifying`, the controller sets a failure (section 6.4), so the card shows the failure view and "Try again". In preparing before the first state (phase row 12), the card shows the button it had before the tap. In downloading, the card shows "Downloading"; the native read timeout ends a stalled download into a failure within about 30 s. In checking, the card's buttons stay off until the tap's own await returns (section 6.4). |
| "Stop waiting" from the copy on | Home. The card shows "Installing", or "Install now" with its button off until the install call returns. Android may still finish the install and close the app. |
| Success | Android closes the app. |

Every message in this table is shown by the card, from the value its own `runAction` call returns. The card makes every call, including the install step (section 6.5), so no result needs a new route to the worker.

**Background checks during a run.** A background check that starts during a run cannot end it. `_check` returns "busy" while a tap or the installer works, and "skipped" while an update is on the card; in both cases it sends no request. One case is different: a background check already running at the tap. The card starts one when Home opens, and the tap shares its request. If that check then looks for the file on disk, the tap finds `_working` set and returns "busy"; or the check shows another release. The run ends, nothing installs, and the worker taps again. While Home is locked and no run is active, a background check is not skipped (section 6.9); while a run is active, "busy" and "skipped" stay, so a check cannot end a running update part-way.

**Rule: a run is active only while something moves.** The controller overrides `notifyListeners()`. Before it notifies, it works out the phase (section 6.4). If no phase applies, or the controller's manifest (`_manifest`) is no longer the run's release, it clears the run there, with the steps of `_endRequiredRun()` but no second notification, and then notifies once. `_endRequiredRun()` called from elsewhere clears first and then notifies, so the override finds no run. Three assignments of `_request` do not notify at once; they happen while `_busy` is set, which keeps a phase, and the tap's own end notifies. `_installCalled` notifies by rule 8.

**Rules for a required manifest.** They are in the controller, so no button and no caller can skip them. For a tap, "a required manifest" means `isRequired` for the manifest of the tap. On a path with no tap (the card's install step, an installer state that arrives, `openInstallConfirmation()`), it means `isRequired(_manifest, _buildOrNull)`. For any other manifest the rules do nothing.

1. A download started by `update`, `install` or `retry`, and `install()`, are called only while `blocked`. The check and the call have no `await` between them, and the check comes before `_request` is set. A step that finds its run ended returns "skipped" and does nothing. No new run can start while such a step is pending, because `_busy` is still set and the card's buttons are off.
2. The count must be 0 before a download started by `update`, `install` or `retry`, and again before `install()` (section 6.6). The install step compares the count with 0 itself; it does not use the count an older request agreed to.
3. `continueUpdate` does nothing unless `blocked`. It returns "skipped" after the drop of `_request` at the top of `runAction`, and notifies, so a request left without a run is gone and the card's timer stops asking. (A request can be left without a run: a normal one-tap update of a release that the phone restored from its saved copy can turn required when the file is verified, section 9.) The branch that puts `_request` back when the install may not start yet does so only while `blocked`.
4. `updateAnyway` and `installAnyway` return "skipped" right after the guards, before anything is changed.
5. Android's confirmation wait (`UpdateInstalling(waitingForUser: true)`) with no active run is dropped: the controller calls `cancelInstall()` when that state arrives while no run is active, and `_endRequiredRun()` calls it when a run ends while an install waits. This covers "Stop waiting" and a user change, during the copy and on Android's screen. `cancelInstall()` reports no failure: the package swallows every error of the drop and goes back to the verified file, "Install now" (or to "Update cancelled" when it no longer holds the file) (`packages/digit_installer/lib/src/digit_installer.dart:407-434`, `packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallSessionManager.kt:171-180`). If Android did not drop the session, the app gets no signal.
6. `openInstallConfirmation()` does nothing unless `blocked`, so "Open install screen" on the card cannot reopen Android's screen after a run ended, with records saved since.
7. After an exit or a user change, the action that was running does nothing more. Every step of a required tap checks "is the run still active" (`required && !blocked`) after each `await` (connection look-up, server check, permission, count, the install call) and returns "skipped". A new run cannot start while the old tap is pending, because `_busy` is set until that tap ends. So no "Sync first" popup, no "Permission needed" view and no message of that tap shows after an exit. A run that ends by the action's own finding (no internet, another release, records) returns that finding first, so its message still shows. Two visible differences remain: an exit in the few milliseconds in which a newer release is put on the card can still show the "newer version" message; and a tap that shares the request of a background check which then shows another release returns "skipped" with no message (the card changes; nothing installs).
8. Every `install()` call for a required manifest goes through one private function, `_installRequired`. `install()` is called in four places: `updateAnyway`, the install step (`continueUpdate`), `installAnyway`, and `_installWhenSynced`, which passes `installer.install` as a function to the public `installWhenSynced`. Rule 4 closes `updateAnyway` and `installAnyway`. For a required manifest, the install step calls the wrapper and `_installWhenSynced` passes the wrapper in place of `installer.install`; `installWhenSynced` itself is not changed. The wrapper, in order and with no `await` between: checks `blocked`, sets `_installCalled`, notifies, calls `install()`. It clears `_installCalled` in a `finally`. If `install()` throws, the wrapper ends the run and the error goes on to the caller. A wrapper that finds its run ended does nothing; through `_installWhenSynced` the action then returns "skipped" and the card shows no message, because only an exit or a user change can end a run between the count and the call (rule 7). The notification moves the layer to "Preparing to install" before the package reads the permission and the file.

**"Back to Home" (D9).** `cancelRequiredUpdate()` is synchronous. It ends the run while the phase is waiting, and when there is no phase (the layer then falls back to waiting and shows the button, section 6.4). In every other phase it does nothing, which also guards a tap that lands on a frame not yet rebuilt. The layer shows the button only in waiting.

**No Cancel in the confirm phase (ruling 5).** The app learns that the worker confirmed only from the first install progress above 0.8 of Android's session (`InstallSessionManager.kt:49-57`, `217-240`; `digit_installer.dart:334-341`). Until that report the state still says "waiting for the worker". A Cancel on the layer in that gap would end the block while Android installs, and the app would then close over whatever the worker opened. `cancelInstall()` cannot tell either (rule 5). How long the gap lasts on a phone is not measured. So in the confirm phase the worker cancels on Android's own screen, which knows whether they confirmed:

- Android's screen is normally in front, with its own Cancel. If the worker left it, "Open install screen" on the layer brings it back.
- A cancel there is reported as a cancelled install, and the run ends.
- If Android dropped the session meanwhile, "Open install screen" ends the install with "The install was stopped. Try again." (`digit_installer.dart:384-403`), and the run ends.
- "Stop waiting" covers this phase too (section 6.4).

**What an exit does to a download.** "Back to Home" shows only in waiting, when no download runs. It ends the automatic restart with the run, so nothing downloads until the worker taps "Try again" on the card, which starts a new run with every rule. "Stop waiting" before the copy ends the run but not a download that is still running: that download finishes in the background, as a normal update's does, and ends at "Install now". If it drops it does not restart by itself, because `_request` is gone (`app_update_controller.dart:897-899`); the card then shows "Try again". Nothing installs without a new tap.

### 6.4 Phases, and the exits

One pure function in `update_decisions.dart` (signature only):

```dart
enum RequiredPhase { checking, preparing, downloading, waiting, verifying, copying, confirm, installing }

RequiredPhase? requiredPhaseOf(
  UpdateState state, {
  required bool busy,             // a tap is being handled
  required bool resumePending,    // a restart waits for its delay or for a connection
  required bool runRequested,     // _request is set, and it is for the run's release
  required bool installCalled,    // install() was called and has not returned
  required bool confirmed,        // the worker confirmed on Android's screen
});
```

The first row that matches wins. `null` means "nothing moves".

| # | State and flags | Phase |
| --- | --- | --- |
| 1 | `UpdateInitializing` | preparing |
| 2 | `UpdateDownloading` | downloading |
| 3 | `UpdateVerifying` | verifying |
| 4 | `UpdateInstalling(waitingForUser: true)` | confirm |
| 5 | `UpdateInstalling` and `confirmed` | installing |
| 6 | `UpdateInstalling` | copying |
| 7 | `UpdateInstalled` | installing |
| 8 | any other state, and `installCalled` | copying |
| 9 | `UpdateVerified` and (`runRequested` or `busy`) | verifying |
| 10 | `UpdateFailed` and `resumePending` | waiting |
| 11 | `UpdateAvailable`, `UpdatePaused` or `UpdateFailed`, and `busy` | checking |
| 12 | `UpdateAvailable`, `UpdatePaused` or `UpdateFailed`, and `runRequested` | preparing |
| 13 | anything else | `null` |

- Row 12 covers the gap between "the download was asked for" and its first state, at the tap and at an automatic restart. `_request` is set just before the download is called.
- Row 8 covers the time between the `install()` call and its first state, whatever the state was: `UpdateVerified` for "Install now" and the card's install step, `UpdateFailed` for "Try again" after a failed install. In that time the package reads the permission, may ask for the notification permission, and reads the file (`digit_installer.dart:291-315`). The row is above rows 9 to 12 so that this time counts as copying, the phase in which Android's screen can open.
- Row 7: `UpdateInstalled` is not expected when the app updates itself: Android ends the app's process before the result can be delivered (INFERRED; the path exists at `digit_installer.dart:342-343`). The row is kept as a guard: if the state arrives, the layer stays.
- `_installCalled` is set and cleared by rule 8 of section 6.3. `_confirmed` is set in `_onState` when `UpdateInstalling` without `waitingForUser` follows `UpdateInstalling(waitingForUser: true)`, and cleared by any other state, `UpdateInstalling(waitingForUser: true)` included.
- The controller passes `runRequested: _request?.key == run.key` (true only when `_request` is set and is for the run's release) and `resumePending: _resumePending`.

The layer has no Cancel in any phase (D9). Each phase has one exit:

| Phase | Layer shows | Exit | Card after the exit |
| --- | --- | --- | --- |
| checking | "Checking for the latest version" | "Stop waiting" after 5 minutes with no progress | Buttons off until the tap's await returns (below), then the button the card had before the tap. Nothing downloads. |
| preparing | "Preparing download" | "Stop waiting" after 5 minutes with no progress | With `UpdateInitializing`: the failure view and "Try again" (the controller sets a failure). Before the first state (phase row 12): the button the card had before the tap. |
| downloading | Progress bar and percent | "Stop waiting" after 5 minutes with no new bytes | "Downloading"; a stalled download fails by itself within about 30 s, then "Try again". |
| waiting | "The download stopped. It starts again by itself when the connection works. You can wait here, or tap Back To Home and later tap Try Again on the update card." | "Back to Home", at once | The failure view and "Try again". |
| verifying | "Checking the update" | "Stop waiting" after 5 minutes with no progress | The failure view and "Try again" if the check never ended (the controller sets a failure); "Install now" if the file was verified and waited for the card. |
| copying | "Preparing to install" | "Stop waiting" after 5 minutes | "Installing", or "Install now" with its button off until the install call returns (section 6.3). |
| confirm | "Confirm the install on the Android screen. To cancel, tap Cancel on that screen.", button "Open install screen" | Android's Cancel (ruling 5); "Stop waiting" after 5 minutes | As copying. |
| installing | "Installing. The app will close." | "Stop waiting" after 5 minutes | As copying. |

- **Accepted risk: a slow download.** Once a required update starts, the worker stays while it makes progress. A download that still receives bytes holds the worker until it ends, possibly for hours on a weak connection, and killing the app is the only way out. The owner accepted this (D9). The warning before the tap (ruling P6) tells the worker. Other sections refer here.
- **Why no Cancel from the copy on.** Android opens its confirmation screen from native code before Dart learns of it (`packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallResultReceiver.kt:43-52`); a worker unblocked during the copy could get that screen over a form. The copy takes seconds (INFERRED). In the confirm phase the worker cancels on Android's screen (section 6.3). Once the worker confirms there, the app cannot stop the install.
- **"Stop waiting".**
  - Behaviour: while a run is active and the phase is not waiting, the controller runs a 5-minute timer (`stopWaitingAfter`; the test constructor takes `Duration? stopWaitingAfter`). The timer restarts when the phase changes and on every installer state, except an `UpdateDownloading` whose received bytes are not above the last report's. When it fires, `canStopWaiting` is true and the layer shows the button. Progress after that sets `canStopWaiting` back to false and the button goes away. The button calls `stopWaitingForInstall()`, which does nothing unless `canStopWaiting`, and else ends the run. If the state is still `UpdateInitializing` or `UpdateVerifying` at that moment, the controller then passes `UpdateFailed(UnknownFailure('No progress for 5 minutes'))` to `_onState`, so `_working` clears and the card shows its failure view for an unknown failure ("Update failed", "Unexpected error: No progress for 5 minutes", `installer_card.dart:927`, `968`) with "Try again"; a native download that reports later replaces that state through `_onState`. The timer is in the controller, because the layer can be rebuilt at any time.
  - Texts: before the copy (checking, preparing, downloading, verifying): "This is taking longer than usual. You can wait, or tap Stop Waiting to go back to Home." From the copy on: "The install may still finish and close the app. Do not start a form. If nothing happens, close the app and open it again."
  - Why: preparing and verifying wait on platform calls with no time limit, and a verified file waits for the card (section 6.5); without an exit these phases could hold the worker for ever.
- **A download that throws.** The controller adds an error handler to the two unawaited `download()` calls a run can reach: `_startUpdate` (`app_update_controller.dart:848`) and the automatic restart `_autoResume` (`:966`). The handler acts only while a required run is active (`_requiredRun` set), so normal updates keep their behaviour (D1). On an error it passes `UpdateFailed(UnknownFailure(error))` to `_onState`, which does not restart by itself, so `_working` clears, the card shows its unknown-failure view with "Try again", and the run ends by the existing failure path. With no run the error is left as before. The calls at `:771`, `:780` and `:1195` start no run and are not changed.
- **A run with no phase.** The layer falls back to "waiting" when the phase is null (`required_update_layer.dart:120-122` falls back to "checking" at 76d7b33f4), so "Back to Home" shows and works. The override of section 6.3 ends a run with no phase before it notifies, so the fallback can show for one frame at most (INFERRED from the order of the code).
- **An await that never returns.** The server request has a 15 s limit, but `start()`, the connection look-up, the permission read and the count have none. "Stop waiting" ends the run there, but the tap keeps `_busy` set until its await returns (`app_update_controller.dart:657`, `687`), so the card's buttons stay off and a check answers "busy". With the lock on, killing the app is then the only way forward. Not known to happen (section 9; section 13, item 23).
- **Waiting.** With no connection at all, the waiting phase does not end by itself: the restart's timer starts only when a connection comes back. The phase also shows during the restart's delay with a connection (5, 15 or 30 s), and after a server error that restarts; the text fits all three, and "Back to Home" is on that screen. The card's own `resumingByItselfMessage` ends with "Tap Try again to continue now", which is wrong under the layer, so the layer has its own text and the card's is not changed.

### 6.5 The layer, the install trigger, Back, and user change

**Where.** `MaterialApp.router(builder:)` in `lib/app.dart`. It is the only place above the root navigator, the side menu and every popup. File `lib/installer/required_update_layer.dart` with three public classes:

- `RequiredUpdateLayer({required AppUpdateController controller, required Widget child})`. In `lib/app.dart` it wraps what the builder returns, in both branches (the environment `Banner` included). Its only state is for the Back report after a run ("Back key", below). It always builds the same shape: a `Stack` with `child` (wrapped in `IgnorePointer`, `ExcludeFocus` and `ExcludeSemantics`, whose flags follow `blocked`) and the page, which is an empty box when not blocked. A shape that changes with `blocked` would rebuild the whole app at the tap and lose form and sync state.
- `RequiredUpdatePage({required RequiredPhase phase, double? progress, required bool canStopWaiting, required VoidCallback onBackToHome, required VoidCallback onOpenInstallScreen, required VoidCallback onStopWaiting})`: the page, built from plain values. (`onBackToHome` replaces the first build's `onCancel`.) It has its own `Material` and no `Navigator` above it, so it uses no toast and no popup. The phase text is a live region, so a screen reader announces each change.
- `RequiredUpdateBackDispatcher({required bool Function() isBlocked})` (below). It takes a function, not the controller, so its test needs no controller.

Existing code closes "the top screen" of the root navigator in at least 19 places (`lib/pages/authenticated.dart:124-658`, `lib/pages/home.dart:1537-1930`); several run with no tap. None can close the layer, and none is changed.

**Install trigger.** The card keeps its trigger; only its gate changes. Pure function in `update_decisions.dart`:

```dart
/// Whether the card may start the install step now. A normal update waits
/// for Home to be on screen. A required one is under the layer, so a popup
/// that opened unseen ("No internet", "Sync failed") must not stop it.
bool mayContinueNow({required bool blocked, required bool resumed, required bool homeOnScreen}) =>
    blocked ? resumed : homeOnScreen;
```

- `_tryContinue` and its `mayInstallNow` callback use it. `resumed` is the app's lifecycle state: Android does not open its confirmation screen for an app in the background.
- The card passes its own count function and user id, and receives the result.
- Limit: the trigger and the count need the card in the widget tree. A run starts on Home and the layer stops the worker from leaving it, so the card is there. If some code replaced Home's card during a run, the old card's count would fail and the controller would read it as unknown (`_countPending`). The run would end, and the old card, no longer on screen, would show no popup. The worker would see Home with the card and tap again. If Home were removed and not put back, a verified file would wait for a card that never asks; "Stop waiting" shows after 5 minutes. No such path is known; this is not verified for every background job (section 9).

**Back key.** Three parts, all needed:

- `RequiredUpdateBackDispatcher` extends `RootBackButtonDispatcher`. Its `didPopRoute()` returns `SynchronousFuture(true)` while `isBlocked()`; otherwise it returns `super.didPopRoute()`. `lib/app.dart` keeps one instance, built with `() => AppUpdateController.instance.blocked`, and passes it as `backButtonDispatcher:` of `MaterialApp.router`. Back is then consumed before any screen or popup sees it. Without this, Back would close a popup that opened unseen under the layer, and the "No internet" code would later close one more screen (`lib/pages/authenticated.dart:135-139`).
- The card wraps everything its builder returns in `PopScope(canPop: !controller.blocked)`, the empty box of a hidden card included. A `PopScope` only around the visible card would leave the tree while still blocked when the tap's check finds the release refused, and nothing would work the value out again at the end of the run. The app sets `android:enableOnBackInvokedCallback="true"` (`android/app/src/main/AndroidManifest.xml:54`), so on Android 13+ Back reaches Flutter only while Flutter has told Android that it handles Back. The `PopScope` makes Flutter say so at the tap, and makes it work out the true value again when the run ends. The same pattern is used at `lib/pages/boundary_selection.dart:118`. Flutter drops this report while the app is not in the foreground (Flutter SDK 3.22.2, not in this repo: `packages/flutter/lib/src/widgets/app.dart:1375-1379`), so a run that ends while Android's dialog is in front could keep "Flutter handles Back". The layer closes this gap: after it has forced "Flutter handles Back", it keeps the value that the app below reports while Flutter drops reports, and sends it to Android when the app is in front again. If the app below reports nothing after the run (Home's card was removed), nothing is sent; Back on Home then ends the activity, where Android would have gone to its home screen, until the next screen change (INFERRED; phone check 5).
- The layer wraps `child` in a `NotificationListener<NavigationNotification>`. While `blocked` it calls `SystemNavigator.setFrameworkHandlesBack(true)` and stops the notification; when not blocked it lets it pass. Reason, read in the Flutter 3.22.2 source: the card's `PopScope` belongs to Home's route, in a nested navigator. When a popup of the root navigator that opened under the layer is closed by code, the root navigator reports from its own top route, which does not hold the card's `PopScope` (`packages/flutter/lib/src/widgets/navigator.dart:3515-3527`), and Flutter tells Android that it no longer handles Back (`packages/flutter/lib/src/widgets/app.dart:1373-1385`). The next Back would send the app to the background.

That this holds on real phones is INFERRED. It is a phone check (section 10); the dispatcher and the listener have host tests.

**User change.** `lib/app.dart` has a `BlocListener<AuthBloc, AuthState>` that reads the logged-in user's id. It calls `AppUpdateController.instance.endRequiredRunUnlessUser(id)`, with `authState.userModel.uuid` for `AuthAuthenticatedState` and `null` for every other state. `endRequiredRunUnlessUser` does nothing when no run is active or the id is the run's user; else it ends the run. While a user is logged in, `AuthBloc` leaves the authenticated state only at a logout (`lib/blocs/auth/auth.dart`, read by a reviewer, not re-read by the author), so the call does not end a run for an unchanged user. `continueAllowedFor` stays as it is: for another user it drops `_request`, and the override of section 6.3 then ends the run, because nothing moves. The Home lock is per phone: the next user after a logout sees a locked Home; the reminder stays per user.

### 6.6 Rules on every button

For a required manifest (`isRequired` for the manifest of the tap):

| Action | Normal update | Required update |
| --- | --- | --- |
| `update` ("Update now", "Resume download", "Try again" after a failed download) | Count; popup with "Update anyway" | Count must be 0 before the download, else "records waiting" (`_startUpdate(askFirst: true)` already does this). When the file is already verified, or an install failed with the file kept, `update` goes straight to the install with the count, through rule 8. |
| `install` ("Install now") | Checks or fetches the file, then counts; popup with "Install anyway". When the file check brings N from the server's copy, the tap returns `becameRequired` and installs nothing; the next tap is a required update. | File verified: the count must be 0, else "records waiting"; then `install()` through rule 8. File not verified yet (on disk and unchecked, or gone): the same path as `update`, so the count comes before the file is checked or fetched, a drop restarts by itself, and the card's install step installs. The awaited `download()` of the normal path is not used: it sets no `_request`, so a drop would not restart, and it would keep the card's buttons off after an exit until the download ends. |
| `retry` ("Try again" after a failed install) | Installs when the count is 0; when the file is gone, downloads with no count | Installs when the count is 0. When the file is gone it runs the same path as `update`. |
| `continueUpdate` (the card's install step) | Installs when the count is not above the agreed count | Needs `blocked`. Count must be 0. |
| `updateAnyway`, `installAnyway` | Download or install with the count the worker agreed to | Return "skipped" (rule 4). The popup for a required update has no button that sends them. |
| `download` (no button sends it; tests only) | Downloads only | Unchanged. It starts no run and cannot install. |
| "Open install screen" (card and layer; not through `runAction`) | Reopens Android's screen | Only while `blocked` (rule 6). |
| "Cancel install" (card; not through `runAction`) | Drops the install that waits | Unchanged. For a required manifest the card does not reach this view: rule 5 drops the wait whenever no run is active. |

**Popup for unsynced records.** When a "records waiting" result returns and `requiredNow` is true, the card shows one button:

> **Sync first**<br>
> 3 records are waiting to sync. This update is required. It installs only when every record is synced. Sync your records, then start the update again. If a record cannot be synced, tell your supervisor.<br>
> [OK]

For an unknown count the first sentence is "Couldn't check for records waiting to sync." and the rest is the same. The text is built by `requiredRecordsMessage(int? pending)` in `update_decisions.dart`. The card's own count texts are private to the card and carry a second sentence for normal updates, so they are not reused and not changed.

**Records that never sync.** Two kinds of sync-queue rows can keep the count above zero:

- (a) Rows the server refuses when they are sent. They are never flagged and are sent again at every sync (`packages/sync_service/lib/data/sync_service.dart:174-190`). These stay for ever.
- (b) Rows that were sent but not returned by the server after the retries. They are flagged `nonRecoverableError`, and the next sync-up reports them and clears them from the count (`packages/digit_data_model/lib/data/repositories/oplog/oplog.dart:96-102`, `210-219`, `320-344`). Skipping flagged rows would not help kind (a).

A phone with rows of kind (a) cannot take a required update; this design has no rule for kind (a) (ruling 2). What this means for that phone, by its build:

- **At or above N.** No update is required for it. It takes normal updates with "Update anyway".
- **Below N.** Every release offered to it is required, because N is carried forward. It can take no update, normal or required, until the record syncs, a supervisor or support clears it, or a release is published with `REQUIRED=clear`.
- **Below N, with a release that locks Home.** It can only sync and use the side menu and the card. The way out is the runbook of ruling P7: first another user with zero unsynced records logs in on that phone and installs (the count is per user, ruling 3; Android keeps the app's data across an update, so the stuck record survives); clearing storage only as a last step, on the supervisor's decision, because it deletes every unsynced record on the phone.

The owner asked to keep this case as a note and to review it once (section 13, item 1).

### 6.7 Reminder, tag and lock line

- **Tag.** The card's header (`_Header`) has a `required` parameter and shows "Required" while `requiredNow` is true: in every state of a required update except a refused release.
- **Reminder popup.** `reminderDue(userId)` is true when all of these hold: `requiredNow`; not `blocked`; not `_busy`; a user id is given; the state is `UpdateAvailable` (and the saved file is not being checked) or `UpdateVerified`; and this user has not been marked. The controller keeps the marks, a set of user ids, in memory for the life of the process.
- The card looks once a second, with the timer it has for the install step: the timer runs while `readyToContinue` or `reminderDue`. When the reminder is due, Home is on screen with nothing over it (`routeChainIsCurrent`, app in the foreground), and no reminder is open, the card opens the popup. When the worker taps OK the card calls `markReminded(userId)`, which notifies, so the timer stops. A popup closed by other code, or by Back, is not marked and opens again within a second. A tap beside the popup does not close it.
- So each user sees it once per app start (ruling 4). A second required release found in the same app start does not remind again; the tag shows it.

> **Update required**<br>
> Version 2.2.130 must be installed on this phone. Sync your records, then start the update from the card on this screen. Once you start, the app stays on the update screen until the update installs. If the connection drops, you can go back to Home.<br>
> [OK]

The popup has no update button. The worker taps the card, so every rule above has one entry point.

- **Before the tap.** The card's required view also shows: "Once you start, the app stays on the update screen until the update installs. If the connection drops, you can go back to Home." (ruling P6).
- **The card while Home is locked.** While `homeLock` is true, the card is always shown (section 6.9) and has one more line under the tag: "Work on this phone is paused until it is updated. Sync your records, then use this card to update. To look for a newer release, open the menu and tap Check for updates." (ruling P2), and a "Sync now" button (ruling P10) that calls `attemptSyncUp` under the same rule as the Sync tile (`manualSyncAllowed`, section 6.9), with the controller's `lastEnablesManualSync`. When the rule refuses (a background sync is running), the card shows a toast: "A sync is already running. Try again in a moment." The reminder's rules do not change.

### 6.8 Cases

| Case | Result |
| --- | --- |
| Phone several releases behind | Required when its build is below N, whatever release is latest. |
| Required release, then a normal one | The script carries N forward; phones below N stay required. The lock switch is not carried: locked phones unlock when they see the normal release (section 6.9). |
| Worker on a form when the update is found | Nothing changes for them; the form can be finished and saved (ruling P3). Back on Home, the tiles are locked if the release locks Home. The tap is possible only on Home. |
| Worker in a registration or delivery loop when the lock starts | The loop goes on through search without Home; the worker can keep creating records until they return to Home or the app restarts (ruling 11). |
| Tap, then the server check finds a newer release | Run ends; the "newer version" message; the card shows the newer release. |
| The install step finds another release, or none | Run ends; the message for that outcome; the card shows what the server offers now. |
| Internet lost mid-download | "The download stopped" with "Back to Home". When the connection is back the download restarts by itself, up to 3 times without new bytes; then the run ends and the card shows "Try again". |
| No connection for a long time | The layer stays on "The download stopped" until the worker taps "Back to Home". Home is locked if the release locks Home. |
| Wi-Fi with no internet | The 3 restarts are used; then the run ends and the card shows "Try again". |
| No space, checksum wrong, file missing on server | Run ends; the failure view. Home stays locked if the release locks Home, until a fixed release reaches the phone (ruling P5). |
| APK refused (other app, key, server or tenant) | Run ends; the refusal view. No tag, no reminder, no lock for that release. A check that finds a newer release this phone refuses also forgets the saved copy, so a lock from an older release ends too (fail open, section 6.9). |
| A lock-on release that this phone will refuse | Refusal is known only after the APK is downloaded and checked, which needs zero unsynced records. Until then Home is locked; after it, Home unlocks and the phone works on its old build with no tag. Each newer lock-on release repeats this (section 13, item 24). |
| Install permission off | Run ends at the check; the permission message. |
| App sent to the background mid-download | Download goes on. The install starts within a second of the worker's return to the app. |
| App killed or phone restarted mid-run | The app opens unblocked, with Home locked if the release locks Home. The background service may finish the file. "Update now" or "Install now" starts a new run with the same rules. |
| Phone restarted offline with a lock-on release saved | Home is locked from the saved copy. Sync needs a connection; the side menu works. No grace period. |
| Clear storage | The saved update is gone; the next check finds it again. The lock is off until then. Clearing storage deletes every unsynced record on the phone. |
| Second user logs in | Their own count applies; they get the reminder once. The lock is per phone: their Home is locked too. |
| "Stop waiting" while the download still runs, then the card | The card shows "Downloading" with no button. No second download can start. |
| Home's card replaced during a run | The run ends with no message; the worker taps again (section 6.5). |
| Push notification tapped while blocked | The app comes to the front with the layer on top. What the notification starts runs as before, under the layer. |
| Background sync while blocked | Runs as before. With a count of zero it can still send rows of the record types the count leaves out (section 2). |
| Phone set to install with no confirmation screen (device owner) | The layer shows "Preparing to install" until Android closes the app. |
| A background check from Home's opening is still running at the tap | The run can end with "The update is busy", or with another release on the card. Nothing installs; the worker taps again (section 6.3). While locked, every Home opening fetches, so this happens more often. |
| "Install now" when the file must still be checked or fetched | The same path as "Update now": the download restarts by itself after a drop, and the card's install step installs (section 6.6). |
| The worker confirms on Android's screen and is back in the app before Android reports progress | The layer still shows "Confirm the install" with "Open install screen", then "Installing". The block stays until Android closes the app. |
| The worker cancels on Android's screen | The run ends; the card shows "Update cancelled" with "Try again". Home is locked if the release locks Home. |
| A normal one-tap update whose release turns out to be required when the file is verified | The request is dropped (rule 3). The card shows "Install now" with the tag; that tap starts a run with the required rules. |
| A slow download that still receives bytes | No exit until it ends (accepted risk, section 6.4). |
| A download held at the same byte count with a live connection | The native download fails by its 30 s read timeout when no byte arrives (`BackgroundDownloadService.kt:684-685`) and moves to waiting. A connection that sends a byte now and then keeps it going (accepted risk). |
| A newer release with the switch off | A locked phone unlocks at its next check: a Home opening, a sync tick while the background service runs, "Check for updates", or a restart. |
| Tap on a locked tile | Nothing opens. A message gives the reason (section 6.9). |
| A role whose Home has no Sync tile | Every tile is locked; the card's "Sync now" syncs (ruling P10). Which roles lack the tile is not checked (server data per campaign). |
| "View downloaded data" while locked | Usable: it is in the side menu. It can start a download of data (`lib/pages/reports/beneficiary/beneficaries_report.dart:129-130`); that it creates no records is INFERRED. |
| A bad lock-on release is deleted from GitHub | Phones that confirmed it in the current app session stay locked (an "older" answer is ignored while a confirmed card is shown), and the next download fails as "file missing" (ruling P5). Do not delete; publish a newer release with the switch off (section 6.9). |

### 6.9 Home lock (D8)

**The value.** A private getter `_homeLocked`: `_manifest` is set, the state is not `UpdateIdle`, and `isHomeLocked(_manifest, _buildOrNull, refused: isRefused)` (section 6.1).

- Why the state check: `_manifest` is never cleared, and a 404 or "up to date" answer sets `UpdateIdle` and forgets the saved copy (section 5.2). Without the check the phone would stay locked with no card until a restart.
- Why `_manifest` and not `_shown`: `_shown` follows whether the card is visible, which is a different question.
- A saved copy keeps its own `lockHome` until its file is verified; the server's copy is adopted then.
- It never reads `_requiredRun`: a run does not change it, and `blocked` does not depend on it.
- Widgets read it through the public `ValueListenable<bool> homeLock`, which notifies only when the value flips, because the controller notifies on every progress event. Two places set `homeLock`: the `notifyListeners` override of section 6.3, and `_restoreSaved` ("Start", below).

**Start.** `_restoreSaved` sets `homeLock` right after it sets `_manifest` from the saved copy, before it awaits the file check `_isDownloaded`, and does not call `notifyListeners()` there. A notify at that point would show the card with "Update now" and could open the reminder during the file check (against D1 and section 6.7). The controller is started, as before, by the card when Home builds (section 5.2); the lock matters only on Home. Home can show unlocked for the time of the settings read (INFERRED: milliseconds).

**Background checks while locked.** In `_check`, the skip for a confirmed update on the card does not apply while `homeLock` is true and no run is active. A locked phone therefore checks at every Home opening and every sync tick, as an up-to-date phone does today; sync ticks keep their own 10-minute limit (`_onSyncTick`). No new field. "Check for updates" in the side menu always checks. While a run is active, "busy" and "skipped" stay as built. A check needs a trigger: a Home opening (the card's `initState`, once per Home build) or a sync tick, which comes only while the background service runs (it does not start offline, at low battery, or with no interval configured: `lib/utils/utils.dart:127-128`, `lib/utils/background_service.dart:176-179`, `346-348`). A locked worker who stays on Home with the service stopped gets no check until a Home opening, a restart or "Check for updates"; the card's lock line names "Check for updates".

**End.** The lock ends when:

- the phone is updated: the new build is not below N, and `usableSavedUpdate` drops the saved copy at start;
- a newer release without the switch is shown and saved in place of the old one;
- a release is refused: the lock-on release itself, or a newer release that a check finds for another app, key, server or tenant (the check forgets the saved copy; fail open, like ruling P4);
- a 404 or "up to date" answer clears the saved update and sets `UpdateIdle` (ruling P4). (Changed, see P4.)

A failure (checksum wrong, file missing, no space, install permission blocked) does not end it (ruling P5). The publisher undoes a lock only by publishing a newer release with the switch off. A lock-on release is never deleted or unpublished: deleting it leaves phones that confirmed it locked, because an "older" answer is ignored while a confirmed card is shown, and their next download fails as "file missing".

**The card while locked.** While `homeLock` is true, the card is shown whatever its state (the card's visibility test gains `|| homeLock.value`), with the lock line and "Sync now" of section 6.7. So a locked Home always has a way to sync and to update, also after a failure the worker did not start.

**Home tiles.** One change, at `lib/pages/home.dart:2779`: each tile from `filteredLabels.map(...)` is wrapped in a new widget, `LockedHomeTile`, in a new file `lib/installer/locked_home_tile.dart`. It listens to `homeLock` and takes the tile's label key and its translated text. The rule is one pure function in `update_decisions.dart`, which does not import the app's text keys; `home.dart` passes the allow-list `final lockFree = {i18.home.syncDataLabel};` (ruling P1; `syncDataLabel` is a getter, so the set cannot be `const`):

```dart
bool tileLocked({required bool homeLocked, required String label, required Set<String> lockFree}) =>
    homeLocked && !lockFree.contains(label);
```

When a tile is locked, the wrapper:

- shows the tile at opacity 0.4 with `Icons.pause_circle_outline` in its top corner, so the lock does not rely on colour alone;
- does not pass taps to the tile (`IgnorePointer` on the child), and on tap shows a toast with `Toast.showToast(context, message: …, type: ToastType.warning)`: "Update required. Sync your records, then use the update card at the top of Home." (ruling P2);
- hides the child from screen readers (`ExcludeSemantics`) and gives the wrapper its own `Semantics(button: true, enabled: false, label: <the tile's translated text>, hint: <the same reason>)`, because a still-enabled card under `enabled: false` could be read as a button. Phone check 14 is to confirm it.

The wrapper builds the same widget shape locked or not, as the layer does (section 6.5), so a lock that starts or ends does not rebuild the tile's state. `HomeItemCard` is not changed. A tile added later is locked by default. The Home help tour may still point at a locked tile (accepted).

**The Sync tile while locked (ruling 10).** One pure function in `update_decisions.dart`:

```dart
bool manualSyncAllowed({required bool prodBuild, required bool homeLocked, required bool? lastEnablesManualSync}) =>
    !prodBuild || (homeLocked ? lastEnablesManualSync != false : lastEnablesManualSync == true);
```

The Sync tile's `onPressed` (`lib/pages/home.dart:2383-2400`) uses it with the value from its own `StreamBuilder`; the card's "Sync now" uses it with the controller's `lastEnablesManualSync`, which the controller's existing `serviceRunning` subscription now stores (`app_update_controller.dart:484-486`). On production builds, unlocked, it is the same rule as before. Locked, the tap syncs unless the service's last event says a background sync is running now (ruling P9); with no event yet it syncs. A stale `false` (a background tick that failed before it sent `true`) is read as "running" until the next event (accepted).

**What stays usable.** The Sync tile, the card, and everything outside the tile grid: the side menu (profile QR, Home, "View downloaded data", "Check for updates", Logout), the stock card and the progress bars at the top of Home (they have no tap handlers), and screens already open when the lock starts. Logout needs a connection.

**Under a run.** The layer covers Home. The lock does not change Home's widget tree while blocked.

**No grace period.** A phone that learned of a lock-on release stays locked offline and after a restart, until one of the ends above.

**Log.** A `debugPrint` when the lock turns on or off, with the reason. Reporting locked phones to a server stays for later (section 13, item 8).

## 7. Files changed

**This change (D8, D9).**

| File | Change |
| --- | --- |
| `packages/digit_installer/lib/src/models/update_manifest.dart` | Modify. `lockHome`: on only for `true`, written by `toJson` only when on. |
| `lib/installer/update_decisions.dart` | Modify. `isHomeLocked`, `tileLocked`, `manualSyncAllowed`; the waiting text, the "Stop waiting" text before the copy, the lock texts (rulings P2, P6). |
| `lib/installer/app_update_controller.dart` | Modify. `cancelRequiredUpdate` ends a run only in waiting or with no phase; the "Stop waiting" timer in every phase but waiting, with the byte rule and the phase change (a new private field for the last phase), and the failure it sets in preparing and verifying; the error handler on the `download()` calls of `_startUpdate` and `_autoResume`, active only during a required run; `lastEnablesManualSync`, stored from the existing `serviceRunning` subscription; `_homeLocked` and `homeLock`; the early `homeLock` set in `_restoreSaved` (no controller notify); the skip in `_check` lifted while locked with no run; a `debugPrint` when the lock changes. |
| `lib/installer/required_update_layer.dart` | Modify. No Cancel; "Back to Home" in waiting and with no phase; fallback phase waiting; `onBackToHome`; new texts. |
| `lib/installer/installer_card.dart` | Modify. Shown whenever Home is locked; the lock line and "Sync now" with its refusal toast (rulings P2, P10); the before-tap line (ruling P6). |
| `lib/installer/locked_home_tile.dart` | Create. `LockedHomeTile` (section 6.9). |
| `lib/pages/home.dart` | Modify. One wrap at line 2779, listening to `homeLock`, with the allow-list `lockFree`; the Sync tile uses `manualSyncAllowed` (ruling 10). |
| `tools/github_publish.sh` | Modify. Items 8 to 10 of section 6.2. |
| `tools/test/github_publish_test.sh` | Modify. New cases; `setup_case` exports `LOCK_HOME=no`; a lock-line helper. |
| `test/installer/update_decisions_test.dart` | Modify. New groups only. |
| `test/installer/app_update_controller_test.dart` | Modify. New groups; the shared helper `_requiredRelease` gets a `lockHome` parameter. Existing tests that end a run with Cancel outside waiting end it with `endRequiredRunUnlessUser('other-user')` instead, which uses the same `_endRequiredRun`; section 15 names each one. |
| `test/installer/required_update_layer_test.dart` | Modify. The exit set, `onBackToHome`, the texts. |
| `test/installer/locked_home_tile_test.dart` | Create. Widget tests of the wrapper. |
| `packages/digit_installer/test/models/update_manifest_test.dart` | Modify. New cases only. |

This change does not touch `HomeItemCard`, `lib/app.dart`, `packages/digit_downloader`, `packages/sync_service` or any native code.

**First build (commit 76d7b33f4; section 14).** `update_manifest.dart` (N), `update_decisions.dart`, `app_update_controller.dart`, `installer_card.dart`, `required_update_layer.dart` (new), `lib/app.dart` (layer, Back dispatcher, user-change call), `tools/github_publish.sh`, and their tests. It added one `UpdateOutcome`, `becameRequired`, no new `UpdateState` or `UpdateAction`, and changed no native code.

## 8. Alternatives considered

| Alternative | Why not |
| --- | --- |
| A yes/no flag per release for N | The app reads only the latest manifest. A phone that skipped the required release sees the next normal one and is never required. Chosen on purpose for the lock switch: a phone that skipped the lock-on release is required (N) but not locked (ruling 6). |
| The publisher types N | A typed number can be wrong, and a blank answer drops the requirement. The yes/no question cannot do either. |
| The stale-manifest check reads the first entry of the releases list | The order of that list is not documented, and it can tie when every tag is on one commit. GitHub's "latest release" is the one the script marks itself. |
| The block as a page pushed on the root navigator | At least 19 existing calls close whatever screen is on top of the root navigator and would close it. Changing them edits existing flows, against D1. |
| Greying out each tile and button for the run | One change per flow, and a missed flow is a hole; the layer covers the app instead. The Home lock greys Home tiles through one wrapper where Home builds them (section 6.9). |
| Work allowed during the download, block only for the install | It does not meet D4, which blocks the app from the tap. The worker cannot serve a household during the download. |
| The block read from `_request` | `_request` is dropped when the install starts; the block would vanish at that moment. |
| The layer starts the install step | The result of that step ("no internet", "records waiting") would need a new stored field and a new way to reach the card, which shows every message. The card's trigger with a wider gate needs neither. |
| Cancel pauses the download | The app has never called pause, and pause has three faults (section 5.1). Fixing them changes `packages/digit_downloader`, which normal updates share. |
| Cancel deletes the download | Each cancel would cost the whole APK again on mobile data. |
| Cancel while the file is copied to Android, or while Android's install screen waits | Android's confirmation screen could open over a form, and the app learns that the worker confirmed only from a later progress report (section 6.3; ruling 5). |
| "Cancelling" on the layer for a fixed time, then unblock if the app still runs | The time must be longer than the slowest install, which nobody has measured. |
| A native answer to "did Android drop the install" | Exact, and one tap for the worker. It changes Kotlin and the cancel path that normal updates share, and its timing must be proven on every supported Android version. Section 13, item 17. |
| Failures drawn on the layer | A second copy of 13 failure views and more ways to stay blocked. |
| A time limit on the wait for a connection | A second restart policy in code shared with normal updates. "Back to Home" is on that screen. |
| A stored "blocked" flag that survives a restart | The run cannot survive the process; a stored flag could block a worker with nothing running. |
| Cancel in every phase before the copy (the first build) | The owner's ruling 7: a required update, once started, is finished in one sitting. |
| No Cancel only while Home is locked | The owner's ruling 7 covers every required update. With the lock off, a worker can avoid the layer by not tapping; recorded in section 9. |
| Keep the automatic restart going after "Back to Home" | The owner's ruling 8 chose a text change. Keeping it needs a flag that separates "restart by itself" from "install when done", new wording of rules 1 and 3, and new tests, for little gain on a locked Home. Section 13, item 19. |
| No exit before the copy | Preparing and verifying wait on platform calls with no time limit, and a verified file waits for the card (section 6.4). |
| A shorter "Stop waiting" time (60 to 120 s) in checking, preparing and verifying | The owner's ruling 9: one time, 5 minutes. A stuck worker waits up to 5 minutes for the button in phases that normally take seconds. |
| A stored "locked" flag | Could lock a phone with nothing to install. The worked-out value ends by itself when the saved update goes. |
| The lock from `requiredNow` | `requiredNow` follows whether the card is visible, which changes for reasons that are not about the release. The lock follows the release and ends on `UpdateIdle`. |
| The layer over the whole app as the lock | It covers the side menu and the card, which must stay usable while locked. |
| Never skip a background check while locked, even during a run | A newer release, a 404 or an "up to date" answer would end a running update part-way (section 6.3). |
| A 10-minute limit on checks while locked | The manifest comes from a release download address, not GitHub's API; a locked phone that checks at every Home opening makes no more requests than an up-to-date phone does today. The limit would also have delayed an unlock by up to 10 minutes. That GitHub does not limit the download address for a fleet is not checked. |
| Start the controller at app start, before Home | The early `homeLock` set already removes the delay, and the lock matters only on Home. Starting earlier would also delete old update files and subscribe to sync ticks before login on every phone, a change to normal updates (D1). |
| A grace period, or no lock while offline | The owner's ruling 6: a phone that learned of the release had a connection then. |
| The lock switch in the server's settings (MDMS) or in a flow config | The owner's ruling 6: the switch belongs to the release, in the manifest the publisher writes. |
| Carry the lock switch forward like N | The owner's ruling 6: each release decides again. |
| Treat an "older" answer as the end of the lock | It would weaken the guard against GitHub's lagging "latest" answer. A publishing rule (never delete a lock-on release) is smaller (section 6.9). |
| Download before the tap, with no install attached | It would shrink the time with no exit to the copy and the install, end the slow-download risk, and find a refused release before the lock. It downloads on mobile data with no tap, needs a retry cap and a way for a tap to join a running download. Not decided; section 13, item 20. |
| Skipping rejected records in the count | The flag that exists marks rows that clear by themselves (section 6.6). A rule for rows the server keeps refusing is section 13, item 1. |
| A reminder notification while the app is closed | Needs background scheduling and, on Android 13+, a permission the worker can refuse. Not asked for. |
| Widget tests that mount `InstallerCard` | The card reads the controller singleton, `SyncBloc` and the logged-in user. Its logic is kept in pure functions and the controller, which are tested; its wiring is a phone check. |

## 9. Risks and limits

| Risk or limit | Effect | Handling |
| --- | --- | --- |
| The worker leaves a required update without updating | With the lock off: by not tapping, or by killing the app during a run. With the lock on: Home stays locked, but screens already open go on (ruling 11). A phone can stay on a build with a data-loss bug. | The lock is per release (D8). With the lock off, no Cancel is a trade-off, not enforcement (D9). |
| A worker who never returns to Home | Registration and delivery loop through search without Home, so a worker who was in a flow when the lock started can create records all day on the build the lock is meant to stop. | Accepted by the owner (ruling 11). |
| Nobody can see which phones are behind, or locked | No report exists. | Non-goal; section 13, item 8. |
| Builds in the field ignore N and the switch | They keep "Update anyway" and have no block; builds from 76d7b33f4 ignore the lock switch and keep Cancel. | The first release that can be required is the one after the first build; the first that can lock is the one after the build of this change. |
| A record that never syncs | That phone cannot take a required update; below N it can take no update at all; with the lock on it can only sync and use the side menu and the card (section 6.6). | Ruling 2, confirmed under the lock; runbook of ruling P7. Section 13, item 1. |
| Clearing storage to free a stuck phone | Deletes every unsynced record on the phone (D7). | Ruling P7: another user installs first; clear storage last, on the supervisor's decision. |
| Shared phone | Another user's unsynced records are not counted. | Ruling 3. |
| A slow download that still receives bytes | The worker is held until it ends, possibly hours on a weak connection. | Accepted by the owner (D9); the warning before the tap (ruling P6). Section 13, item 20. |
| Killing the app mid-download | It is the only way to leave a slow download, and nothing on screen says so. The download finishes with the app unblocked. | Accepted by the owner (D9). The install is still protected: "Install now" follows the rules. The app reopens with Home locked if the release locks Home. |
| "Stop waiting" while a download still runs | Mobile data is used after it. | The file is needed in the end. |
| An await that never returns after "Stop waiting" | The card's buttons stay off while the tap waits (section 6.4); with the lock on, killing the app is the only way forward. | Not known to happen; the server request has its own 15 s limit. Section 13, item 23. |
| Back key | If the three parts of section 6.5 do not hold on a phone, Back sends the app to the background (Android 12+) or ends the activity (Android 11). | Phone checks 1 and 2. The run survives the background; after the activity ends the app opens unblocked. |
| "Stop waiting", then the install finishes | The app closes while the worker is on a form. | The button's text says so. Rule 5 drops an install that still waits for confirmation. That drop reports no failure: if Android did not drop the session, its screen can stay open and the app gets no signal. "Open install screen" does nothing then (rule 6), and a new "Install now" abandons every old session first (`InstallSessionManager.kt:99-102`). |
| "Stop waiting" or a user change in the confirm phase, after the worker confirmed | The cancel that rule 5 sends is ignored by Android once the worker has confirmed; the app then closes. | "Stop waiting" shows only after 5 minutes with no report, and its text says the install may still finish. A user change in that phase needs a logout forced by the server while the layer covers the app. Phone checks 11 and 12. |
| An old Android confirmation screen may outlive the app (`InstallSessionManager.kt:99-102`) | After the app is killed on that screen, the worker could reopen the app, save records, and confirm the old screen. Not proven. Exists for normal updates too. | Phone check 8. If it installs, the fix is native and a separate change. Section 13, item 4. |
| A run that ends while Android's dialog is in front | Back on Home can end the activity until the next screen change (section 6.5). INFERRED. | Phone check 5. |
| A back gesture on Android 14+ | With a predictive-back page transition, a gesture could close a screen without asking the dispatcher. | No such transition was found under `lib/`; the theme package was not read. Phone check 1 includes Android 14 with gesture navigation. |
| The manifest is not signed | Anyone who can publish to the release repo can set or remove N and the lock switch. The worst effects are a block that ends at an exit, and a Home lock until a release with the switch off; the APK itself is still checked against the installed app's package, key, server and tenant. | Same trust as the manifest had before. |
| A release cannot be made required, locked or unlocked after publishing | The script refuses a version code that is already live. | Publish a new release. Section 13, item 11. |
| A bad lock-on release | Phones stay locked; each "Try again" downloads the whole APK again. Deleting the release does not unlock them (section 6.8). | Ruling P5. Publish a newer release with the switch off; never delete a lock-on release. |
| A lock-on release this phone will refuse | Locked until it syncs to zero and downloads the whole APK; then unlocked on the old build with no tag (section 6.8). | None in this design. Section 13, item 24. |
| A 404 or "up to date" answer lifts the lock | A revoked token or a renamed repo unlocks every phone until a good answer. | Ruling P4 (fail open). |
| A role with no Sync tile | With every tile locked, it could not sync by hand. | The card's "Sync now" (ruling P10). Which roles lack the tile is not checked. |
| The production Sync tile under the lock | Before ruling 10, a locked worker with records waiting could be unable to sync by hand until the service synced. | Ruling 10 with ruling P9; a stale `false` reads as "running" until the next event. Phone check 15. |
| No check trigger while locked on Home | With the background service stopped, a release that unlocks reaches the phone only at a Home opening, a restart or "Check for updates". | The card's lock line names "Check for updates". |
| The lock shows late after a restart | Home is unlocked for the time of the settings read. | INFERRED: milliseconds (section 6.9). |
| Locked while offline | A worker with signal only at the start of a day can be locked all day. | No grace period (ruling 6). |
| All phones below N download the APK in the same days | Mobile data use. | None. |
| N is per release repo | Each campaign repo has its own manifest and version codes. | No cross-repo rule. |
| A live manifest edited by hand | A phone that already shows that release from the server keeps the old N and lock switch until another release is shown or the saved update is cleared. A phone that restored the release from its saved copy takes the new values when the file is verified; a one-tap update that turns required there loses its request (rule 3) and needs a new tap. | Not supported; publish a new release. |
| Home's card is replaced during a run | The count reads as unknown; the run ends and no popup shows (section 6.5). If Home is removed and not put back, "Stop waiting" after 5 minutes. | The worker taps again. Not known to happen. Section 13, item 16. |
| Both of GitHub's answers are stale at a publish | A normal release published right after a required one reads the older manifest and drops N. | The check of section 6.2 covers a stale download address. For both stale: the summary shows `Required`, and the publisher must read it before typing the repo name. Section 13, item 15. |
| The count leaves some record types out | A required update can install while complaints, user locations or user actions that were already sent wait for the server's confirmation. | The same count as a normal update. Android keeps the app's data across an update, so the rows are still there afterwards. |
| The call in `lib/app.dart` for a user change has no host test | A wrong id there would end a run too early or not at all. | The function it calls is tested in the controller; the call is one line and is checked by reading. |

## 10. Test plan

**Host tests of this change**

- `test/installer/update_decisions_test.dart`: `isHomeLocked` (switch off; refused; not required; unreadable build; all hold); `tileLocked` (Sync label while locked; another label while locked; any label while not locked); `manualSyncAllowed` (not production; production unlocked with `true`, `false`, no event; production locked with `true`, `false`, no event); the texts of rulings P2 and P6.
- `packages/digit_installer/test/models/update_manifest_test.dart`: `lockHome` absent, `true`, `false`, `"true"`, `1`: only `true` is on; `toJson` writes the key only when on, and a round trip keeps it.
- `test/installer/app_update_controller_test.dart`:
  - `cancelRequiredUpdate()` does nothing in checking, preparing, downloading, verifying, copying, confirm and installing; ends the run in waiting (the existing waiting test stays) and with no phase;
  - "Stop waiting" after a short `stopWaitingAfter` in checking (server answer held on a `Completer`), preparing (an `UpdateInitializing` with no state after it, and separately no state at all), downloading (a repeated state with the same bytes) and verifying (a verified file the card does not ask for); not while the bytes rise; not in waiting; the timer restarts on a phase change; the button goes away when bytes rise again;
  - "Stop waiting" with the state still `UpdateInitializing` (preparing) or `UpdateVerifying` sets `UnknownFailure('No progress for 5 minutes')`: `_working` is false and a check no longer answers "busy"; in preparing before the first state (phase row 12) no failure is set and the state stays as it was;
  - a `download()` that throws, from `_startUpdate` and from `_autoResume`, ends a required run with `UnknownFailure`; a normal update whose `download()` throws keeps its state, as before (D1);
  - `lastEnablesManualSync` is null before any `serviceRunning` event and holds the last event's value after one;
  - a check that finds a newer release this phone refuses ends the lock of an older lock-on release;
  - the lock: `homeLock` true after a restart, before the file check ends (file look held open), with no controller notify (the card does not change and no reminder opens during the check); false for the switch off, a refused release, a build not below N; still true after a failure the worker did not start; false after a newer release without the switch, and after a 404 or "up to date" answer, in the same process and after a restart (ruling P4); still true after "Back to Home" and after "Stop waiting"; `blocked` false while locked with no tap (D2); `homeLock` notifies only when the value flips; the card is shown whenever locked;
  - `checkForUpdate()` while locked with no run sends a request each time; during a run, "busy" and "skipped" as built.
- `test/installer/required_update_layer_test.dart`: "Back to Home" shows only in waiting and with no phase (the fallback); no Cancel in any phase; "Stop waiting" in every phase but waiting when `canStopWaiting`; the text before the copy and the text from the copy on; the waiting text.
- `test/installer/locked_home_tile_test.dart`: a locked tile ignores taps and shows the reason; the Sync tile can be tapped; semantics `enabled: false` with the translated label and the reason as hint; a child with its own state keeps it when the lock turns on and off.
- `tools/test/github_publish_test.sh`: `lock_choice` for each accepted answer and one refused; `LOCK_HOME=maybe` stops before the build; `REQUIRED=yes LOCK_HOME=yes` writes `"lockHome": true` and the summary says yes; the `Lock Home` line for "no"; `LOCK_HOME=yes` without a requirement stops; `REQUIRED=clear` with `LOCK_HOME=yes` stops; no variable and no terminal leaves the lock off (ruling P8); no terminal and no `LOCK_HOME` with a live lock stops; a live lock with this release off shows the warning line; `check_lock_written` with a wrong value stops; `"lockHome": "true"` in quotes reads as off.

The card's wiring (tag, popups, lock line, "Sync now", `PopScope`, timer) and the wrap in `home.dart` have no host test. Phone checks 1, 2, 5, 9, 13, 14, 15 and 19 cover them.

**Host tests of the first build (done; section 14)**

Groups "required update" and "required update layer" in `test/installer/app_update_controller_test.dart`, `test/installer/required_update_layer_test.dart`, new groups in `update_decisions_test.dart` and `update_manifest_test.dart`, and the publish-script cases: the run's start and end causes, the eight rules, the phase table, the Back dispatcher and listener, the reminder, the requirement in the script. Their Cancel cases change as section 15 lists.

**Proof of no regression**

- `flutter analyze`: no new issue.
- Per-test comparison. Baseline: a detached worktree at 76d7b33f4 (`git worktree add --detach <dir> 76d7b33f4`), with the app's gitignored `pubspec_overrides.yaml` copied in and `assets/configs/json` created. There and in the working tree: `flutter test test/installer -r json > <file>` from the app folder, and `flutter test -r json > <file>` in `packages/digit_installer`. A script reads each pair of files and compares test name to result. The tests section 15 names change on purpose; any other changed verdict is a regression; a name only in the new file is a new test.
- `tools/test/github_publish_test.sh`: every existing case passes.
- Search: only `lib/installer/installer_card.dart` calls `runAction` (D3).
- `git diff --name-only 76d7b33f4` lists only files of section 7, documents, and the five local files named in D7.
- Mutation run. Scope: the `lockHome` read; `isHomeLocked`, `tileLocked`, `manualSyncAllowed`; `_homeLocked` and `homeLock`; the early `homeLock` set in `_restoreSaved`; the condition in `_check`; the guard in `cancelRequiredUpdate`; the layer's exit set and fallback; the timer's phases, byte rule and phase change; the failure set on "Stop waiting"; the `download()` error handler; the card's visibility while locked; the script's lock functions. The card's and `home.dart`'s branches are outside it, because they have no host test. Method: a script, kept outside the repo, that for each mutation swaps one piece of text that occurs exactly once, runs the tests of that file's area, puts the original bytes back and compares them with a saved copy. A mutation counts as caught only when a test fails; a compile or load error does not count. Pass: every mutation caught, or a survivor shown to change no behaviour.

**Phone checks (cannot be proven on the host)**

| # | Do | Pass when |
| --- | --- | --- |
| 1 | Press Back while blocked, on Android 11, 12, 13 and 14, with the Back button and with the back gesture. | Nothing happens. After an exit, Home is as it was. |
| 2 | Flight mode on mid-download (the app opens its "No internet" popup under the layer). Flight mode off (the app closes that popup by code). Press Back twice. | Nothing happens at either press. The layer shows "The download stopped", then the download goes on. When it ends, Home is intact and no screen was closed. |
| 3 | Tap "Update now" on a slow connection and wait. | No exit while the bytes rise. Record the time to the end of the download. |
| 4 | Wi-Fi with no internet, mid-download. | After the restarts the layer goes and the card shows "Try again". |
| 5 | On Android's confirmation screen press Home; return to the app. Tap "Open install screen"; tap Cancel on Android's screen. Press Back on Home. | The layer shows "Confirm the install" and "Open install screen". Android's screen comes back. After the cancel there: Home, with "Update cancelled" and "Try again". Back on Home does what it did before the run. |
| 6 | Swipe the app away mid-download; reopen. | The app opens unblocked, with Home locked if the release locks Home. The card's button starts a new run. |
| 7 | A full required update: sync, tap, confirm. | Blocked from the tap. The app closes and opens again on the new build. No card, no reminder, no lock. |
| 8 | Kill the app on Android's confirmation screen; reopen; save a record; confirm the old screen if it is still there. | Record what happens. If it installs, see section 9. |
| 9 | Required release with unsynced records: open Home, tap the card. | "Required" tag on the card. The reminder opens once after app start. The tap gives "Sync first" with one button. |
| 10 | Refuse the notification permission on Android 13+, then update. | The update still installs. |
| 11 | Confirm on Android's screen. When the app is in front again, tap "Open install screen" at once if the layer still shows it. | The block stays until the app closes. Record what Android shows, and the seconds between the confirmation and "Installing". |
| 12 | In the confirm phase leave Android's screen with Home, wait 5 minutes, tap "Stop waiting". | Home, with "Install now". Android's screen is gone, or does nothing when tapped. |
| 13 | Lock-on release: restart the phone in flight mode, open the app. | Home is locked from the start. Sync, the card (with its lock line and "Sync now") and the side menu work; other tiles are dimmed with a pause icon; a tap on one shows the reason. |
| 14 | TalkBack on a locked tile. | It is read as disabled, with its name and the reason. |
| 15 | Production build under the lock: tap Sync right after Home opens (no service event yet), and again while a background sync runs. | The first tap syncs. The second shows "Sync in progress" (ruling P9). |
| 16 | Publish a release with the switch off. On a locked phone: "Check for updates"; on another, a restart; on a third, open Home again (side menu, Home). | All three unlock. |
| 17 | Locked phone: log out, log in as another user with zero unsynced records, update. | The update installs; the first user's records are still there afterwards. |
| 18 | Wi-Fi with no internet in the preparing phase. | The layer reaches waiting with "Back to Home", or shows "Stop waiting" after 5 minutes; after it, the card shows "Try again". |
| 19 | A role with no Sync tile, under the lock, with records waiting: tap "Sync now" on the card. | The records sync, and the update can then start. |
| 20 | Open a form, let a background check find a lock-on release, save the form, go back to Home. | The form saves; Home is locked on return. |

## 11. Build order of the first build

This is the record of the first build (commit 76d7b33f4). The build order of this change is in section 15.

After each step: `flutter analyze` clean and the tests of that step and all earlier steps green.

1. Manifest key and `isRequired`, with tests.
2. Publish script and its tests, with a dry run that stops at "Not confirmed. Nothing was published." and sends only GET requests.
3. Pure functions and controller: `requiredPhaseOf`, `mayContinueNow`, `requiredRecordsMessage`, then run, rules, Cancel, timer, reminder marks, with tests.
4. Layer, Back dispatcher and `lib/app.dart`, with tests.
5. Card: gate, tag, popups, `PopScope`, timer.
6. Mutation run and the per-test comparisons.
7. Phone checks.

## 12. Owner's rulings

The rulings are fixed, like the decisions of section 3.

**Given on 2026-12-17.**

| # | Question | Ruling |
| --- | --- | --- |
| 1 | Cancel during a download: may the download finish in the background, with nothing installed until a new tap? | Yes. Since ruling 7 there is no Cancel during a download, and "Back to Home" in waiting ends the restart (ruling 8). The one case left is a download still running after "Stop waiting" before the copy: it finishes in the background, as this ruling said. |
| 2 | A phone with a record that can never sync cannot take a required update. Is that right for the first version? | Yes, for required updates only. Normal updates keep "Update anyway". Keep the case as a note and review it once (section 13, item 1). Confirmed again under the lock on 2026-12-18, with the runbook of ruling P7. |
| 3 | On a shared phone, are another user's unsynced records ignored? | Yes. |
| 4 | How often does the reminder popup show? | Once per app start for each user. The tag is always on the card. |
| 5 | A Cancel in the app is unsafe once Android's install screen is open (section 6.3). Where does the worker cancel at that step? | On Android's own screen. Extended by ruling 7: the layer has no Cancel in any phase. A one-tap Cancel in the app through a native check is for later (section 13, item 17). |

**Given on 2026-12-18.**

| # | Question | Ruling |
| --- | --- | --- |
| 6 | Should a required release be able to lock Home, and how is it chosen? | Yes, built now. A manifest switch set per release by the publish script, not carried over. While locked, only Sync, the card and the side menu work (D8). No grace period, also offline. The switch is in the manifest, not in MDMS or a flow config. |
| 7 | Cancel in the app for a required update? | No, in any phase, lock on or off. Android's Cancel stays (D9). |
| 8 | What does the worker do when the connection is lost? | One button, "Back to Home". The card's "Try again" starts again later. No restart in the background. |
| 9 | What if a phase makes no progress? | "Stop waiting" after 5 minutes, in every phase but waiting, which has "Back to Home". |
| 10 | On production builds the Sync tile syncs only when the background service last allowed manual sync. Should it always sync while Home is locked? | Yes (section 6.9), with the guard of ruling P9. |
| 11 | A worker already in a flow when the lock starts can keep creating records without returning to Home. Accept, block new work screens, or close open screens? | Accept as a limit. Only Home locks; open screens and their loops go on until the worker returns to Home or the app restarts. |

**Defaults P1 to P10, confirmed by the owner on 2026-12-18** (the owner asked for the document with everything finalised and decided).

| # | Question | Ruling |
| --- | --- | --- |
| P1 | Which Home tiles stay usable while locked? | The main Sync tile (`syncDataLabel`) only. Stock sync, beneficiary ID download and Data Share are locked. |
| P2 | Texts for a locked tile and for the card | Tile: "Update required. Sync your records, then use the update card at the top of Home." Card: "Work on this phone is paused until it is updated. Sync your records, then use this card to update. To look for a newer release, open the menu and tap Check for updates." |
| P3 | A form open when the lock starts | Not closed; it can be finished and saved. |
| P4 | A 404 or "up to date" answer | Ends the lock (fail open), as it clears the saved update. **Changed on 2026-12-28:** a 404 or no record changes nothing on a phone that shows a release. "Up to date" still ends the lock. See [the table of the new design](app-updates.md#when-the-card-and-the-home-lock-change). |
| P5 | A release that can never install (checksum wrong, file missing, no space, install permission blocked) | The lock stays until a newer release reaches the phone. A lock-on release is never deleted; it is replaced by a newer release with the switch off. |
| P6 | A warning before the tap | "Once you start, the app stays on the update screen until the update installs. If the connection drops, you can go back to Home." on the card's required view and in the reminder. |
| P7 | A record that never syncs on a locked phone | First another user with zero unsynced records logs in on that phone (a connection is needed) and installs; the stuck record survives the update. Clear storage only as a last step, on the supervisor's decision. Ruling 2 is confirmed again. |
| P8 | The publish script with no terminal and no `LOCK_HOME` | The lock is off, as `REQUIRED` is, except that the script stops when the live release locks Home. |
| P9 | Ruling 10 while a background sync is running | While locked, the tile syncs unless the service's last event is `false` (a sync is running now, and "Sync in progress" is true). No event yet always syncs. |
| P10 | A role whose Home has no Sync tile | The card shows "Sync now" while Home is locked, under the same rule as the Sync tile, so every role can sync. |

Two items of the plan in `concepts_brief_lock_no_cancel.md` were dropped in review and are not built: starting the controller at app start, and a 10-minute limit on checks while locked (section 8 gives the reasons). The owner's request for the final document covers both.

No question is open.

## 13. Marked for later

The owner asked for one list of every case this design leaves for later, and to be reminded to review it. Nothing here is built by this design.

| # | Case | Where | What a later change would need |
| --- | --- | --- | --- |
| 1 | A record that can never sync stops a required update. A phone below N can then take no update at all; with the lock on, it cannot work. | Section 6.6 | A rule for rows the server keeps refusing: for example, a row refused with a client error K times is "stuck", kept and shown to the supervisor, and left out of the required-update count only (needs an attempt counter in `packages/sync_service`, and must not count network or server errors); or an in-app supervisor approval that runs the install the runbook of ruling P7 performs. Owner: review once. |
| 2 | "Stop waiting" while a download runs does not stop it. | Section 6.3 | A fix in `packages/digit_downloader` (close the stream after a pause; a pause before the service has the task) and a phone test. |
| 3 | The pause fault itself. No button uses pause, so no worker meets it. | Section 5.1 | Same fix as item 2. |
| 4 | An old Android confirmation screen may outlive the app and install over new records. Exists for normal updates too. | Section 9, phone check 8 | If the phone check shows it: native code drops this app's own install sessions when the updater starts. |
| 5 | A connection that closes part-way through the native download. | Section 4 | A native change in `BackgroundDownloadService.kt`. Under the layer it is covered only by "Stop waiting". |
| 6 | "Stop waiting" shows after a fixed 5 minutes, in every phase. | Section 6.4 | Ask Android whether the install session still exists (a native call); shorter times for phases that normally take seconds. |
| 7 | No time limit on the wait for a connection under the block. | Section 6.4 | A product decision on the limit. "Back to Home" is on that screen. |
| 8 | Nobody can see which phones have not taken a required update, or are locked. | Section 9 | A report to a server: one event per run (release, phases, end cause) and per lock change, without the user id. |
| 9 | No reminder while the app is closed. | Section 4 | A scheduled phone notification. |
| 10 | On a shared phone, another user's unsynced records are not counted. | Ruling 3 | A count over all users of the phone. |
| 11 | A published release cannot be made required, locked or unlocked afterwards. | Section 9 | A script mode that rewrites the live manifest. |
| 12 | Builds already in the field ignore N and the lock switch. | Section 9 | Nothing can change them. |
| 13 | Installer texts, the lock texts included, are English only. | Section 4 | Localization keys for the whole installer. |
| 14 | No host test mounts the card, so the card's lock line, "Sync now" and visibility while locked are phone checks only. | Section 8 | A way to give the card its controller, sync count and user in a test. |
| 15 | A normal release published within GitHub's delay after a required one can drop N, when both of GitHub's answers are stale. | Sections 6.2 and 9 | Read N from the releases the script lists itself, not from the download address. |
| 16 | A run ends with no message if Home's card is replaced while it runs. | Sections 6.5 and 9 | Give the controller its own count function, so the count does not depend on the card. |
| 17 | In the confirm phase the layer has no Cancel; the worker cancels on Android's screen. | Section 6.3, ruling 5 | A native call that tells whether Android dropped the install, asked after Android's own "finished" report, with phone checks on every supported Android version. To do if workers find the cancel on Android's screen confusing. |
| 18 | Home lock. Built by this design (D8, section 6.9); its defaults are rulings P1 to P10. | Section 6.9 | Nothing open. The row is kept so that its number stays. |
| 19 | "Back to Home" ends the automatic restart; the worker taps "Try again" when the connection is back. | Section 6.3, ruling 8 | Keep the restart going after the run ends, with nothing installing without a new tap. |
| 20 | A download held by a slow connection has no exit. | Section 6.4, D9 | Download the APK before the tap, through the existing `download` path that cannot install (for example only for lock-on releases, or only on unmetered networks), so the run covers only the count, the copy and the install. Needs a retry cap, deletion of superseded files, and a way for a tap to join a running download. |
| 21 | Locked-tile and card texts are not tested with real users. | Sections 6.7, 6.9 | Field feedback on the texts of rulings P2 and P6. |
| 22 | The Home help tour can point at a locked tile. | Section 6.9 | Skip locked tiles in the tour. |
| 23 | `start()`, the connection look-up, the permission read and the count have no time limit; after "Stop waiting" in checking the card waits for them. | Section 6.4 | Timeouts mapped to existing results: count → unknown ("records waiting"), connection → no internet, permission → allowed. |
| 24 | A lock-on release that the phone will refuse locks it until the APK is downloaded and checked. | Section 6.8 | Compare the manifest's signing certificate with the installed app's when the manifest is read, and do not lock on a mismatch; the APK check stays the authority for the install. |

## 14. As built (2026-12-17)

This is the record of the first build, commit 76d7b33f4. The phone checks of section 10 are not run.

**Where the code differs from draft 5**

| Draft 5 | As built | Why |
| --- | --- | --- |
| A `_stopped` field (rule 7) | No field. Each step checks that its run is still active after each `await`. | The same result in every case that can happen, and no flag whose reset can be forgotten. The two visible differences are in rule 7. |
| The install step needs a count of 0 "because the request says so" | The install step compares the count with 0 itself. | A request made by a normal "Update anyway" could carry an agreed count above 0 into a run when the saved copy of a release had no number and the server's copy has one. |
| The layer has no state | The layer keeps one value: what the app below last said about Back while Flutter could not pass it on. | After a cancel on Android's screen, Back on Home would close the app in place of sending it to the background. |
| `cancelRequiredUpdate()` does nothing with no phase | It ends the run. | A run with no phase showed "Checking for the latest version" with Cancel; that Cancel must work. No such state is known. |
| After a cancel on Android's screen the card shows "Install now" | It shows "Update cancelled" with "Try again". | That is the view for a cancelled install. |
| Button texts "Open install screen", "Stop waiting" | Shown as "Open Install Screen", "Stop Waiting". | The app's button widget writes every word with a capital. |
| A carried number is copied as read | With `REQUIRED=no` the script stops if the live number is not a build number up to this release's. | A hand-edited live manifest would be carried into every later release. |
| `REQUIRED` is read after the build | A wrong value stops before the build. | A typing mistake cost a 13-minute build. |
| The page's text is plain | The phase text is a live region. | A screen-reader user was not told when the phase changed. |

**Rule 6** (`openInstallConfirmation()` only under the block) is in the code, but no path reaches it while rule 5 holds: the end of a run drops the install that waits, in the same step. So no test can fail without it. It is kept as a second guard.

**Checks on the host.** App `test/installer`: 246 passed (115 from before the change, 0 of them changed, 131 new). `packages/digit_installer`: 104 passed (99 from before, 0 changed). Publish script: 50 passed. `flutter analyze` on `lib/installer`, `test/installer` and `lib/app.dart`: no new issue (12 old ones in `lib/app.dart`, 1 in `lib/installer/releases_page.dart`). Later fixes before the commit (a saved copy without N that gets N from the server; the reminder flag after a throw; the script's reading of N as written) brought the counts to 271, 106 and 66.

**Mutation check.** 143 one-line changes to the new code (manifest 4, decisions 20, controller 63, layer 32, script 24): 138 made a test fail. The first run missed 13; 8 of them got a test. The other 5 change nothing that can be seen:

- rule 6 (above);
- "confirmed" set while Android still waits: the confirm phase is decided before that value is read, and the next report sets it again;
- the "Stop waiting" timer left on in other phases: every report from the installer stops the timer first, and the phase leaves the copy only with a report or with the end of the run;
- the phase reads any release's request: a tap that acts drops an older request first, and the end of a run drops its own;
- the script's last self-check of the written number in `main`: no input makes it stop while the manifest writer is right.

**Code review** (three reviewers with fresh context). 0 Blocker, 0 Major. Fixed: the points in the table above, and missing tests. Not fixed, by decision:

- A tap that shares the request of a background check which then shows another release gets no message (rule 7).
- `FIRST_RELEASE=yes` with no manifest at the download address skips the "is the live release the newest" check. The person publishing set that switch.
- `REQUIRED` is a short name: a value left in the shell from an earlier run marks the next release. The summary line `Required` shows it before the typed confirmation.
- After the block, a text field that had the focus under it does not get the focus back by itself. Home has no text field.
- The reminder can show after the worker already tapped the card once (it is marked as seen only by its OK).
- A saved copy of a release without the number, with the number on the server: the download runs as a normal update; the install then follows the required rules (section 9).
- The existing test "a release refused after download is not offered again after a restart" fails at commit a449df882 when it is run alone, and now and then in a full run: it waits a fixed number of event-loop turns for a file delete. It is not changed here.

## 15. Change of 2026-12-18 (D8, D9)

**What changed in the design.** D8 and D9 added; D1, D2, D4 and D7 edited (section 3); goals 3, 5 and 6; rulings 6 to 11 and P1 to P10 (section 12); sections 6.1 (lock switch), 6.2 (items 8 to 10), 6.3 (exits), 6.4 (exits table, "Stop waiting" in every phase but waiting, the failure it sets, the download error handler, the fallback), 6.6 and 6.7 (lock texts, "Sync now"), 6.8 (lock cases), and the new 6.9. Sections 11 and 14 are the record of the first build.

**History of this change.**

- 2026-12-18: the Home lock was first added to section 13 as a later item (item 18).
- 2026-12-18: the owner moved it into the design and decided no Cancel in the app (briefs `concepts_brief_home_lock.md`, `concepts_brief_lock_no_cancel.md`).
- A three-model review of the first draft of this change found that a 404 or "up to date" answer would not have ended the lock (`_manifest` is never cleared), and that "Back to Home" did nothing with no phase. Both are fixed in section 6.9 and section 6.3. The owner answered its two questions: ruling 10 (Sync while locked) and ruling 11 (flows already open).
- The EGM review (stages 5 to 7; reports in the repo root) led to: no 10-minute limit on checks while locked; no controller start at app start; a failure set when "Stop waiting" ends a stuck preparing or verifying phase; "Sync now" on the card (ruling P10); the card shown whenever locked; the publishing rule that a lock-on release is never deleted; and items 20 to 24 of section 13.
- Earlier drafts of the first build, kept for reference: the stale-manifest check once compared the first entry of the releases list (order not documented); phase row 8 once covered `UpdateVerified` only (then "Try again" got "checking" with a Cancel during the copy); draft 1 proposed to skip rows flagged `nonRecoverableError` (that flag marks rows that clear by themselves).

**Build order.** Two commits, so the lock can be reverted on its own:

1. **No Cancel (D9).** `cancelRequiredUpdate` only in waiting or with no phase; the layer's exit set, fallback, `onBackToHome` and texts; "Stop waiting" in every phase but waiting, with the byte rule and the phase change, and the failure it sets in preparing and verifying; the `download()` error handler; the tests below repointed; new tests.
2. **Home lock (D8).** Manifest key and its tests; `isHomeLocked`, `tileLocked`, `manualSyncAllowed`; `_homeLocked`, `homeLock` and the early set in `_restoreSaved`; the `_check` condition; the card shown while locked, its lock line and "Sync now"; `LockedHomeTile` and the wrap in `home.dart`; the Sync tile's rule; the script and its tests.

**Build notes.**

- The byte rule: `_onState` compares the new `UpdateDownloading` bytes with the last report's before it assigns `_lastBytes` (`app_update_controller.dart:1139`) and before its call that stops the timer (`:1151`).
- Stopping the timer also sets `canStopWaiting` back to false (`:411-415`).
- The phase change needs a new private field holding the phase of the last notification.

Each commit: `flutter analyze` with no new issue; the per-test comparison against 76d7b33f4 (section 10); the mutation run; then the phone checks.

**Tests expected to change** (line numbers at 76d7b33f4; each `cancelRequiredUpdate()` call was checked). In `test/installer/app_update_controller_test.dart`, every test that ends a run with `cancelRequiredUpdate()` outside waiting ends it with `endRequiredRunUnlessUser('other-user')` instead, or changes its expectation:

- Cancel in checking: lines 1933, 1950, 1965, 1995, 2008, 2024.
- Cancel in preparing: 2041.
- Cancel in downloading: 2058, 3025, and the reminder test at 2603.
- Cancel in verifying: 2095, 2102, and 2119 (state `UpdateVerified` with `busy`, phase row 9).
- The layer group, Cancel used to end a run: 2695, 2720, 2759, 2832, 2894, 2955, 2982. The card group: 3332.
- The helper `installNowCard()` (1509-1515) cancels in verifying; the tests that use it (1630, 2096, 2122, 2187, 2200, 2211, 2230, 2377) change only through the helper.
- "is not offered while the file downloads or is verified" (line 2438) asserts `canStopWaiting` false in verifying after three times the quiet time; this change makes it true.

In `test/installer/required_update_layer_test.dart`: the `onCancel` parameter (line 49), the `texts` map with the waiting text (lines 58-71), the `withCancel` set (72-78), the per-phase tests (84-99), the test "Cancel calls back" (111-115), and the "Stop waiting" loop that covers only copying, confirm and installing (188-201).

Unchanged: the waiting test (2075), no Cancel in copying, confirm and installing (2134), no run (2163), and the D2 test (1529).

The "run still active" checks after each wait (`app_update_controller.dart:662`, `667`, `749`, `823`, `835`, `978`) are tested today only through Cancel. They are tested again through `endRequiredRunUnlessUser`, which ends a run in any phase.

**Results.** Not built.
