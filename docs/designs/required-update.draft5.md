# Required update for the in-app updater

* **Author:** amitverma-egov
* **Date:** 2026-12-17
* **Status:** built on 2026-12-17 (steps 1 to 6 of section 11; the phone checks of step 7 are not run). Section 14 lists where the code differs from draft 5 and what the code review found. The text below is draft 5, corrected where the build differs. History: Fixes from review rounds 1, 2 and 3 are applied (`goldfish_review_report.md`, repo root), and the owner's five rulings of 2026-12-17 are recorded (section 12). Round 3 was not clean: 0 Blocker and 9 Major findings after merging. All 30 merged findings are fixed in this draft except one part of one Nit, which was declined (the report says which). Draft 5 was not reviewed as a document; the code built from it was reviewed (section 14).
* **2026-12-18:** section 13 item 18 (Home lock) added and item 1 extended, on the owner's request; no design change.
* **Base:** branch `smc-mc-base-push-apk-updates`, commit a449df882 ("update in one tap").
* **Brainstorm record:** `concepts_brief_required_update.md` (repo root).

Short paths in this document: `lib/…` and `test/…` are under `apps/health_campaign_field_worker_app/`. Paths that start with `packages/` or `tools/` are from the repo root.

## 1. Problem

The field-worker app updates itself from a GitHub release. Every update is optional today. The worker taps "Update now"; if records are not synced, a popup offers "Update anyway".

Some releases fix a bug in logic, a bug that loses data, or a business rule. For those the owner wants a **required update**: the worker must sync first, cannot work while it runs, and is reminded until the phone is updated.

A required update is not a lock on the app. The owner decided that a worker who has not tapped "Update now", or who taps Cancel, works as usual. A Home lock for chosen releases is marked for later (section 13, item 18).

## 2. Terms

| Term | Meaning |
| --- | --- |
| Manifest | `manifest.json` on the latest GitHub release. The app reads only this one file. |
| Version code | The build number of an APK (`125` in `2.2.125+125`). It rises with every release. |
| N | The new manifest value `requiredBelowVersionCode`. |
| Required | An offered update is required on a phone when N is above the phone's installed version code. The code for this is `isRequired` (section 6.1). |
| `requiredNow` | The card shows a required update, and that release is not refused (section 6.3). The tag and the reminder use it. |
| Required run | One attempt at a required update, from the tap until it ends (section 6.3). |
| Blocked | A required run is active. The layer covers the app. |
| Layer | The full-screen widget `RequiredUpdateLayer`, drawn above the whole app while blocked. |
| Phase | One value of `RequiredPhase`: one row of the second table in section 6.4. An unqualified "state" of the update means an `UpdateState` of the installer; widget, form and sync state are named as such. |
| Unsynced records | The number from `SyncBloc.pendingSyncCount(userUuid)`: op-log rows of the logged-in user, of the record types listed in `getSyncCount` (`lib/data/sync_service_mapper.dart:111-157`), not yet sent, or sent and not yet confirmed by the server. Complaints, user locations and user actions count only until they are sent. |
| Card | The update card on Home (`lib/installer/installer_card.dart`). |
| Controller | `AppUpdateController` (`lib/installer/app_update_controller.dart`), one object for the life of the app process. |
| Refused | The APK of a release was checked on this phone and belongs to another app, signing key, server or tenant (`isRefused`, `app_update_controller.dart:261-264`). The card shows today's refusal view. |
| Results | "busy", "skipped", "records waiting" and "done" are values of `UpdateOutcome`, which `runAction` and the update checks return (`UpdateOutcome.busy`, `.skipped`, `.recordsWaiting`, `.done`). |
| `readyToContinue` | An existing getter of the controller: the file is verified and `_request` is for that release, so the card may start the install step (`app_update_controller.dart:224-231`). |

## 3. Owner's decisions and how each is checked

The decisions are fixed. The checks are the author's. The names used in the checks are defined in sections 5 and 6; the rulings are in section 12.

| # | Decision | Acceptance check |
| --- | --- | --- |
| D1 | Normal updates stay exactly as today. | All 115 tests under `test/installer/`, all tests of `packages/digit_installer`, and all cases in `tools/test/github_publish_test.sh` pass with no edit to an existing test body. Shared helpers of the publish tests and of the controller tests get additions (sections 6.2 and 7). |
| D2 | Before the tap, and after Cancel, the worker works as usual. | Controller tests: a required update on the card with no tap leaves `blocked` false. `blocked` is false before `cancelRequiredUpdate()` returns. |
| D3 | A required update starts only from Home, with zero unsynced records. No "Update anyway". | Controller tests: with a count of 1, or an unknown count, every action that can end in an install returns "records waiting", downloads nothing and installs nothing; `updateAnyway` and `installAnyway` do nothing for a required update. A search shows that only `InstallerCard` calls `runAction` with `update`, `install` or `retry`. |
| D4 | From the tap until Android starts installing, the app is blocked. Cancel ends the block. | Layer widget test: while blocked, a tap on a button under the layer does nothing. Controller tests: Cancel in each phase of section 6.4 that has a Cancel ends the block; in the confirm phase a cancel on Android's own screen ends it (ruling 5). |
| D5 | Download and install are one tap. | Controller test: tap, the download ends, `readyToContinue` is true while blocked, and the install step calls `install()` once with no second tap. Unit test of the card's gate `mayContinueNow`. |
| D6 | Until the phone is updated, the app reminds the worker. | Controller tests: `requiredNow` is true in every state of a required update except a refused release; `reminderDue` is true for a user, in the states of section 6.7, until `markReminded` for that user. The tag and the popup on the card are checked on the phone (section 10). |
| D7 | No data loss; no change to existing flows. | No data loss: the D3 tests, and a layer widget test in which a child with its own state keeps that state when `blocked` goes true and back to false. No change: per-test comparison against a449df882 with 0 existing verdicts changed, and `git diff --name-only a449df882` lists only files of section 7 and documents (`docs/`, and the review report and the briefs in the repo root, if they are committed), apart from the five local files that are never committed (`lib/pages/login.dart`, `lib/blocs/project/project.dart`, `lib/widgets/stock_balance/stock_balance_card.dart`, `pubspec.yaml`, `pubspec.lock`). |

## 4. Goals and non-goals

**Goals**

1. A release can be marked required for every build below a version code, and the mark survives later normal releases.
2. For a required update: zero unsynced records at the tap and again at the install, on every button that can install.
3. For a required update: the app is blocked while it runs, with Cancel.
4. A reminder on Home and a "Required" tag on the card.

**Non-goals**

- Locking the app until the worker updates. A Home lock switched on per release is marked for later (section 13, item 18).
- A phone notification while the app is closed.
- Telling a server which phones have not updated.
- Enforcing anything on builds already in the field (section 9).
- Stopping a download. Cancel ends the block; the download finishes in the background (section 6.3; ruling 1).
- A way round the zero-records rule for a record that can never sync (section 6.6; ruling 2; marked for later, section 13).
- A Cancel button in the app while Android's install screen waits. The worker cancels on that screen (section 6.3; ruling 5; marked for later, section 13).
- Translating installer texts. The whole installer is English today.
- Marking an already published release as required (section 9).
- The "All releases" page. No screen opens it today.
- Fixing the native download's handling of a connection that closes part-way (`packages/digit_downloader/android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt:619-633`). It exists today and is a separate change.

## 5. What exists today

- `runAction(action, …)` in the controller handles every tap that downloads or installs: internet check, a fresh manifest request (up to 15 s), then `_perform`. "Open install screen", "Cancel install" and "Open settings" do not go through it.
- "Update now" (`UpdateAction.update`) checks the install permission and the unsynced count, then starts the download. The controller keeps a private record of the tap, `_request` (release key, user, agreed count).
- When the file is verified, the **card** starts the install (`UpdateAction.continueUpdate`), but only when Home is the top screen and the app is in the foreground (`routeChainIsCurrent`, `installer_card.dart:51-83`). It looks once a second while an install waits.
- `_request` is dropped at the start of the install step and on every failure that does not restart by itself (`app_update_controller.dart:443-448`, `646-649`).
- A dropped download restarts by itself up to 3 times. The restart is marked as waiting at once (`_resumePending`); its timer starts only when a connection exists or comes back (`app_update_controller.dart:654-675`).
- "Install now", and "Try again" after a failed install, reach an install without `_request`. "Resume download", and "Try again" after a failed download, send `update` and set a new `_request`. All of them can reach the "anyway" popup.
- `continueAllowedFor(userId)` (`app_update_controller.dart:250-257`): the card asks it before each install step (`installer_card.dart:67`). For any user but the one who tapped, or for no user, it drops `_request` and notifies.
- With unsynced records, the popup offers "Update anyway" / "Install anyway" (`installer_card.dart:150-183`).
- The install closes the app. Android shows an "Update installed, tap to reopen" notification when notifications are allowed; otherwise the worker opens the app from its icon.
- `UpdateManifest.mandatory` exists; the card shows a "Required" tag for it in one view only (`installer_card.dart:649-652`). `tools/github_publish.sh:201` always writes `false`.
- No app code calls `pauseDownload` or `cancelDownload`. Review round 1 found that a pause leaves the native download stream open (`packages/digit_downloader/lib/src/engine/native_background_bridge.dart:48-55`), so a later "Resume download" would receive every event twice and "Install now" could wait for ever. This design does not use pause.

## 6. Design

### 6.1 Manifest and the "required" rule

- New optional key in `UpdateManifest` (`packages/digit_installer/lib/src/models/update_manifest.dart`): `requiredBelowVersionCode`.
- It is read leniently: `raw is int && raw > 0 ? raw : null`. A wrong type means "not set". The current hard casts would make a wrong type look like "server not reached" and stop every update.
- `toJson` writes it when set. The saved update is this JSON, so the value survives an app restart.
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

- The controller's build number is `int.tryParse(buildNumber) ?? 1` today (`app_update_controller.dart:278`). The required rule uses a new private getter `_buildOrNull` (`int.tryParse(…)` with no default), so an unreadable build number is "not required", not "below every N".
- New builds do not read `mandatory`. The tag at `installer_card.dart:649-652` is removed; the card's header shows the tag from `requiredNow` (section 6.7).

### 6.2 Publish script

`tools/github_publish.sh` writes the manifest from a template and copies nothing from the live one. Changes:

1. **Read the live values.** Five globals get an empty first value beside `RELEASE_ID=""` (the script runs with `set -u`): `LIVE_REQUIRED_BELOW`, `LIVE_VERSION`, `LIVE_VERSION_CODE`, `NEWEST_TAG`, and `REQUIRED_BELOW` (the N of item 4). In `check_against_live`, after the `case` on the HTTP code (so only for HTTP 200) and before the "no identity fields" return, the three `LIVE_*` values are set from the live manifest: `json_number requiredBelowVersionCode`, `json_string version`, `json_number versionCode`. With no live manifest (`FIRST_RELEASE=yes`, where the function returns at `tools/github_publish.sh:147-150`) they stay empty, and so does `NEWEST_TAG`.
2. **Stop on a stale live manifest.** GitHub can serve the old `/latest` manifest for a while after a publish (the script says so at `tools/github_publish.sh:295-306`). A normal release published in that time would read the older manifest and drop N. New function `check_live_is_newest`, called in `main` after `check_against_live`. When `LIVE_VERSION` is set, it asks GitHub's API for the latest release (`GET $API/repos/$APK_REPO/releases/latest`) and sets the global `NEWEST_TAG` to its `tag_name`. Any answer but HTTP 200 stops the script with "Could not read GitHub's latest release (HTTP <code>). Nothing was published." If `NEWEST_TAG` is not `v$LIVE_VERSION` it stops: "The download address serves v… but GitHub's latest release is …. Wait a minute and run again."
   - Draft 3 compared with the first entry of the releases list. Review round 2 showed that the order of that list is not documented and can tie when every tag is on one commit, and that the existing tests serve an empty list. The "latest" release is the one the script itself marks (`make_latest`, `tools/github_publish.sh:290`).
   - That the API answer is fresh while the download address is stale is INFERRED. It is checked in the dry run of section 11, and the summary of item 6 of this list shows both values to the publisher.
3. **Ask once.** Two new functions, called in `main` after `check_tag_free` and before `write_manifest`:
   - `required_choice ANSWER` is pure. It prints `yes` for `y`, `Y`, `yes`; `no` for empty, `n`, `N`, `no`; `clear` for `clear`. Anything else stops the script. Its caller uses a plain assignment (`choice=$(required_choice "$answer")`, not `local choice=$(…)`, which would hide the stop).
   - `ask_required` gets the answer, passes it to `required_choice`, and sets `REQUIRED_BELOW` by item 4. The answer is the value of `REQUIRED` when it is set and not empty; else, when stdin is a terminal, the reply to the prompt "Is this release required for every older build? [y/N]" (`read -r -p … answer || answer=""`, so the end of input counts as empty); else empty.
4. **Work out N (`REQUIRED_BELOW`).** Yes: N = this APK's version code. No: N = `LIVE_REQUIRED_BELOW`, or empty when that is empty. Clear: empty; it is the way back from a wrong "yes".
5. **Write.** When `REQUIRED_BELOW` is set, `write_manifest` writes the line `  "requiredBelowVersionCode": N,` directly after the `"mandatory"` line, and `"mandatory": true`. When it is empty the line is left out and `"mandatory"` is `false`, as today. `"publishedCertSha256"` stays the last key. Builds in the field show their old tag for `mandatory`.
6. **Show.** The confirm summary gets three lines before any upload: `Live now` (version and version code, or `none`), `Newest release` (`${NEWEST_TAG:-none}`) and `Required`. The `Required` text: yes gives "for builds below <APK code>"; no with a live N gives "for builds below <live N>"; no without one gives "no"; clear with a live N gives "no (requirement below <live N> removed)"; clear without one gives "no".
7. **Read back.** New function `check_required_written FILE EXPECTED`, called after `write_manifest`: reads the key from the written file and stops if it differs. It is tested by sourcing the script, as `test_env_value_parsing` does. In a sourced test, a call that must stop runs in its own `( … )`, because the stop is `exit 1`.

The publisher never types a number. Pressing Enter keeps an earlier requirement.

Test helpers in `tools/test/github_publish_test.sh`:

- `setup_case` exports `REQUIRED=no`, so no existing case waits at the new prompt, and writes a fixture `latest.json` with `"tag_name": "v2.2.113"`, the version of the live fixture.
- `rules_happy` gets one rule for the new request: `GET|api.github.com/repos/egov/hcm-releases/releases/latest|200|latest.json`. This pattern matches only the API call, so its position in the list does not matter. The fake `curl` takes the first rule whose text is in the URL, and the short text `releases/latest` is also in the manifest's URL (`tools/test/github_publish_test.sh:38`, `113`). So every new case uses the full pattern, in `rule_first` and in `called`.
- No existing test function is edited.

### 6.3 The required run

New private fields in the controller. The run is separate from `_request`, because `_request` is dropped when the install starts.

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

New public members, used by the layer, the card and `lib/app.dart`:

| Member | Use |
| --- | --- |
| `bool get blocked` | The layer and the Back handling follow it. |
| `bool get requiredNow` | The card's tag, its one-button popup and the reminder (sections 6.6 and 6.7). |
| `RequiredPhase? get requiredPhase` | The layer's text and buttons (section 6.4). |
| `bool get canStopWaiting` | The layer shows "Stop waiting" (section 6.4). |
| `void cancelRequiredUpdate()` | Cancel on the layer. |
| `void stopWaitingForInstall()` | "Stop waiting" on the layer. |
| `void endRequiredRunUnlessUser(String? userId)` | Called from `lib/app.dart` when the logged-in user changes. |
| `bool reminderDue(String? userId)`, `void markReminded(String userId)` | The reminder popup (section 6.7). |

**Start.** A run starts in `runAction` when all of these hold: the action is `update`, `install` or `retry`; `isRequired(tap, _buildOrNull)` for the manifest of the tap (`shownAtTap ?? _manifest`); a user id was passed; and today's guards pass (the installer exists, and neither `_busy` nor `_working` is set).

- For such a tap, `runAction` checks the guards with no `await`, then sets `_requiredRun` and `_busy` and notifies, and only then awaits `start()`, inside its `try/finally`. Today `await start()` comes first. It is normally finished before a button shows (`app_update_controller.dart:321-327`), but it can still be pending for seconds when Home is rebuilt while the saved file is checked (`app_update_controller.dart:349`); a worker could open a form in that time and then be blocked on it. The installer guard cannot fail for a real tap, because the installer is attached before any button shows.
- Every other tap keeps today's order of statements.
- A guard that fails returns today's result ("busy" or "skipped") and starts no run.
- A required tap with no user id starts no run and returns "records waiting" with an unknown count, right after the guards: before the internet check, and without setting `_busy`.

**End.** One function, `_endRequiredRun()`: drops `_request` (this also stops the automatic restart), clears `_requiredRun`, `_installCalled` and `_confirmed`, stops the "Stop waiting" timer, and notifies. It never stops a download. Because `_request` is gone, nothing new installs after a run ends without a new tap; an install already handed to Android (the copying, confirm or installing phase) can still finish. If an install waits on Android's screen when the run ends (`installer.waitingForInstallConfirmation`, `packages/digit_installer/lib/src/digit_installer.dart:382`), it also calls `cancelInstall()`, without waiting for the answer (rule 5). The rules are listed below, under "Rules for a required manifest".

| Cause | What the worker sees next |
| --- | --- |
| Cancel on the layer | Home. The card shows its state (section 6.4). |
| A check at the tap refuses: no internet, server not reached, another, older or no release on the server, install permission off, unsynced records, unknown count, or a background check from before the tap that is still working ("busy") | Home, with today's message for that cause. For records: the popup of section 6.6. |
| A failure that does not restart by itself, including the fourth drop after 3 restarts | Home. The card shows today's failure view and "Try again". |
| The install step cannot confirm the release: no internet, server not reached, another release or none on the server | Home, with today's message for that cause. The card shows "Install now", or what the server offers now. |
| The count at install time is not zero, or unknown | Home, popup of section 6.6. |
| The logged-in user is not the user who tapped | The login screen when no one is logged in, else Home. A download goes on. An install that waits on Android's screen is dropped (rule 5). Nothing new installs without a new tap; an install the worker already confirmed can still finish. |
| Android reports an install failure, or the worker cancels on Android's screen | Home. The card shows today's view. |
| "Stop waiting" | Home. The card shows "Installing", or "Install now" with its button off until the install call returns. Android may still finish the install and close the app. |
| Success | Android closes the app. |

A background check that starts during a run cannot end it. `_check` returns "busy" while a tap or the installer works, and "skipped" while an update is on the card (`app_update_controller.dart:398-401`); in both cases it sends no request. One case is different: a background check already running at the tap. The card starts one when Home opens (`installer_card.dart:39`), and the tap shares its request (`app_update_controller.dart:410-415`). If that check then looks for the file on disk, the tap finds `_working` set and returns "busy" (`app_update_controller.dart:461`); or the check shows another release. The run ends, nothing installs, and the worker taps again. "Check for updates" in the side menu is under the layer.

Every message in this table is shown by the card, from the value its own `runAction` call returns, exactly as today (`installer_card.dart:107-147`). The card makes every call, including the install step (section 6.5), so no result needs a new route to the worker.

**Rule: a run is active only while something moves.** The controller overrides `notifyListeners()`. Before it notifies, it works out the phase (section 6.4). If no phase applies, or the controller's manifest (`_manifest`) is no longer the run's release, it clears the run there, with the steps of `_endRequiredRun()` but no second notification, and then notifies once. `_endRequiredRun()` called from elsewhere clears first and then notifies, so the override finds no run. The existing inputs of the phase notify today. Three changes of `_request` do not notify at once (`app_update_controller.dart:466`, `530`, `591`); they happen while `_busy` is set, which keeps a phase, and the tap's own end notifies. The new flag `_installCalled` notifies by rule 8.

**Rules for a required manifest.** They are in the controller, so no button and no caller can skip them. For a tap, "a required manifest" means `isRequired` for the manifest of the tap. On a path with no tap (the card's install step, an installer state that arrives, `openInstallConfirmation()`), it means `isRequired(_manifest, _buildOrNull)`. For any other manifest the rules do nothing.

1. A download started by `update`, `install` or `retry`, and `install()`, are called only while `blocked`. The check and the call have no `await` between them, and the check comes before `_request` is set. A step that finds its run ended returns "skipped" and does nothing. No new run can start while such a step is pending, because `_busy` is still set and the card's buttons are off.
2. The count must be 0 before a download started by `update`, `install` or `retry`, and again before `install()` (section 6.6). The install step compares the count with 0 itself; it does not use the count an older request agreed to (code review, section 14).
3. `continueUpdate` does nothing unless `blocked`. It returns "skipped" after today's drop of `_request` at the top of `runAction` (`app_update_controller.dart:443-448`), and notifies, so a request left without a run is gone and the card's timer stops asking. (A request can be left without a run: a normal one-tap update of a release that the phone restored from its saved copy can turn required when the file is verified, section 9.) Today's branch that puts `_request` back when the install may not start yet (`app_update_controller.dart:529-532`) does so only while `blocked`.
4. `updateAnyway` and `installAnyway` return "skipped" right after the guards, before anything is changed.
5. For a required manifest, Android's confirmation wait (`UpdateInstalling(waitingForUser: true)`) with no active run is dropped. The controller calls `cancelInstall()` when that state arrives while no run is active, and `_endRequiredRun()` calls it when a run ends while an install waits. This covers "Stop waiting" and a user change, during the copy and on Android's screen. `cancelInstall()` reports no failure: the package swallows every error of the drop and always goes back to the verified file, "Install now" (`packages/digit_installer/lib/src/digit_installer.dart:407-434`, `InstallSessionManager.kt:171-180`). If Android did not drop the session, the app gets no signal.
6. `openInstallConfirmation()` does nothing for a required manifest unless `blocked`. Today it has no check at all (`app_update_controller.dart:482-484`), so "Open install screen" on the card could reopen Android's screen after a run ended, with records saved since.
7. After Cancel, "Stop waiting" or a user change, the action that was running does nothing more. As built there is no `_stopped` field. Every step of a required tap checks "is the run still active" (`required && !blocked`) after each `await` (connection look-up, server check, permission, count, the install call) and returns "skipped". This is the same test as `_stopped` in every case that can happen, because a new run cannot start while the old tap is pending: `_busy` is set until that tap ends. So no "Sync first" popup, no "Permission needed" view and no message of that tap shows after Cancel. A run that ends by the action's own finding (no internet, another release, records) returns that finding first, so its message still shows. Two known differences from draft 5: a Cancel in the few milliseconds in which a newer release is put on the card can still show the "newer version" message; and a tap that shares the request of a background check which then shows another release returns "skipped" with no message (the card changes; nothing installs).
8. Every `install()` call for a required manifest goes through one private function, called `_installRequired` here. `install()` is called in four places today: `app_update_controller.dart:507` (`updateAnyway`), `539` (the install step), `562` (`installAnyway`), and `716`, where `_installWhenSynced` passes `installer.install` as a function to the public `installWhenSynced`. Rule 4 closes 507 and 562. For a required manifest, 539 calls the wrapper and 716 passes the wrapper in place of `installer.install`; `installWhenSynced` itself has its own tests and is not changed. The wrapper, in order and with no `await` between: checks `blocked`, sets `_installCalled`, notifies, calls `install()`. It clears `_installCalled` in a `finally`. If `install()` throws, the wrapper ends the run and the error goes on to the caller as today. A wrapper that finds its run ended does nothing; through 716 the action then returns "skipped" and the card shows no message, which is right, because only Cancel, "Stop waiting" or a user change can end a run between the count and the call (rule 7). The notification moves the layer to "Preparing to install", with no Cancel, before the package reads the permission and the file. A normal update calls `install()` as today.

**Cancel.** `cancelRequiredUpdate()` is synchronous. It does nothing while the phase is copying, confirm or installing: the layer shows no Cancel there, and this guards a tap that lands on a frame not yet rebuilt. Otherwise it ends the run, so the layer is gone in the same frame.

**No Cancel in the confirm phase (ruling 5).** The app learns that the worker confirmed only from the first install progress above 0.8 of Android's session (`packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallSessionManager.kt:49-57`, `217-240`; `packages/digit_installer/lib/src/digit_installer.dart:334-341`). Until that report the state still says "waiting for the worker". A Cancel on the layer in that gap would end the block while Android installs, and the app would then close over whatever the worker opened. `cancelInstall()` cannot tell either (rule 5). Review round 3 found this; how long the gap lasts on a phone is not measured. So in the confirm phase the worker cancels on Android's own screen, which knows whether they confirmed:

- Android's screen is normally in front, with its own Cancel. If the worker left it, "Open install screen" on the layer brings it back.
- A cancel there is reported as a cancelled install, and the run ends (table above).
- If Android dropped the session meanwhile, "Open install screen" ends the install with today's "The install was stopped. Try again." (`packages/digit_installer/lib/src/digit_installer.dart:384-403`), and the run ends.
- "Stop waiting" covers this phase too (section 6.4).

Cancel does not stop a download (ruling 1). The download goes on in the background, as a normal update's download does today, and ends at "Install now". If it drops after Cancel it does not restart by itself, because `_request` is gone (`app_update_controller.dart:638-640`); the card then shows "Try again". The bytes are not wasted: a required update must be installed in the end.

### 6.4 Phases, and what Cancel does

One pure function in `update_decisions.dart`:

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
- Row 8 covers the time between the `install()` call and its first state, whatever the state was: `UpdateVerified` for "Install now" and the card's install step, `UpdateFailed` for "Try again" after a failed install (`app_update_controller.dart:242-245`, `546-548`). In that time the package reads the permission, may ask for the notification permission, and reads the file (`packages/digit_installer/lib/src/digit_installer.dart:291-315`). The row is above rows 9 to 12, so no Cancel shows then. Draft 3 had this row for `UpdateVerified` only; review round 2 showed that "Try again" then got "checking" with a Cancel during the copy.
- Row 7: `UpdateInstalled` is not expected when the app updates itself: Android ends the app's process before the result can be delivered (INFERRED; the path exists at `packages/digit_installer/lib/src/digit_installer.dart:342-343`). The row is kept as a guard: if the state arrives, the layer stays.
- `_installCalled` is set and cleared by rule 8 of section 6.3. `_confirmed` is set in `_onState` when `UpdateInstalling` without `waitingForUser` follows `UpdateInstalling(waitingForUser: true)`, and cleared by any state that is not `UpdateInstalling`.
- The controller passes `runRequested: _request != null && _request?.key == _requiredRun?.key` and `resumePending: _resumePending`. The existing public getters `updateRequested` (true for any release) and `resumingByItself` are not changed.

| Phase | Layer shows | Cancel | Card after Cancel |
| --- | --- | --- | --- |
| checking | "Checking for the latest version" | Yes | "Checking for the latest version" until the server answers (up to 15 s; the card's buttons are off in that time), then the button the card had before the tap. Nothing downloads. |
| preparing | "Preparing download" | Yes | "Preparing download", "Downloading", then "Install now". |
| downloading | Progress bar and percent | Yes | "Downloading", then "Install now". |
| waiting | "The download stopped. It continues by itself when the connection works again. Tap Cancel to keep working." | Yes | Today's failure view and "Try again". |
| verifying | "Checking the update" | Yes | "Install now". |
| copying | "Preparing to install" | No | |
| confirm | "Confirm the install on the Android screen. To cancel, tap Cancel on that screen.", button "Open install screen" | No (ruling 5) | |
| installing | "Installing. The app will close." | No | |

- **Copying has no Cancel.** Android opens its confirmation screen from native code before Dart learns of it (`packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallResultReceiver.kt:43-52`). A worker unblocked during the copy could get that screen over a form. The copy takes seconds. In the next phase, confirm, the worker cancels on Android's screen.
- **Confirm has no Cancel on the layer** (ruling 5). The reason is in section 6.3, "No Cancel in the confirm phase".
- **Installing has no Cancel.** Once the worker confirms on Android's screen, nothing can stop the install.
- **"Stop waiting".** While the phase is copying, confirm or installing, the controller runs a timer of 5 minutes. `AppUpdateController.test` takes `Duration? stopWaitingAfter`, so a test passes a short real time, as the tests do today for `resumeDelays`. Every installer state sets `canStopWaiting` to false and restarts the timer. When it fires, `canStopWaiting` is true and the layer shows the button with the text "The install may still finish and close the app. Do not start a form. If nothing happens, close the app and open it again." The button calls `stopWaitingForInstall()`, which does nothing unless `canStopWaiting`, and else ends the run. The timer is in the controller, because the layer can be rebuilt at any time.
- **Waiting.** With no connection at all, the waiting phase does not end by itself: the restart's timer starts only when a connection comes back. The phase also shows during the restart's delay with a connection (5, 15 or 30 s), and after a server error that restarts (`update_decisions.dart:150-158`); the layer's text fits all three. The worker is never held there, because Cancel is on that screen.
- The first two sentences of the waiting text are the same as in the card's `resumingByItselfMessage` (`installer_card.dart:815-817`). That constant ends with "Tap Try again to continue now", which is wrong under the layer, so it is not reused, and it is not changed.

### 6.5 The layer, the install trigger, Back, and user change

**Where.** `MaterialApp.router(builder:)` in `lib/app.dart:409`. It is the only place above the root navigator, the side menu and every popup. New file `lib/installer/required_update_layer.dart` with three public classes:

- `RequiredUpdateLayer({required AppUpdateController controller, required Widget child})`. In `lib/app.dart` it wraps what the builder returns today, in both branches (the environment `Banner` included). Its only state is for the Back report after a run ("Back key", below). It always builds the same shape: a `Stack` with `child` (wrapped in `IgnorePointer`, `ExcludeFocus` and `ExcludeSemantics`, whose flags follow `blocked`) and the page, which is an empty box when not blocked. A shape that changes with `blocked` would rebuild the whole app at the tap and lose form and sync state.
- `RequiredUpdatePage({required RequiredPhase phase, double? progress, required bool canStopWaiting, required VoidCallback onCancel, required VoidCallback onOpenInstallScreen, required VoidCallback onStopWaiting})`: the page, built from plain values. It has its own `Material`. It has no `Navigator` above it, so it uses no toast and no popup.
- `RequiredUpdateBackDispatcher({required bool Function() isBlocked})` (below). It takes a function, not the controller, so its test needs no controller.

Existing code closes "the top screen" of the root navigator in at least 19 places (`lib/pages/authenticated.dart:124-658`, `lib/pages/home.dart:1537-1930`); several of them run with no tap. None can close the layer, and none is changed.

**Install trigger.** The card keeps the trigger it has today; only its gate changes. New pure function in `update_decisions.dart`:

```dart
/// Whether the card may start the install step now. A normal update waits
/// for Home to be on screen. A required one is under the layer, so a popup
/// that opened unseen ("No internet", "Sync failed") must not stop it.
bool mayContinueNow({required bool blocked, required bool resumed, required bool homeOnScreen}) =>
    blocked ? resumed : homeOnScreen;
```

- `_tryContinue` and its `mayInstallNow` callback use it. `resumed` is the app's lifecycle state: Android does not open its confirmation screen for an app in the background.
- The card passes its own count function and user id, and receives the result, as today.
- Limit: the trigger and the count need the card in the widget tree. A run starts on Home and the layer stops the worker from leaving it, so the card is there. If some code replaced Home's card during a run, the old card's count would fail (`installer_card.dart:95-96`) and the controller would read it as unknown (`app_update_controller.dart:619-626`). The run would end, and the old card, no longer on screen, would show no popup (`installer_card.dart:115`). The worker would see Home with the card and tap again. If Home were removed and not put back, the layer would stay on "Checking the update" with Cancel. No such path is known; this is not verified for every background job (section 9).

**Back key.** Three parts, all needed:

- `RequiredUpdateBackDispatcher` extends `RootBackButtonDispatcher`. Its `didPopRoute()` returns `SynchronousFuture(true)` while `isBlocked()`; otherwise it returns `super.didPopRoute()`. `lib/app.dart` keeps one instance, built with `() => AppUpdateController.instance.blocked`, and passes it as `backButtonDispatcher:` of `MaterialApp.router` (today the default `RootBackButtonDispatcher` is used). Back is then consumed before any screen or popup sees it. Without this, Back would close a popup that opened unseen under the layer, and the "No internet" code would later close one more screen (`lib/pages/authenticated.dart:135-139`).
- The card wraps everything its builder returns in `PopScope(canPop: !controller.blocked)`, the empty box of a hidden card included (`installer_card.dart:192-194`). A `PopScope` only around the visible card would leave the tree while still blocked when the tap's check finds the release refused, and nothing would work the value out again at the end of the run. The app sets `android:enableOnBackInvokedCallback="true"` (`android/app/src/main/AndroidManifest.xml:54`), so on Android 13+ Back reaches Flutter only while Flutter has told Android that it handles Back. The `PopScope` makes Flutter say so at the tap, and makes it work out the true value again when the run ends. The same pattern is used at `lib/pages/boundary_selection.dart:118`. Limit: Flutter drops this report while the app is not in the foreground state (`packages/flutter/lib/src/widgets/app.dart:1375-1379`), so a run that ends while Android's dialog is in front can keep "Flutter handles Back". Back on Home then reaches Flutter, which ends the activity when nothing can be closed, where Android would have gone to its home screen. The next screen change corrects it. INFERRED; phone check 5. As built, the layer closes this gap: after it has forced "Flutter handles Back", it keeps the value that the app below reports while Flutter drops reports, and sends it to Android when the app is in front again (host tests in the group "required update layer"). If the app below reports nothing after the run (Home's card was removed), nothing is sent; that case stays as described.
- The layer wraps `child` in a `NotificationListener<NavigationNotification>`. While `blocked` it calls `SystemNavigator.setFrameworkHandlesBack(true)` and stops the notification. When not blocked it lets the notification pass, as today. Reason, read in the Flutter 3.22.2 source: the card's `PopScope` belongs to Home's route, in a nested navigator. When a popup of the root navigator that opened under the layer is closed by code, the root navigator reports from its own top route, which does not hold the card's `PopScope` (`packages/flutter/lib/src/widgets/navigator.dart:3515-3527`), and Flutter tells Android that it no longer handles Back (`packages/flutter/lib/src/widgets/app.dart:1373-1385`). The next Back would send the app to the background.

That this holds on real phones is INFERRED. It is a phone check (section 10); the dispatcher and the listener have host tests.

**User change.** `lib/app.dart` already has a `BlocListener<AuthBloc, AuthState>` that reads the logged-in user's id (`lib/app.dart:187-206`). It gets one more call, and no second listener is added: `AppUpdateController.instance.endRequiredRunUnlessUser(id)`, with `authState.userModel.uuid` for `AuthAuthenticatedState` and `null` for every other state. `endRequiredRunUnlessUser` does nothing when no run is active or the id is the run's user; else it ends the run. While a user is logged in, `AuthBloc` leaves the authenticated state only at a logout (`lib/blocs/auth/auth.dart`; read by a reviewer in round 3, not re-read by the author), so the call does not end a run for an unchanged user. The existing `continueAllowedFor` (section 5) stays as it is: for another user it drops `_request`, and the override of section 6.3 then ends the run, because nothing moves.

### 6.6 Rules on every button

For a required manifest (`isRequired` for the manifest of the tap):

| Action | Today | Required update |
| --- | --- | --- |
| `update` ("Update now", "Resume download", "Try again" after a failed download) | Count; popup with "Update anyway" | Count must be 0 before the download, else "records waiting". Today's `_startUpdate(askFirst: true)` already does this. When the file is already verified, or an install failed with the file kept, `update` goes straight to the install with the count, as today (`app_update_controller.dart:505-510`), through rule 8. |
| `install` ("Install now") | Checks or fetches the file, then counts; popup with "Install anyway" | File verified: the count must be 0, else "records waiting"; then `install()` through rule 8. File not verified yet (on disk and unchecked, or gone): the same path as `update`. So the count comes before the file is checked or fetched, a drop restarts by itself, and the card's install step installs. Today's awaited `download()` (`app_update_controller.dart:551-557`) is not used for a required manifest: it sets no `_request`, so a drop would not restart, and it would keep the card's buttons off after Cancel until the download ends. |
| `retry` ("Try again" after a failed install) | Installs when the count is 0; when the file is gone, downloads with no count | Installs when the count is 0. When the file is gone it runs the same path as `update`. |
| `continueUpdate` (the card's install step) | Installs when the count is not above the agreed count | Needs `blocked`. Count must be 0. |
| `updateAnyway`, `installAnyway` | Download or install with the count the worker agreed to | Return "skipped" (rule 4 of section 6.3). The popup for a required update has no button that sends them. |
| `download` (no button sends it; tests only) | Downloads only | Unchanged. It starts no run and cannot install. |
| "Open install screen" (card and layer; not through `runAction`) | Reopens Android's screen. No check. | Only while `blocked` (rule 6 of section 6.3). |
| "Cancel install" (card; not through `runAction`) | Drops the install that waits. | Unchanged. For a required manifest the card does not reach this view: rule 5 drops the wait whenever no run is active. |

**Popup for unsynced records.** When a "records waiting" result returns and `controller.requiredNow` is true, the card shows one button:

> **Sync first**
> 3 records are waiting to sync. This update is required. It installs only when every record is synced. Sync your records, then start the update again. If a record cannot be synced, tell your supervisor.
> [OK]

For an unknown count the first sentence is "Couldn't check for records waiting to sync." and the rest is the same. The text is built by one new function in `update_decisions.dart`, `requiredRecordsMessage(int? pending)`. Its first sentence has the same form as the card's own texts (`installer_card.dart:161`, `580-582`). Those are private to the card and carry a second sentence for normal updates, so they are not reused and not changed.

**Records that never sync.** Two kinds of op-log rows can keep the count above zero:

- (a) Rows the server refuses when they are sent. They are never flagged and are sent again at every sync (`packages/sync_service/lib/data/sync_service.dart:174-190`). These stay for ever.
- (b) Rows that were sent but not returned by the server after the retries. They are flagged `nonRecoverableError`, and the next sync-up reports them and clears them from the count (`packages/digit_data_model/lib/data/repositories/oplog/oplog.dart:96-102`, `210-219`, `320-344`).

A phone with rows of kind (a) cannot take a required update. It keeps working on its old build, with the tag and the reminder. Draft 1 proposed to skip rows flagged `nonRecoverableError`; review round 1 showed that the flag marks kind (b), which clears by itself, so that filter would not help. This design has no rule for kind (a) (ruling 2).

What this means for that phone, by its build:

- **At or above N.** No update is required for it. It takes normal updates as today, with "Update anyway".
- **Below N.** Every release offered to it is required, because N is carried forward to later releases. It can take no update, normal or required, until the record syncs, a supervisor or support clears it, or a release is published with `REQUIRED=clear`.

The owner asked to keep this case as a note and to review it once (section 13, item 1).

### 6.7 Reminder and tag

- **Tag.** The card's header (`_Header`) gets a `required` parameter and shows "Required" while `requiredNow` is true: in every state of a required update except a refused release.
- **Reminder popup.** `reminderDue(userId)` is true when all of these hold: `requiredNow`; not `blocked`; not `busy`; a user id is given; the state is `UpdateAvailable` (and the saved file is not being checked) or `UpdateVerified`; and this user has not been marked. The controller keeps the marks, a set of user ids, in memory for the life of the process.
- The card looks once a second, with the timer it already has for the install step: the timer now runs while `readyToContinue` or `reminderDue`. When the reminder is due, Home is on screen with nothing over it (`routeChainIsCurrent`, app in the foreground), and no reminder is open, the card opens the popup. When the worker taps OK the card calls `markReminded(userId)`, which notifies, so the timer stops. A popup closed by other code, or by the Back key, is not marked and opens again within a second. A tap beside the popup does not close it.
- So each user sees it once per app start (ruling 4). A second required release found in the same app start does not remind again; the tag shows it.

> **Update required**
> Version 2.2.130 must be installed on this phone. Sync your records, then start the update from the card on this screen.
> [OK]

The popup has no update button. The worker taps the card, so every rule above has one entry point.

### 6.8 Cases

| Case | Result |
| --- | --- |
| Phone several releases behind | Required when its build is below N, whatever release is latest. |
| Required release, then a normal one | The script carries N forward; phones below N stay required. |
| Worker on a form when the update is found | Nothing changes for them. The tap is possible only on Home. |
| Tap, then the server check finds a newer release | Run ends; today's "newer version" message; the card shows the newer release. |
| The install step finds another release, or none | Run ends; today's message for that outcome; the card shows what the server offers now. |
| Internet lost mid-download | "The download stopped" with Cancel. When the connection is back the download restarts by itself, up to 3 times without new bytes; then the run ends and the card shows "Try again". |
| No connection for a long time | The layer stays on "The download stopped" until the worker taps Cancel. |
| Wi-Fi with no internet | The 3 restarts are used; then the run ends and the card shows "Try again". |
| No space, checksum wrong, file missing on server | Run ends; today's failure view. |
| APK refused (other app, key, server or tenant) | Run ends; today's refusal view. No tag, no reminder for that release. |
| Install permission off | Run ends at the check; today's permission message. |
| App sent to the background mid-download | Download goes on. The install starts within a second of the worker's return to the app. |
| App killed or phone restarted mid-run | The app opens unblocked. The background service may finish the file. "Update now" or "Install now" starts a new run with the same rules. |
| Clear storage | The saved update is gone; the next check finds it again. |
| Second user logs in | Their own count applies; they get the reminder once. |
| Cancel, then the card while the download goes on | The card shows "Downloading" with no button. No second download can start. |
| Home's card replaced during a run | The run ends with no message; the worker taps again (section 6.5). |
| Push notification tapped while blocked | The app comes to the front with the layer on top. What the notification starts runs as today, under the layer. |
| Background sync while blocked | Runs as today. With a count of zero it can still send rows of the record types the count leaves out (section 2). |
| Phone set to install with no confirmation screen (device owner) | The layer shows "Preparing to install" until Android closes the app. |
| A background check from Home's opening is still running at the tap | The run can end with "The update is busy", or with another release on the card. Nothing installs; the worker taps again (section 6.3). |
| "Install now" when the file must still be checked or fetched | The same path as "Update now": the download restarts by itself after a drop, and the card's install step installs (section 6.6). |
| The worker confirms on Android's screen and is back in the app before Android reports progress | The layer still shows "Confirm the install" with "Open install screen" and no Cancel, then "Installing". The block stays until Android closes the app. |
| The worker cancels on Android's screen | The run ends; the card shows today's "Update cancelled" view with "Try again". |
| A normal one-tap update whose release turns out to be required when the file is verified | The request is dropped (rule 3). The card shows "Install now" with the tag; that tap starts a run with the required rules. |

## 7. Files changed

| File | Change |
| --- | --- |
| `packages/digit_installer/lib/src/models/update_manifest.dart` | Modify. New optional key, lenient read, `toJson`. |
| `lib/installer/update_decisions.dart` | Modify. `isRequired`, `RequiredPhase`, `requiredPhaseOf`, `mayContinueNow`, `requiredRecordsMessage`. |
| `lib/installer/app_update_controller.dart` | Modify. The fields and members of section 6.3 (`_buildOrNull` and `requiredNow` included), the eight rules (the wrapper of rule 8 at lines 539 and 716), the new order at the start of `runAction` for a required tap, the required `install` and `retry` taking the `update` path when the file is not verified, the guard in `openInstallConfirmation`, the `notifyListeners` override, the "Stop waiting" timer and its `stopWaitingAfter` test argument, the reminder marks. |
| `lib/installer/installer_card.dart` | Modify. `required` on `_Header` (old tag removed), one-button popup, reminder popup, `PopScope` around everything the builder returns, the gate `mayContinueNow`, timer also runs while a reminder is due. |
| `lib/installer/required_update_layer.dart` | Create. `RequiredUpdateLayer` (with the `NavigationNotification` listener), `RequiredUpdatePage`, `RequiredUpdateBackDispatcher`. |
| `lib/app.dart` | Modify. The layer in `builder:`, `backButtonDispatcher:`, one call in the existing auth listener for a user change. |
| `tools/github_publish.sh` | Modify. Section 6.2. |
| `tools/test/github_publish_test.sh` | Modify. New cases; `setup_case` exports `REQUIRED=no` and writes `latest.json`; `rules_happy` gets one rule. |
| `test/installer/update_decisions_test.dart` | Modify. New groups only. |
| `test/installer/app_update_controller_test.dart` | Modify. New groups, plus additions to shared helpers: `controller({Duration? stopWaitingAfter})` (today it passes fixed arguments, lines 167-203), and a new top-level `_requiredRelease(int versionCode, {required int below})` beside `_release`. The new groups have their own `tap` with a user id and their own state helpers. No existing test body is edited. The layer tests that need a blocked controller are here, because the fakes in this file are private to it; they build the controller inside `tester.runAsync`, because the helpers use real time. |
| `test/installer/required_update_layer_test.dart` | Create. `RequiredUpdatePage` and the Back dispatcher. |
| `packages/digit_installer/test/models/update_manifest_test.dart` | Modify. New cases only. |

No new `UpdateState`, `UpdateAction` or `UpdateOutcome`. No change to `packages/digit_downloader`, `packages/sync_service` or any native code.

## 8. Alternatives considered

| Alternative | Why not |
| --- | --- |
| A yes/no flag per release | The app reads only the latest manifest. A phone that skipped the required release sees the next normal one and is never required. |
| The publisher types N | Works, but a typed number can be wrong, and a blank answer drops the requirement. The yes/no question cannot do either. |
| The stale-manifest check reads the first entry of the releases list | The order of that list is not documented, and it can tie when every tag is on one commit. A wrong order blocks a publish or lets a stale manifest pass. GitHub's "latest release" is the one the script marks itself. |
| The block as a page pushed on the root navigator | At least 19 existing calls close whatever screen is on top of the root navigator and would close it. Changing them edits today's flows, against D1. Back is simpler on a page; the reviewers of the brief were split on this (`concepts_brief_required_update.md`, "Where the block lives"). |
| Greying out each tile and button | One change per flow, and a missed flow is a hole. |
| Work allowed during the download, block only for the install | Smallest design. It does not meet D4 (section 3), which blocks the app from the tap. Trade-off of D4: the worker cannot serve a household during the download except by Cancel. |
| The block read from `_request` | `_request` is dropped when the install starts; the block would vanish at that moment. |
| The layer starts the install step | It is always in the tree. But the result of that step ("no internet", "records waiting") would then need a new stored field and a new way to reach the card, which shows every message today. The card's trigger with a wider gate needs neither. |
| Cancel pauses the download | The app has never called pause. Round 1 found three faults: the native stream stays open after a pause, so a resumed download reports every event twice and "Install now" can wait for ever; a pause before the service has the task is lost; and the pause can take 30 s or lose to a failure. Fixing them changes `packages/digit_downloader`, which normal updates share. |
| Cancel deletes the download | Each cancel would cost the whole APK again on mobile data. |
| Cancel offered while the file is copied to Android | Android's confirmation screen could open over a form (section 6.4). |
| Cancel on the layer while Android's install screen waits | The app learns that the worker confirmed only from a later progress report, and the cancel call reports no failure. A Cancel in that gap unblocks the app while Android installs (round 3; section 6.3). Ruling 5. |
| "Cancelling" on the layer for a fixed time, then unblock if the app still runs | The time must be longer than the slowest install, and nobody has measured it. Too short leaves the gap; long enough freezes every honest Cancel. |
| A native answer to "did Android drop the install" | Exact, and one tap for the worker. It changes Kotlin and the cancel path that normal updates share, and its timing must be proven on every supported Android version. Marked for later (section 13, item 17). |
| Failures drawn on the layer | A second copy of 13 failure views and more ways to stay blocked. |
| A time limit on the wait for a connection | A second restart policy in code shared with normal updates. Cancel is on that screen. |
| A stored "blocked" flag that survives a restart | The run cannot survive the process; a stored flag could block a worker with nothing running. |
| Skipping rejected records in the count | The flag that exists marks rows that clear by themselves (section 6.6). |
| A reminder notification while the app is closed | Needs background scheduling and, on Android 13+, a permission the worker can refuse. Not asked for. |
| Widget tests that mount `InstallerCard` | The card reads the controller singleton, `SyncBloc` and the logged-in user; no test mounts it today. Its logic is kept in pure functions and the controller, which are tested; its wiring is a phone check. |

## 9. Risks and limits

| Risk or limit | Effect | Handling |
| --- | --- | --- |
| The worker can cancel every time | A phone can stay on a build with a data-loss bug. | Owner's decision. Tag and reminder only. A Home lock is marked for later (section 13, item 18). |
| Nobody can see which phones are behind | No report exists. | Non-goal. |
| Builds in the field ignore N | They keep "Update anyway" and have no block. | The build with this feature goes out as a normal update. The first release that can be required is the one after it. |
| A record that never syncs | That phone cannot take a required update. If its build is below N it can take no update at all (section 6.6). | Ruling 2: accepted for the first version. The popup says to tell the supervisor. Marked for later (section 13, item 1; see also item 18). |
| Shared phone | Another user's unsynced records are not counted. | Ruling 3; same as today. |
| Cancel does not stop the download | Mobile data is used after Cancel. | Ruling 1. The file is needed in the end. |
| Killing the app mid-download | The download finishes with the app unblocked. | The install is still protected: "Install now" follows the rules. |
| Back key | If the three parts of section 6.5 do not hold on a phone, Back sends the app to the background (Android 12+) or ends the activity (Android 11). | Phone checks 1 and 2. The run survives the background; after the activity ends the app opens unblocked. |
| An install that reports nothing | The layer would stay. | "Stop waiting" after 5 minutes. |
| "Stop waiting", then the install finishes | The app closes while the worker is on a form. | The button's text says so. Rule 5 of section 6.3 drops an install that still waits for confirmation. That drop reports no failure: if Android did not drop the session, its screen can stay open and the app gets no signal. "Open install screen" in the app does nothing then (rule 6), and a new "Install now" abandons every old session first (`packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallSessionManager.kt:99-102`). |
| An old Android confirmation screen may outlive the app (`packages/digit_installer/android/src/main/kotlin/com/egov/digit_installer/InstallSessionManager.kt:99-102`) | After the app is killed on that screen, the worker could reopen the app, save records, and confirm the old screen. Not proven. Exists today for normal updates. | Phone check 8. If it installs, the fix is native (drop this app's own sessions when the updater starts) and is a separate change with its own approval. |
| The manifest is not signed | Anyone who can publish to the release repo can set or remove N. The worst effect is a block that Cancel ends; the APK itself is still checked against the installed app's package, key, server and tenant. | None. Same trust as today's manifest. |
| A release cannot be made required after publishing | The script refuses a version code that is already live. | Publish a new release. |
| All phones below N download the APK in the same days | Mobile data use. | None. |
| N is per release repo | Each campaign repo has its own manifest and version codes. | No cross-repo rule. |
| A live manifest edited by hand | A phone that already shows that release from the server keeps the old N until another release is shown or the app's saved update is cleared. A phone that restored the release from its saved copy takes the new N when the file is verified (`app_update_controller.dart:731-736`, `859-860`); a one-tap update that turns required there loses its request (rule 3) and needs a new tap. | Not supported; use `REQUIRED=clear` on the next release. |
| Home's card is replaced during a run | The count reads as unknown; the run ends and no popup shows (section 6.5). | The worker taps again. Not known to happen; not verified for every background job. Marked for later (section 13, item 16). |
| Both of GitHub's answers are stale at a publish | A normal release published right after a required one reads the older manifest and drops N. | The check of section 6.2 covers a stale download address. For both stale: the summary shows `Required`, and the publisher must read "for builds below N" there before typing the repo name. Marked for later (section 13, item 15). |
| The count leaves some record types out | A required update can install while complaints, user locations or user actions that were already sent wait for the server's confirmation. | The same count as today's normal update. Android keeps the app's data across an update, so the rows are still there afterwards. |
| "Stop waiting" or a user change in the confirm phase, after the worker confirmed | The cancel that rule 5 sends is ignored by Android once the worker has confirmed; the app then closes (the gap of section 6.3). | "Stop waiting" shows only after 5 minutes with no report, and its text says the install may still finish. A user change in that phase needs a forced logout under the layer. Phone checks 11 and 12. |
| A run that ends while Android's dialog is in front | Back on Home can end the activity, where Android would have gone to its home screen, until the next screen change (section 6.5). INFERRED. | Phone check 5. |
| A back gesture on Android 14+ | With a predictive-back page transition, a gesture could close a screen without asking the dispatcher. | No such transition was found under `lib/`; the theme package was not read. Phone check 1 includes Android 14 with gesture navigation. |
| The call in `lib/app.dart` for a user change has no host test | A wrong id there would end a run too early or not at all. | The function it calls is tested in the controller. The call is one line in an existing listener and is checked by reading. A worker cannot change the user under the layer, so no phone check by hand exists. |

## 10. Test plan

**Host tests**

- `test/installer/update_decisions_test.dart`, new groups: `isRequired` (no key, key below, equal, above, unreadable build); `requiredPhaseOf`, one case per row of the first table in section 6.4 and one per pair of rows whose order matters; `mayContinueNow` (4 cases); `requiredRecordsMessage` (count of 1, count above 1, unknown); a saved update written without the key reads as not required (`usableSavedUpdate`, then `isRequired`).
- `packages/digit_installer/test/models/update_manifest_test.dart`, new cases: key absent, int, string, float, zero, negative; `toJson` round trip, with and without the key.
- `test/installer/app_update_controller_test.dart`, new group "required update":
  - the run starts at the tap before any `await`, with the server answer held on a `Completer`;
  - no run for a normal manifest, for no user id, and when a guard refuses; a required update on the card with no tap leaves `blocked` false (D2);
  - one tap: the download ends, `readyToContinue` is true while blocked, and `install()` is called once with no second tap (D5);
  - each end cause of section 6.3;
  - Cancel in each phase that has one; `cancelRequiredUpdate()` does nothing in the copying, confirm and installing phases; Cancel during the server check: no permission read, no count read, no download, and the tap returns "skipped" (rule 7); Cancel during a download leaves it running, drops `_request`, and the file ends at "Install now" with no install;
  - the confirm phase: an install cancelled on Android's screen ends the run; "Open install screen" when Android dropped the session ends the run with today's failure view;
  - the eight rules, at least one test each. Rule 3: for a required manifest with `_request` set and no run, `continueUpdate` returns "skipped", the request is gone and `readyToContinue` is false. Rule 5: the confirmation wait arrives after "Stop waiting" during the copy; "Stop waiting" in the confirm phase; a user change in the confirm phase; `cancelInstall` is called in all three, and a normal manifest's confirmation wait is not touched. Rule 6: `openInstallConfirmation()` with no run does not reach the installer. Rule 7: a second `runAction` call while the cancelled tap is pending returns "busy" and starts no run, and the cancelled tap shows nothing. Rule 8: after `install()` is called the phase is copying before any installer state, for "Install now" (the `installWhenSynced` path) and for "Try again" after a failed install; when the install ends with an error on the fake's event stream, `_installCalled` is false and the run has ended;
  - `updateAnyway` and `installAnyway` do nothing; "Install now", "Try again" and "Resume download" start a run and need a count of 0; "Install now" with the file gone counts before it downloads and takes the `update` path (`_request` is set, and a drop restarts by itself);
  - count unknown; count changes between tap and install; another user, through `continueAllowedFor` and through `endRequiredRunUnlessUser` (the same user keeps the run; another user or `null` ends it); 3 restarts then the run ends;
  - `checkForUpdate()` during a run sends no request and the run goes on: "busy" in the downloading and confirm phases, "skipped" in the waiting phase;
  - a background check already running at the tap, with its look for the file on disk still open when the tap's answer comes: the tap returns "busy", the run ends, nothing installs. This needs the file look held open; if the existing fakes cannot hold it, the case is recorded as not tested;
  - `canStopWaiting` after a short `stopWaitingAfter`, in the copying, confirm and installing phases; an installer state sets it back to false and restarts the timer; `stopWaitingForInstall()` before that does nothing;
  - `requiredNow`, `reminderDue`, `markReminded` (per user);
  - the same manifest without the key behaves as today.
- `test/installer/app_update_controller_test.dart`, new group "required update layer" (widget tests; the controller is built inside `tester.runAsync`): a tap under the layer does nothing while blocked and works after Cancel; a child with its own state keeps it across `blocked` true and false; Cancel on the layer calls the controller; a `NavigationNotification` from below does not pass the layer while blocked and passes when not blocked.
- `test/installer/required_update_layer_test.dart`: `RequiredUpdatePage` renders with no `Navigator`; each phase's text and buttons (confirm has "Open install screen" and no Cancel); "Stop waiting" only with `canStopWaiting`. `RequiredUpdateBackDispatcher`: built with `isBlocked: () => true` and with a popup open, `didPopRoute()` answers true and the popup stays; built with `() => false`, the popup closes. (`WidgetsBinding.handlePopRoute()` returns no value in Flutter 3.22.2, so the test calls the dispatcher.)
- `tools/test/github_publish_test.sh`, new cases:
  - `required_choice` by sourcing, one input for each accepted answer and one refused (the refusing call in its own `( … )`);
  - `REQUIRED=yes`; no with a live N; no without a live N; clear with a live N; clear without one. Each asserts `requiredBelowVersionCode` and `mandatory` in the uploaded manifest, and the `Required` line of the summary;
  - a wrong `REQUIRED` value stops; no variable and no terminal (the case runs the script with `</dev/null`) behaves as no;
  - GitHub's latest release is not the live version, so the script stops; the latest-release request answers 500, so the script stops with the message of section 6.2, item 2. Both use `rule_first` with the full API pattern;
  - no live manifest with `FIRST_RELEASE=yes`: the script publishes, `Newest release` reads `none`, and `called` with the full API pattern is false;
  - `check_required_written` with a wrong value stops (in its own `( … )`).

The card's own wiring (tag, popups, `PopScope`, timer) has no host test, as today. Phone checks 1, 2, 5 and 9 cover it. The one call in `lib/app.dart` for a user change has no host test and no phone check (section 9).

**Proof of no regression**

- `flutter analyze`: no new issue.
- Per-test comparison. Baseline: a detached worktree at a449df882 (`git worktree add --detach <dir> a449df882`), with the app's gitignored `pubspec_overrides.yaml` copied in and `assets/configs/json` created. There and in the working tree: `flutter test test/installer -r json > <file>` from the app folder, and `flutter test -r json > <file>` in `packages/digit_installer`. A script reads each pair of files and compares test name to result. An existing name whose result differs is a regression; a name only in the new file is a new test. Pass: 0 existing verdicts changed.
- `tools/test/github_publish_test.sh`: every existing case passes.
- Search: only `lib/installer/installer_card.dart` calls `runAction` (D3).
- `git diff --name-only a449df882` lists only files of section 7, documents, and the five local files named in D7.
- Mutation run. Scope: every new branch in `update_decisions.dart`, the controller, `required_update_layer.dart`, `update_manifest.dart` and `tools/github_publish.sh`. The branches in the card and in `lib/app.dart` are outside it, because they have no host test. Method: a script, kept outside the repo, that for each mutation swaps one piece of text that occurs exactly once, runs the tests of that file's area, puts the original bytes back and compares them with a saved copy. A mutation counts as caught only when a test fails; a compile or load error does not count. Pass: every mutation caught, or a survivor shown to change no behaviour.

**Phone checks (cannot be proven on the host)**

| # | Do | Pass when |
| --- | --- | --- |
| 1 | Press Back while blocked, on Android 11, 12, 13 and 14, with the Back button and with the back gesture. | Nothing happens. After Cancel, Home is as it was. |
| 2 | Flight mode on mid-download (the app opens its "No internet" popup under the layer). Flight mode off (the app closes that popup by code). Press Back twice. | Nothing happens at either press. The layer shows "The download stopped", then the download goes on. When it ends, Home is intact and no screen was closed. |
| 3 | Cancel during a download. Register a household. | The layer goes at once. The card shows "Downloading", then "Install now". Nothing installs. |
| 4 | Wi-Fi with no internet, mid-download. | After the restarts the layer goes and the card shows "Try again". |
| 5 | On Android's confirmation screen press Home; return to the app. Tap "Open install screen"; tap Cancel on Android's screen. Press Back on Home. | The layer shows "Confirm the install" and "Open install screen", with no Cancel. Android's screen comes back. After the cancel there: Home, with "Update cancelled" and "Try again". Back on Home does what it did before the run. |
| 6 | Swipe the app away mid-download; reopen. | The app opens unblocked. The card's button starts a new run. |
| 7 | A full required update: sync, tap, confirm. | Blocked from the tap. The app closes and opens again on the new build. No card, no reminder. |
| 8 | Kill the app on Android's confirmation screen; reopen; save a record; confirm the old screen if it is still there. | Record what happens. If it installs, see section 9. |
| 9 | Required release with unsynced records: open Home, tap the card. | "Required" tag on the card. The reminder opens once after app start. The tap gives "Sync first" with one button. |
| 10 | Refuse the notification permission on Android 13+, then update. | The update still installs. |
| 11 | Confirm on Android's screen. When the app is in front again, tap "Open install screen" at once if the layer still shows it. | The block stays until the app closes. Record what Android shows, and the seconds between the confirmation and "Installing". |
| 12 | In the confirm phase leave Android's screen with Home, wait 5 minutes, tap "Stop waiting". | Home, with "Install now". Android's screen is gone, or does nothing when tapped. |

## 11. Build order

After each step: `flutter analyze` clean and the tests of that step and all earlier steps green.

1. Manifest key and `isRequired`, with tests.
2. Publish script and its tests. Dry run: run the script with `SKIP_BUILD=yes` on a built APK that is newer than the live release, with `REQUIRED` and `CONFIRM_REPO` not set, and press Enter at both prompts ("Is this release required…" and "Type the repo name"). It stops with "Not confirmed. Nothing was published."; up to there it sends only GET requests (`tools/github_publish.sh:143`, `179`, `185`, and the new one). Compare `Live now` with `Newest release` in the summary. No flag is added to the script.
3. Pure functions and controller: `requiredPhaseOf`, `mayContinueNow`, `requiredRecordsMessage`, then run, rules, Cancel, timer, reminder marks, with tests. No UI uses them yet.
4. Layer, Back dispatcher and `lib/app.dart`, with tests.
5. Card: gate, tag, popups, `PopScope`, timer.
6. Mutation run and the per-test comparisons.
7. Phone checks.

## 12. Owner's rulings

Given by the owner on 2026-12-17. They are fixed, like the decisions of section 3.

| # | Question | Ruling |
| --- | --- | --- |
| 1 | Cancel during a download: may the download finish in the background, with nothing installed until a new tap? | Yes. |
| 2 | A phone with a record that can never sync cannot take a required update. Is that right for the first version? | Yes, for required updates only. Normal updates keep "Update anyway" as today. Keep the case as a note and review it once (section 13, item 1). |
| 3 | On a shared phone, are another user's unsynced records ignored, as today? | Yes. |
| 4 | How often does the reminder popup show? | Once per app start for each user. The tag is always on the card. |
| 5 | Review round 3 found that a Cancel in the app is unsafe once Android's install screen is open (section 6.3). Where does the worker cancel at that step? | On Android's own screen. The layer has no Cancel in the confirm phase. A one-tap Cancel in the app through a native check is marked for later (section 13, item 17). |

No question is open.

## 13. Marked for later

The owner asked for one list of every case this design leaves for later, and to be reminded to review it. Nothing here is built by this design.

| # | Case | Where | What a later change would need |
| --- | --- | --- | --- |
| 1 | A record that can never sync stops a required update. A phone below N can then take no update at all. | Section 6.6 | A rule for rows the server refuses when sent: for example a supervisor's override, or a way to clear such a row. Owner: review once. Item 18 makes this more urgent: on a locked phone the exits are another user with zero records installing, or clearing storage, which deletes every unsynced record on the phone. |
| 2 | Cancel does not stop the download. | Section 6.3, ruling 1 | A fix in `packages/digit_downloader` (close the stream after a pause; a pause before the service has the task) and a phone test. |
| 3 | The pause fault itself. No button uses pause today, so no worker meets it. | Section 5 | Same fix as item 2. |
| 4 | An old Android confirmation screen may outlive the app and install over new records. Exists today for normal updates. | Section 9, phone check 8 | If the phone check shows it: native code drops this app's own install sessions when the updater starts. |
| 5 | A connection that closes part-way through the native download. Exists today. | Section 4 | A native change in `BackgroundDownloadService.kt`. |
| 6 | "Stop waiting" shows after a fixed 5 minutes. | Section 6.4 | Ask Android whether the install session still exists (a native call). |
| 7 | No time limit on the wait for a connection under the block. | Section 6.4 | A product decision on the limit. Cancel is on that screen. |
| 8 | Nobody can see which phones have not taken a required update. | Section 9 | A report to a server. |
| 9 | No reminder while the app is closed. | Section 4 | A scheduled phone notification. |
| 10 | On a shared phone, another user's unsynced records are not counted. | Ruling 3 | A count over all users of the phone. |
| 11 | A published release cannot be made required afterwards. | Section 9 | A script mode that rewrites the live manifest. |
| 12 | Builds already in the field ignore N. | Section 9 | Nothing can change them; the first release that can be required is the one after the build with this feature. |
| 13 | Installer texts are English only. | Section 4 | Localization keys for the whole installer. |
| 14 | No host test mounts the card. | Section 8 | A way to give the card its controller, sync count and user in a test. |
| 15 | A normal release published within GitHub's delay after a required one can drop N, when both of GitHub's answers are stale. | Sections 6.2 and 9 | Read N from the releases the script lists itself, not from the download address. |
| 16 | A run ends with no message if Home's card is replaced while it runs. | Sections 6.5 and 9 | Give the controller its own count function, so the count does not depend on the card. |
| 17 | In the confirm phase the layer has no Cancel; the worker cancels on Android's screen. | Section 6.3, ruling 5 | A native call that tells whether Android dropped the install, asked after Android's own "finished" report and not at once, with phone checks on every supported Android version. To do if workers find the cancel on Android's screen confusing. |
| 18 | Home lock for a required update (owner request, 2026-12-18). Today a worker who has not tapped "Update now", or who taps Cancel, works as usual (D2). The owner wants, later: when the manifest requires this build and its lock switch is on, Home locks as soon as the app knows, also after a restart and while offline. Sync, the update card and the side menu stay usable; every other Home tile is greyed out and opens nothing. The lock ends when the phone is updated, or when a newer release has the switch off. The switch is per release in the manifest, set by the publish script, and not carried over (N is). Clearing storage is the manual way out for a record that never syncs. | Sections 1, 2 ("Blocked"), 3 (D2), 4, 6.6, 8, 9; item 1. Brief: `concepts_brief_home_lock.md` (repo root), with 10 open questions. | A new owner decision in place of D2 for lock-on releases. A new optional manifest key (not `mandatory`, which old builds read as the tag), read leniently, kept in the saved update, asked by the publish script only when N is set, never carried forward, and shown in the summary with a warning when a live lock is dropped. A lock worked out from the saved manifest and the build, with no stored flag and its own term, apart from "Blocked" and the layer. While locked, a background check is never skipped (`app_update_controller.dart:567`): today only "Check for updates" in the side menu and a restart fetch a release that turns the lock off. The lock shown at start before the file check. One allow-list wrapper where Home builds its tiles (`lib/pages/home.dart:2779`), with tiles that tell screen readers they are off and a reason on tap. Open screens are not closed when the lock starts. Rulings for a release that can never install and for a 404 or "up to date" answer. A rule for item 1: clearing storage deletes every unsynced record on the phone; another user with zero records logging in and installing is a lighter exit to check first. |

## 14. As built (2026-12-17)

Built in the order of section 11, tests first. Not committed. The phone checks of section 10 are not run.

**Where the code differs from draft 5**

| Draft 5 | As built | Why |
| --- | --- | --- |
| A `_stopped` field (rule 7) | No field. Each step checks that its run is still active after each `await`. | The same result in every case that can happen, and no flag whose reset can be forgotten (a Major finding of review round 3). The two visible differences are in rule 7. |
| The install step needs a count of 0 "because the request says so" | The install step compares the count with 0 itself. | Code review: a request made by a normal "Update anyway" could carry an agreed count above 0 into a run when the saved copy of a release had no number and the server's copy has one. |
| The layer has no state | The layer keeps one value: what the app below last said about Back while Flutter could not pass it on. | Code review: after a cancel on Android's screen, Back on Home would close the app in place of sending it to the background. |
| `cancelRequiredUpdate()` does nothing with no phase | It ends the run. | The layer shows "Checking for the latest version" with Cancel if a run ever had no phase; that Cancel must work. No such state is known. |
| After a cancel on Android's screen the card shows "Install now" | It shows "Update cancelled" with "Try again". | That is today's view for a cancelled install (section 6.3 already said "today's view"). |
| Button texts "Open install screen", "Stop waiting" | Shown as "Open Install Screen", "Stop Waiting". | The app's button widget writes every word with a capital, as on the card today. |
| A carried number is copied as read | With `REQUIRED=no` the script stops if the live number is not a build number up to this release's. | Code review: a hand-edited live manifest (0, a leading zero, a number above this release) would be carried into every later release. |
| `REQUIRED` is read after the build | A wrong value stops before the build. | Code review: a typing mistake cost a 13-minute build. |
| The page's text is plain | The phase text is a live region. | Code review: a screen-reader user was not told when the phase changed. |

**Rule 6** (`openInstallConfirmation()` only under the block) is in the code, but no path reaches it while rule 5 holds: the end of a run drops the install that waits, in the same step. So no test can fail without it. It is kept as a second guard.

**Checks on the host.** App `test/installer`: 246 passed (115 from before the change, 0 of them changed, 131 new). `packages/digit_installer`: 104 passed (99 from before, 0 changed). Publish script: 50 passed. `flutter analyze` on `lib/installer`, `test/installer` and `lib/app.dart`: no new issue (12 old ones in `lib/app.dart`, 1 in `lib/installer/releases_page.dart`).

**Mutation check.** 143 one-line changes to the new code (manifest 4, decisions 20, controller 63, layer 32, script 24), run in a copy of the tree: 138 made a test fail. The first run missed 13; 8 of them got a test (a tap while the saved update is still read; an unreadable build number; a second progress report after the confirmation; Cancel during a server check that then offers a newer release; the block never covers another release; no reminder under the block with the file verified; rules 3 and 4 change nothing at all). The other 5 change nothing that can be seen:

- rule 6 (above);
- "confirmed" set while Android still waits: the confirm phase is decided before that value is read, and the next report sets it again;
- the "Stop waiting" timer left on in other phases: every report from the installer stops the timer first, and the phase leaves the copy only with a report or with the end of the run;
- the phase reads any release's request: a tap that acts drops an older request first, and the end of a run drops its own;
- the script's last self-check of the written number in `main`: no input makes it stop while the manifest writer is right.

**Code review** (three reviewers with fresh context: controller, layer and card, publish script and tests). 0 Blocker, 0 Major. Fixed: the points in the table above, and missing tests (phase rows 1 to 7 with the install call open; a percent left over in other phases; an install error after Android reported progress). Not fixed, by decision:

- A tap that shares the request of a background check which then shows another release gets no message (rule 7).
- `FIRST_RELEASE=yes` with no manifest at the download address skips the "is the live release the newest" check. The person publishing set that switch.
- `REQUIRED` is a short name: a value left in the shell from an earlier run marks the next release. The summary line `Required` shows it before the typed confirmation.
- After the block, a text field that had the focus under it does not get the focus back by itself. Home has no text field.
- The reminder can show after the worker already tapped the card once (it is marked as seen only by its OK).
- A saved copy of a release without the number, with the number on the server: the download runs as a normal update; the install then follows the required rules (section 9).
- The existing test "a release refused after download is not offered again after a restart" fails at commit a449df882 when it is run alone, and now and then in a full run: it waits a fixed number of event-loop turns for a file delete. It is not changed here.

