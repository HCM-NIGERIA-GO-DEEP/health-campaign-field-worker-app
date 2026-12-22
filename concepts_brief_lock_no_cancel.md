# Concept brief: Home lock now, and no Cancel before the "waiting" phase

* **Author:** amitverma-egov
* **Date:** 2026-12-18
* **Mode:** BRAINSTORM (seven reviewers with fresh context, read-only)
* **Base:** commit 76d7b33f4 ("required update - sync first, cover the app, install in one tap")
* **Predecessor:** `concepts_brief_home_lock.md` (repo root). It is not edited; its verified findings are reused here.
* **Outcome wanted:** a list of what the owner must still rule on, and the exact list of design-doc parts to revise next in `docs/designs/required-update.md`. Nothing is built from this brief.

Short paths: `lib/…` and `test/…` are under `apps/health_campaign_field_worker_app/`. Paths that start with `packages/` or `tools/` are from the repo root. INFERRED means no reviewer read it in code.

## Reviewer status

| Reviewer | Role | Status |
| --- | --- | --- |
| `egm-design` | Skeptical Architect Brainstormer | completed |
| `egm-codebase-details` | Codebase Accuracy Brainstormer | completed |
| `egm-zoom-out` | Simplicity and Scope Brainstormer | completed |
| `egm-comprehension` | Naive Reader and UX Brainstormer | completed |
| `egm-implementation-readiness` | Implementation Readiness Brainstormer | completed |
| `egm-structural` | Structural Brainstormer | completed |
| `egm-inventive-catalyst` | Inventive Catalyst Brainstormer | completed |

The synthesizer checked these points in code itself:

- Cancel and the end of a run: `cancelRequiredUpdate` (`lib/installer/app_update_controller.dart:368-377`), `_clearRequiredRun` (`:399-409`), `_dropRequest` (`:887-890`), `_cancelAutoResume` (`:936-943`), `_autoResume` needs `_request` (`:957-966`).
- The "Stop waiting" timer runs only in copying, confirm and installing (`:431-443`).
- The background-check skip (`:563-569`) and the sync-tick limit (`:543-553`).
- The layer: the fallback to "checking" with the comment that it has a Cancel (`lib/installer/required_update_layer.dart:120-122`), the phase texts (`:168-181`), the Cancel set (`:185-196`).
- The native read timeout of 30 s and connect timeout of 15 s (`packages/digit_downloader/android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt:684-685`).

## 1. Overview

**The plan change, as the owner confirmed it.**

- **(A) Home lock, built now.** When the manifest requires this build and its new per-release lock switch is on, every Home tile except Sync is greyed out and opens nothing. Sync, the update card, the side menu, logout and login stay usable. The lock starts as soon as the app knows of the required update (before any tap), survives a restart through the saved update, and while locked a background check is never skipped. It ends when the phone is updated or a newer release has the switch off. The switch is set by the publish script and is not carried to later releases; N is.
- **(B) No Cancel before "waiting".** For every required update, lock on or off, the layer has no Cancel in checking, preparing, downloading or verifying. Cancel stays only in waiting (connection lost). It returns to Home, locked if the switch is on, and the download continues in the background. Android's own cancel on its install screen stays. "Stop waiting" after 5 minutes stays.
- **Accepted risk:** a very slow but live connection keeps the worker on the update screen until the download ends.

**Short verdict.**

- (A) is small and sound if the lock is a value worked out from the saved manifest and the build, kept apart from the run's `blocked`. Three rules need settling: start-up timing, the never-skip rule against a running update, and which answers end the lock.
- (B) is not safe as written. Two blockers:
  1. **The one Cancel that stays is the one that stops the download.** In waiting, nothing downloads; a restart waits. Cancel drops `_request`, and that cancels the restart (checked in code). So "the download continues in the background" is false today, and ruling 1 can no longer happen at all.
  2. **Some phases have no proven end.** Without Cancel, preparing, verifying and parts of checking can hold the worker with killing the app as the only exit. A dead connection is not one of them (the native 30 s read timeout fails it into waiting); a slow live one is the accepted risk.
- Both blockers have small fixes: correct the words (or keep the restart, a medium change), and turn "Stop waiting" into a no-progress watchdog in every phase without Cancel.
- Four of seven reviewers also question what (B) buys: with the lock on, Cancel leads to a locked Home anyway; with the lock off, a worker avoids the layer by not tapping, so a layer with no exit may teach workers not to tap.

## 2. Analysis

Findings from all seven lenses, merged and ranked. Lenses that raised each point are in brackets.

### Blockers

**B1. Cancel in "waiting" does not let the download continue.** [all seven; checked in code]

- In waiting, the state is `UpdateFailed` with a restart pending (`update_decisions.dart`, phase row 10). No download runs.
- Cancel calls `_endRequiredRun` → `_clearRequiredRun` → `_dropRequest` → `_cancelAutoResume` (`app_update_controller.dart:391-409`, `:887-890`, `:936-943`). The restart is thrown away, and `_autoResume` would refuse anyway without `_request` (`:957-966`).
- The card then shows today's failure view and "Try again" (design 6.4, waiting row). The test `app_update_controller_test.dart:2075` ("while a stopped download waits to restart: it does not restart") asserts this.
- Under (B) this is the only Cancel left, so ruling 1 ("Cancel during a download: the download finishes in the background") has no case left to apply to.
- The layer's own text "It continues by itself when the connection works again. Tap Cancel to keep working." (`required_update_layer.dart:172-174`) already reads as if the download goes on after Cancel. On a locked Home, "keep working" is also false.
- **Two ways out (owner ruling needed):**
  - (i) **Keep the behaviour, fix the words.** Button "Back to Home". Text: "The download stopped. When the internet works again, tap Try again on Home." Text only; the text can depend on the lock.
  - (ii) **Make "continues" true.** Keep the automatic restart after the run ends, with nothing installing without a new tap. Rule 3 already stops an install with no run (`:648-651`, per the design lens), so the card would end at "Install now". Cost: medium. A flag that separates "restart by itself" from "install when done", changes to `_dropRequest`/`_autoResume`, new wording for rules 1 and 3 (design 6.3), and new tests. With the lock on, the worker can do little meanwhile, so the gain is small.
- Recommended by four lenses: (i) now; (ii) only if the owner wants the words "continues in the background" to hold.

**B2. Without Cancel, some phases have no proven exit.** [design, codebase-details, implementation-readiness, comprehension, inventive-catalyst, structural, zoom-out]

| Phase | Ends by itself? | Evidence |
| --- | --- | --- |
| checking | The server request is capped at 15 s (`installer_config.dart:25`, `digit_installer.dart:112`). The local waits have no time limit: `start()`, the permission read (`app_update_controller.dart:865-874`), the record count (`:878-885`). Assumed short (INFERRED). | codebase-details, readiness |
| preparing | **No.** `DownloadStarting` is sent before the native start (`packages/digit_downloader/lib/src/engine/native_background_bridge.dart:46`); after that Dart has no time limit. The service can return without sending anything (`BackgroundDownloadService.kt:90-92`; a duplicate task or a spec it cannot read). A foreground service Android refuses to start is not handled (INFERRED). `download()` runs `await for` with no try/catch (`packages/digit_installer/lib/src/digit_installer.dart:169-184`), so a stream that throws or closes early sends no failure (INFERRED that it happens). | design, codebase-details, readiness |
| downloading, dead connection | Yes. The native read timeout (30 s) fails the download into waiting, which keeps Cancel. After 3 restarts with no new bytes the run ends. | checked in code |
| downloading, slow trickle | No, by design: each new byte resets the restart count (`app_update_controller.dart:1138`). This is the accepted risk. | readiness |
| verifying | **No.** `_verify`'s platform calls have no time limit (`digit_installer.dart:210-235`). Phase row 9 also holds while the verified file waits for the card's install step, which needs the card mounted and the app in front (`installer_card.dart:59-84`, `mayContinueNow`). Design 6.5 "Limit" says the escape is "Checking the update with Cancel"; under (B) that is gone. | all |
| a run with no phase | The layer falls back to "checking" because "checking has a Cancel that ends any run" (`required_update_layer.dart:120-122`, checked). Under (B) this net is gone. | design, codebase-details, zoom-out |
| failure that does not restart, 3-restart limit, `install()` throws | Yes. `_afterUpdateFailure` drops the request (`:905-907`), the phase becomes null, and the `notifyListeners` override ends the run (`:427-430`); an install error ends it (`:996-1000`). | codebase-details, readiness |
| app killed and reopened | Yes: the run lives only in memory (`:197`, `:215`), so the app opens unblocked (on a locked Home if the switch is on). Killing the app becomes the real Cancel, and nothing on screen says so. | all |

- "Stop waiting" is not a general watchdog: its timer starts only in copying, confirm and installing (`:431-443`, checked), and every installer state restarts it (`:1150-1151`).
- **Fix (five lenses agree): a no-progress watchdog.** Run the existing timer in checking, preparing, downloading and verifying too. While downloading, restart it only when the received byte count goes up, not on every report. After T with no progress, show "Stop waiting" (or Cancel). A slow live download keeps moving bytes, so the button never shows: the owner's accepted risk is kept, and every frozen run gets an exit.
  - Suggested T: 60 to 120 s in checking, preparing and verifying; a few minutes with no new bytes in downloading. Owner sets T.
  - The "Stop waiting" text must change by phase: "The install may still finish" (`required_update_layer.dart:164-166`) is wrong before the install.
  - Also catch errors from `download()` in the controller and turn them into a failure.
  - The fallback at `required_update_layer.dart:120-122` must show an exit; the waiting view would do.
  - Cost: small (about 3 lines in `notifyListeners`, a byte watermark, a per-phase text, tests).

**B3. A record that never syncs makes a locked phone unusable (carried, unchanged by this plan).** [inventive-catalyst, structural, design]

- Carried from the predecessor brief (B2). A required update needs zero unsynced records; with the lock on, a stuck record also stops all work.
- The owner pointed to logout and login of another user (the count is per user, ruling 3). Android keeps the app's data across an update, so the stuck record survives that install. Clearing storage deletes every unsynced record on the phone.
- Still needed: a written runbook (another user with zero records installs first; clearing storage last, and who may approve it), and a re-confirmation of ruling 2 now that the lock exists.
- Optional: keep Data Share open while locked as an offline way to move records off the phone (INFERRED that it helps).

### Major

**M1. "Never skip while locked" can end a running update part-way.** [design, structural]

- `_check` returns "busy" only while a tap is handled or the installer works (`app_update_controller.dart:566`). In waiting, and in verifying with the file verified, a check would now fetch.
- A newer release, a 404 or an "up to date" answer clears the card (`:1028-1036`; `_resetCard` drops the request). The run then ends in the middle.
- The existing test that expects "skipped" in the waiting phase (design section 10) would flip for lock-on manifests.
- **Rule:** never skip a background check while locked **and no run is active**. While a run is active, keep today's skip.
- Request volume: Home-open checks have no rate limit; only sync ticks are limited to one per 10 minutes (`:543-553`, checked). While locked, every return to Home would fetch from GitHub, with no token (`installer_config.dart:21`). Apply the 10-minute limit to every background check while locked (GitHub limits for a fleet on shared IPs are INFERRED).

**M2. 404 and "up to date" end the lock and delete the saved update.** [design, codebase-details, readiness, structural]

- Both hide the card and delete the saved copy (`app_update_controller.dart:1032-1036`). A revoked token or a renamed repo would unlock every phone. "Server not reached" keeps the lock.
- The owner's stated end conditions are "updated" and "switch off", so this needs a ruling: intended exit, or not. (Open question 8 of the predecessor brief.)

**M3. The lock shows late after a restart, and `start()` waits for Home.** [codebase-details, design, inventive-catalyst, readiness]

- `_attach` awaits `_restoreSaved`, which awaits the file check `_isDownloaded` (`:517`), and only then notifies (`:489-495`). Until then `_manifest` is null, `requiredNow` is false, and Home builds unlocked.
- `start()` is first called from the card's `initState` (`installer_card.dart:47`), when Home first builds. The sync-tick subscription is created only inside `_start` (`:484-486`). No release host means no installer (`:457`).
- **Fix:** notify right after reading the saved update, before the file check. Optionally call `start()` before Home builds.

**M4. What (B) is for is not written down.** [zoom-out, design, inventive-catalyst, comprehension]

- **Lock on:** Cancel leads to a locked Home where only Sync, the card and the side menu work, so removing Cancel gains little. Its one real effect is that `_request` is kept, so the install still happens in one tap (D5).
- **Lock off:** a lock-off release means "required, not urgent enough to stop work". The worker who taps is held for the whole download; the one who ignores the reminder works freely. On 2G/3G with an APK of tens of MB (INFERRED), that can be minutes to hours. Workers may learn not to tap in the field, or to swipe the app away.
- **Swipe-away:** the app reopens unblocked; the native download may still run with nothing listening (`:524-526`). Whether a later tap joins that task or starts a second with events received twice is INFERRED; only phone check 6 covers it.
- **Reviewer suggestions:**
  - write the purpose down (for example "finish in one sitting so the install is one tap");
  - before the tap, show the APK size (`UpdateManifest.size`) and say the update cannot be stopped once started, so workers choose when to tap;
  - with the watchdog of B2, (B) is defensible for every required update.
- Zoom-out alone would build (A) now and leave the layer as built, adding "no Cancel while locked" only if telemetry shows workers cancel and never return.

**M5. Tests that change, and the regression check.** [readiness, codebase-details, structural]

- D1/D7 require "0 existing verdicts changed" against a449df882. (B) changes built tests on purpose. New baseline: a worktree at 76d7b33f4, with a named list of tests expected to change; a test whose body is edited counts as changed.
- Expected to change, `test/installer/app_update_controller_test.dart` (line numbers from codebase-details and readiness):
  - Cancel in checking: `:1933`, `:1950`, `:1965`, `:1995`, `:2008`, `:2024`, `:2119`.
  - Cancel in preparing: `:2041` (ruling 1).
  - Cancel in downloading: `:2058` (ruling 1), `:3025` (ruling 1), reminder `:2603`.
  - Cancel in verifying: `:2095`, `:2102`.
  - Layer group, Cancel used to end a run: `:2695`, `:2894`, `:2955`, `:2982`, and `:2720`, `:2759`, `:2832` (INFERRED phase). Card group `:3332`.
  - Helper `installNowCard()` (`:1509-1515`) cancels in verifying; it feeds `:1630`, `:2096`, `:2122`, `:2187`, `:2200`, `:2211`, `:2230`, `:2377`.
- `test/installer/required_update_layer_test.dart`: the `withCancel` set (`:72-78`) becomes `{waiting}`; "Cancel calls back" (`:111-115`) uses downloading.
- Unchanged: `:2075` (waiting), `:2134` (no Cancel in copying, confirm, installing), `:2163` (no run). D2 test `:1529` stays valid if the lock is a separate getter; add a sibling "switch on: locked true, `blocked` false".
- **Coverage that would vanish:** the "run still active" checks after each wait (`app_update_controller.dart:662`, `:667`, `:749`, `:823`, `:835`, `:978`) are tested today only through Cancel. Re-test them through `endRequiredRunUnlessUser('other')`, which ends a run in any phase, and use the same route in `installNowCard` and the Back tests.

**M6. A broken lock-on release loops the worker.** [design, readiness]

- A wrong checksum deletes the file (`digit_installer.dart:199-202`). Each "Try again" on the locked Home downloads the whole APK again, under a layer with no Cancel.
- **Fix:** remember a checksum or "file missing" failure per release, as refusals are remembered (`app_update_controller.dart:1096-1105`), treat it as "can never install", and lift the lock. Open question 3 of the predecessor brief (no space, install permission blocked by device policy) still needs a ruling.

**M7. Words on the layer and on Home.** [comprehension, zoom-out, inventive-catalyst]

- The layer texts give no time and no advice for a phase that seems stuck (`required_update_layer.dart:168-181`).
- "Checking for the latest version" (checking) and "Checking the update" (verifying) sound alike, and TalkBack reads each change aloud (the phase text is a live region).
- The download phase shows only a percent; the card shows MB and speed (`installer_card.dart:578-582`).
- After OK on the once-per-start reminder, nothing on Home explains the grey tiles. "Check for updates" in the side menu (`lib/pages/authenticated.dart:653-661`, only when a release host is configured) is the way to unlock early, and nothing points to it.
- Proposed texts (comprehension lens; owner to approve):

| Where | Text |
| --- | --- |
| Locked tile, on tap and as screen-reader hint | "Paused until you update the app. Sync your records, then tap Update now at the top of Home." |
| Card while locked (always shown) | Title "Work paused". "You cannot start new work until this phone is updated. 1. Sync your records. 2. Tap Update now. Need help? Open the menu and tap Check for updates, or call your supervisor." |
| Layer, always | "Keep the app open and the phone charged." |
| checking | "Looking for the update. This takes a few seconds." |
| preparing | "Starting the download." |
| downloading | "Downloading the update: 45 MB of 85 MB. Stay where the internet works." |
| verifying | "Making sure the download is complete. This takes a few seconds." |
| watchdog fired | "This is taking longer than usual. You can wait, or tap Stop waiting." |
| waiting, lock on | "No internet. When the internet works again, tap Try again on Home. You can sync meanwhile." (wording depends on B1) |
| waiting, lock off | "No internet. When the internet works again, tap Try again on Home. You can keep working meanwhile." (wording depends on B1) |
| waiting button | "Back to Home", not "Cancel" |

- Worker texts must not say "blocked" or "locked" (reads as an account lock or a punishment). Use "Update required" (existing tag) and "paused".

**M8. The grey look is incomplete and not accessible (carried M6).** [comprehension, codebase-details, readiness]

- `HomeItemCard` greys only the Material icon when `onPressed` is null (`lib/widgets/home/home_item_card.dart:59-63`). SVG icons (`:44-55`; used by closed household, my survey form, beneficiary ID) and every label (`:71-78`) stay in full colour. No disabled semantics.
- Grey alone is colour-only meaning (WCAG 1.4.1).
- Needed: a wrapper that greys label and icon, adds a small pause badge, sets semantics to disabled with the reason as a hint, and shows the reason on tap. No `ExcludeSemantics` on tiles.

**M9. Which "Sync" tiles stay open (carried M4).** [codebase-details, readiness, inventive-catalyst]

- `syncDataLabel` (`lib/pages/home.dart:2356-2406`): upload sync; in production it depends on `enablesManualSync`.
- `stockSyncDataLabel` (`:2407-2414`): stock download sync.
- `beneficiaryIdLabel`, Data Share: candidates.
- The owner must name the exact allow-list.

**M10. Keep the lock and the run apart.** [design, structural, codebase-details]

- The lock is `requiredNow && lockSwitch`, a pure function that never reads `_requiredRun`. `requiredNow` is already false for a refused release, a hidden card and an unreadable build (`app_update_controller.dart:322-325`), and stays true in failure states, so "run ends by failure, Home locked with Try again" needs no extra code.
- Expose it as a `ValueListenable<bool>` that changes only when the lock flips: the controller notifies on every progress event, and whether the card shows (`_shown`) changes often.
- The wrapper at `home.dart:2779` wraps the showcase widget (`buildWith(child: HomeItemCard(...))`), not the card itself.
- While a run is active the layer covers Home; the lock must not rebuild Home under it (state it in the design).

**M11. Rollout and builds in the field.** [readiness, design, zoom-out]

- The build with the lock code goes out with the switch off; the first release that can lock is the one after it.
- Builds in the field ignore the switch and keep Cancel in every phase before the copy.
- A saved update from 76d7b33f4 has no key and reads as unlocked (safe).
- A phone that skipped the lock-on release never locks (switch not carried).
- An offline phone stays locked on its saved copy after the fleet is unlocked, until it fetches.
- An edit to a live manifest of the same release is not picked up (`app_update_controller.dart:1014-1015`).
- Undoing a bad lock costs a full release with the switch off.

**M12. No way to see stuck or locked phones.** [codebase-details]

- Run start, end, cause, phase and lock state are logged only with `debugPrint`. `AnalyticsService` exists (`lib/app.dart:212`).
- With no Cancel and a lock that survives a restart, log one event per run (release key, phase changes, end cause, time per phase) and lock on/off with the reason. Never log the user id (`lib/app.dart:209-211`).

### Nits

- **N1. Smallest edit for (B).** Layer: `_hasCancel => phase == RequiredPhase.waiting`. Controller: `cancelRequiredUpdate` ends the run only in waiting, so a tap that lands on a frame not yet rebuilt cannot cancel (`app_update_controller.dart:368-377`). Fix the comment and fallback at `required_update_layer.dart:120-122`. Keep `_endRequiredRun` unchanged. [codebase-details, design, zoom-out]
- **N2. Smallest edit for (A).** A lenient manifest bool (on only for JSON `true`, written by `toJson` only when true, not in `manifestKey`, not `mandatory`); `isHomeLocked` beside `isRequired`; one condition at `:567`; the restore-time notify; one allow-list wrapper at `home.dart:2779`; the card line. [zoom-out, codebase-details, inventive-catalyst]
- **N3. Publish script.** `LOCK_HOME=yes|no`, asked after `ask_required` only when `REQUIRED_BELOW` is set; checked before the build; never read from the live manifest except for a warning; written next to `mandatory` in `write_manifest` (`tools/github_publish.sh:268-290`); read back like `check_required_written` (`:245-250`); a summary line with a warning when a live lock is dropped. `setup_case` must export `LOCK_HOME=no`. A JSON-bool reader is needed (only `json_number`/`json_string` exist). Open: no terminal and no variable means stop, or off. [readiness, codebase-details]
- **N4. Back key and user change do not depend on Cancel.** `RequiredUpdateBackDispatcher` reads only `isBlocked`; `endRequiredRunUnlessUser` calls `_endRequiredRun` directly (`app_update_controller.dart:386-389`). Back under the layer stays consumed; the Android Home button sends the app to the background with the run kept. Logout cannot be reached under the layer; a forced logout still ends the run. [codebase-details, readiness]
- **N5. The lock is per phone.** The next user after a logout gets a locked Home; the reminder stays per user. [readiness, structural]
- **N6. Build (B) and (A) as separate commits**, so the lock can be reverted on its own. [readiness]
- **N7. English only** (design item 13). The lock texts are the ones a worker most needs; keep sentences short and pair them with an icon. [comprehension]
- **N8. Doc hygiene.** Section 14 says "Not committed", but 76d7b33f4 exists. Leave section 14 as history and record the commit in a new section. [structural]

## 3. Goals vs. Non-Goals

**Goals**

1. A release marked required can also lock Home on phones below N, chosen per release by the publisher.
2. While locked, only the allow-listed Sync tiles, the update card and the side menu work on Home; every other tile is visibly off, announced as off, and says why.
3. The lock is worked out from data the app already keeps (saved manifest and build number), shows at start before the file check, and ends by itself when the phone is updated, when a newer release with the switch off reaches the phone, or when the release can never install.
4. Once a required update starts, the worker cannot leave it while it makes progress; Cancel only while waiting for a connection.
5. No phase can hold the worker for ever: every phase without Cancel has a no-progress exit.

**Non-goals**

- Closing screens that are open when the lock starts. Only Home locks.
- Locking side-menu pages, notifications or routes outside the Home grid.
- Locking or changing builds already in the field.
- A grace period or an offline exemption (rejected by the owner).
- Stopping or deleting a download (pause faults, design item 2).
- An exit for a live but slow download (accepted risk).
- Changing the run's rules 1 to 8, Back handling or ruling 5, except where listed in section 5 below.

## 4. Alternatives weighed

**For (B), the Cancel rule**

| Alternative | For | Against | Lens |
| --- | --- | --- | --- |
| (B) as written | Simple; the worker finishes in one sitting | Traps in preparing and verifying (B2); waiting Cancel text false (B1) | owner |
| **(B) plus a no-progress watchdog (recommended)** | Keeps "no exit while moving"; removes every trap; reuses "Stop waiting" | A second exit button in more phases; owner sets T | design, inventive, readiness, structural, comprehension |
| No Cancel only while locked | Cancel buys nothing on a locked Home anyway | Contradicts (B) for lock-off releases | zoom-out, inventive |
| Keep the layer as built; build only (A) | Smallest; no test rewrites | Does not meet the owner's (B) | zoom-out |
| Download before the tap (no install attached) | The no-exit time shrinks to seconds of copy and install | Relaxes rule 1; mobile data before any tap; new trigger | inventive |
| Tell the size and "cannot be stopped" before the tap | Workers choose when to tap | Only words; does not remove traps | design |

**For the waiting Cancel (B1)**

| Alternative | For | Against | Lens |
| --- | --- | --- | --- |
| **Fix the words: "Back to Home", "tap Try again on Home" (recommended now)** | Text only; matches the code | The worker taps again later | zoom-out, inventive, readiness |
| Keep the automatic restart after the run ends | Matches "continues in the background" | New flag; rules 1 and 3 reworded; new tests | design, inventive |

**For (A), the lock**

| Alternative | For | Against | Lens |
| --- | --- | --- | --- |
| **Derived getter `requiredNow && lockSwitch`, as a `ValueListenable` (recommended)** | No stored state; survives restart through `toJson`; ends by itself | Must notify before the file check (M3) | all |
| A stored "locked" flag | Known at once | Section 8 rejected it: it can lock a phone with nothing to install | structural, design |
| Reuse the layer over the whole app | Tested | Covers the side menu and the card | design |
| **One allow-list wrapper at `home.dart:2779` (recommended)** | One place; new tiles locked by default | Holes outside the grid stay | zoom-out, design, codebase |
| Never skip a check while locked, even during a run | Simplest rule | Can end a running update part-way (M1) | design, structural |
| **Never skip while locked and no run; 10-minute limit (recommended)** | Protects the run; limits GitHub load | One more condition | design |

## 5. Key Decisions & Staging for Next Steps

### The plan (owner's decisions of 2026-12-18)

This section is the input for the next draft of `docs/designs/required-update.md`. It replaces the plan as first stated in the Overview where they differ. "Decided" = the owner said so; "proposed" = the author's default, open until the owner confirms.

**A. Home lock (decided).**
- A new optional manifest key (working name `lockHome`; not `mandatory`, which old builds read as the tag). Set per release by the publish script, asked only when N is set, never carried to a later release. With no terminal and no variable it is off, the same as `REQUIRED` today (`tools/github_publish.sh:219-232`) (proposed).
- Locked = the manifest requires this build, the release is not refused, and `lockHome` is true. Worked out from the saved manifest, not stored separately, and kept apart from "Blocked" (the layer).
- When locked, every Home tile except Sync (`syncDataLabel` only, proposed) is greyed out and opens nothing. A tap on a grey tile shows "Update required. Sync your records, then tap Update now." (proposed). Screen readers are told the tile is off.
- Usable while locked: Sync, the update card, the whole side menu (profile QR, Home, View downloaded data, Check for updates, Logout), logout and login.
- Screens already open when the lock starts are not closed; the worker can finish and save the form (proposed).
- The lock starts as soon as the app knows: at app start (not only when Home builds), and before the saved file is checked.
- While locked and with no run active, a background check is never skipped, at most once every 10 minutes (`app_update_controller.dart:567`).
- The lock ends when the phone is updated, or when a newer release has the switch off. A 404 or an "up to date" answer also ends it, as it clears the saved update today (proposed: no change).
- A release that can never install (bad checksum, file missing) keeps the lock until a fixed release reaches the phone (proposed).

**B. No Cancel in the app, for every required update, lock on or off (decided).**
- Phases checking, preparing, downloading and verifying lose Cancel. Copying, confirm and installing have none today. Android's own Cancel on its install screen stays (ruling 5).
- Waiting (the connection is lost and the download waits to restart) keeps one exit, named **"Back to Home"**, not Cancel. It ends the run and the automatic restart, as Cancel does today; the card then shows "Try again", which starts the required update again with the records check. The layer text becomes: "The download stopped because the connection was lost. Tap Back to Home. When you have a connection, tap Try again on the update card." (decided: text change only, no background restart.)
- **"Stop waiting" in every phase without an exit (decided).** After 5 minutes with no progress, the layer shows "Stop waiting", which ends the run. Progress means new bytes while downloading, or any new installer state. A slow download that still moves never shows it; the worker stays until it ends (accepted risk). It replaces nothing: copying, confirm and installing keep today's 5-minute "Stop waiting".
- Before the tap, the reminder and the card say: "You cannot use the app until the download finishes." (proposed).
- A worker who never taps works as usual when the lock is off (D2 stays for lock-off releases). The owner accepts that no Cancel with the lock off is a trade-off, not enforcement.

**C. Stuck record (proposed runbook, ruling 2 to be confirmed again under the lock).** First, another user with zero unsynced records logs in on the phone and installs; the stuck record survives the update. Clear storage only as a last step, on the supervisor's decision, because it deletes every unsynced record on the phone.

**D. Build order (proposed).** Two commits: (B) first (layer exits, watchdog, texts, tests repointed from `cancelRequiredUpdate` to `endRequiredRunUnlessUser`), then (A) (manifest key, script, lock value, start at app init, never-skip, Home wrapper, tile message). Per-test baseline 76d7b33f4 with a named list of tests expected to change.

### Questions for the owner

Answered on 2026-12-18: 1, 2 and 3 (see "The plan"). Questions 4 to 10 have a proposed default in "The plan", open until the owner confirms.

1. **Waiting Cancel (B1).** Fix the words (the download stops, "Try again" on Home), or keep the automatic restart going after Cancel?
2. **Watchdog (B2).** May "Stop waiting" (or Cancel) show after T minutes with no progress in checking, preparing, downloading and verifying? Which T? A slow but live download still keeps the worker.
3. **What (B) is for (M4).** Confirm (B) for lock-off releases too, knowing workers can avoid the layer by not tapping. Show the APK size and "cannot be stopped" before the tap?
4. **Never-skip and a running update (M1).** Never skip only while no run is active, with the 10-minute limit?
5. **404 and "up to date" (M2).** Do they end the lock?
6. **Can-never-install releases (M6).** Lift the lock after a checksum or "file missing" failure? What of no space and install permission blocked by policy?
7. **Sync allow-list (M9).** `syncDataLabel` only, or also stock sync, beneficiary ID download, Data Share?
8. **Locked tile tap (M7, M8).** A message with the reason (texts in M7)?
9. **Stuck record (B3).** Approve the runbook: another user with zero records installs first; clearing storage last, approved by whom? Re-confirm ruling 2 under the lock.
10. **Script with no terminal and no variable (N3).** Stop, or switch off?

Answered by the owner's plan: predecessor questions 1 (never skip while locked), 5 (whole side menu usable) and the goal (stop work on a bad build). Still open from it: 2, 3, 4, 6 (open forms finish and save?), 7, 8, 10.

### What the change replaces or edits in `docs/designs/required-update.md`

Do not renumber: D1 to D7, rulings 1 to 5, and items 1 to 18 are cited by number. New decisions go at the end of section 3, new rulings at the end of section 12, new items at the end of section 13.

**Header**

- Status: add a 2026-12-18 line for this change; the line "item 18 added … no design change" is superseded.
- Base: 76d7b33f4. Brainstorm record: add this brief.

**Sections**

| Section | Action | What |
| --- | --- | --- |
| 1 Problem | Edited | Last paragraph ("A required update is not a lock on the app … marked for later") replaced by the lock for lock-on releases and no Cancel before waiting. |
| 2 Terms | Edited | "Blocked": add "not the Home lock". New terms after "Layer": "Lock switch" (manifest key), "Home locked" (derived value). Others unchanged. |
| 3 Decisions | Edited | Intro: "D8 and D9 added on 2026-12-18". New D8 (Home lock) and D9 (Cancel only in waiting; no-progress exit, if ruled). |
| 4 Goals | Edited | Goal 3 "with Cancel" becomes "Cancel only while waiting for a connection". New goal for the lock. Non-goal "Locking the app until the worker updates" replaced (whole-app lock, closing open screens, side-menu pages are non-goals). Non-goal "Stopping a download. Cancel ends the block…" edited by question 1. Add "a grace period or an offline exemption". |
| 5 What exists today | Edited (additions) | The skip in `_check`; Home builds tiles in one place; `HomeItemCard` has no enabled state; `start()` is called from the card; the restore notifies after the file check. |
| 6.1 | Edited | Second manifest key (lenient bool, `toJson`, not in `manifestKey`, not `mandatory`) and pure `isHomeLocked`. |
| 6.2 | Edited | New items 8 onwards for the lock question, summary, read-back, `setup_case`. Items 1 to 7 unchanged. |
| 6.3 | Edited | Members table: lock getter or `ValueListenable`. "End" paragraph and end-cause row "Cancel on the layer": only from waiting; Home locked when the switch is on. Background-check paragraph: precedence of the run's skip over "never skip" (M1). Rule 7: Cancel no longer lands while a tap is pending; its "few milliseconds" difference now applies only to a user change or "Stop waiting". "Cancel." paragraph: does nothing except in waiting (reconcile with section 14's no-phase row). Last paragraph ("Cancel does not stop a download…") replaced per question 1. Rule 1 and rule 3 edited only if question 1 picks "keep the restart". Rules 2, 4, 5, 6, 8, "Start" and "No Cancel in the confirm phase" unchanged. |
| 6.4 | Edited | Enum and rows 1 to 13 unchanged. Phase/Cancel table: checking, preparing, downloading, verifying Cancel "Yes" becomes "No", their "Card after Cancel" cells emptied; waiting row text and card cell per question 1. Bullet "Stop waiting" edited per question 2. Bullet "Waiting" kept (Cancel still there). New bullet stating D9. Layer texts per M7. |
| 6.5 | Edited | Install-trigger "Limit" (the escape was "Checking the update with Cancel"). User change: the lock is per phone. Layer, Back key, `PopScope`: unchanged. |
| 6.6 | Edited | "Records that never sync": "keeps working on its old build" is false when the lock is on. Table and popup unchanged. |
| 6.7 | Edited | Pointer to the card's lock line. Reminder rules unchanged (ruling 4). |
| 6.8 Cases | Edited | Edited rows: "Required release, then a normal one" (switch not carried: fleet unlocks); "Worker on a form…" (form stays, Home locked on return); "The install step finds another release, or none" (404/up to date per question 5); "Internet lost mid-download", "No connection for a long time", "Wi-Fi with no internet" (Cancel returns to a locked Home); "No space, checksum wrong, file missing" and "Install permission off" (lock per question 6); "APK refused" (no lock); "App killed or phone restarted mid-run" (opens locked); "Clear storage" (lock goes, data lost); "Second user logs in" (lock per phone); "A background check from Home's opening…" (more often); "The worker cancels on Android's screen" (locked Home); "A normal one-tap update… turns required" (Home can lock then). Replaced: "Cancel, then the card while the download goes on". New lock rows at the end. |
| 6.9 (new) | New | Home lock: derived value, early notify, never-skip rule and precedence, allow-list wrapper, accessibility, open screens not closed. |
| 7 Files | Edited | Rows for manifest, decisions, controller, layer, card, script and tests edited; new rows `lib/pages/home.dart`, `lib/widgets/home/home_item_card.dart` (or a new wrapper file), lock tests. Possibly `lib/app.dart` (earlier `start()`). Closing line stays unless question 1 needs the downloader. |
| 8 Alternatives | Edited | "A yes/no flag per release" (the lock accepts this trade-off on purpose); "Greying out each tile and button" (rejection stands for the run; the lock uses one wrapper); "Work allowed during the download…" ("except by Cancel" now false); "A stored 'blocked' flag" (the lock is derived). "Cancel pauses/deletes the download": moot, kept. "A time limit on the wait for a connection": unchanged. Append "Cancel in every phase" (rejected by D9) and the lock alternatives of section 4 above. |
| 9 Risks | Edited | Replaced: "The worker can cancel every time"; "Cancel does not stop the download". Edited: "Nobody can see…" (locked phones); "Builds in the field ignore N" (and the switch); "A record that never syncs" (phone cannot work); "Killing the app mid-download" (now the only exit from a long download; reopens locked); "The manifest is not signed" ("a block that Cancel ends" no longer true); "A release cannot be made required after publishing" (same for the lock); "A live manifest edited by hand"; "Home's card is replaced during a run" (now a trap without the watchdog). New: a phase with no exit (B2), 404 clears the lock, a broken lock release, the lock late after restart, one bar of signal locking a worker for the day. Others unchanged. |
| 10 Test plan | Edited | Replaced: "Cancel in each phase that has one … Cancel during a download leaves it running". Edited: D2 bullet (lock true while `blocked` false), "each end cause", the rule 7 test, "`checkForUpdate()` during a run", "`requiredNow`…", "without the key", layer tests "works after Cancel" and "each phase's buttons". New: watchdog, lock, wrapper, script cases (M5). No-regression: baseline 76d7b33f4 with a named expected-change list; mutation scope adds the lock and watchdog. Phone checks: 2, 5, 8, 10, 11 unchanged; 1, 4, 6, 7, 9, 12 edited (Cancel only after waiting; locked Home); 3 replaced; new checks from implementation-readiness (offline cold start locked; slow link with no Cancel; swipe-away then reopen; flight mode then Cancel in waiting; Wi-Fi with no internet in preparing; battery saver on Android 14; production Sync under the lock; side-menu items and another user; switch-off release unlocks without restart; revoked token; TalkBack and grey SVG/labels). |
| 11 Build order | Unchanged | It records the first build. The new order goes in a new section 15. |
| 12 Rulings | Edited | "No question is open" edited; new rulings 6 onwards from the questions above. |
| 13 Marked for later | Edited | See the item list below. |
| 14 As built | Unchanged | History. Its "Not committed" stays as written; record 76d7b33f4 in section 15. |
| 15 (new) | New | "Change of 2026-12-18": what differs, build order ((B) and (A) as separate commits), baseline, results. |

**Decisions D1 to D7**

| # | Action | Why |
| --- | --- | --- |
| D1 | Edited (check only) | The decision holds for normal updates. The check gains the `LOCK_HOME` helper addition and the 76d7b33f4 baseline. |
| D2 | Superseded for lock-on releases by new D8; kept for lock-off releases | Its check ("no tap leaves `blocked` false") stays true because the lock is not `blocked`. "After Cancel" is now reachable only from waiting. |
| D3 | Unchanged | Count rules do not change. |
| D4 | Narrowed by new D9 | "Cancel ends the block" applies only in waiting. The check "Cancel in each phase that has a Cancel" stays; the set shrinks to {waiting}. |
| D5 | Unchanged | Still one tap. |
| D6 | Unchanged | The lock line is extra. |
| D7 | Edited | (A) changes an existing flow (Home tiles); the "no data loss" part conflicts with clear storage as an exit (B3); file list and baseline change. |

**Rulings 1 to 5**

| # | Action | Why |
| --- | --- | --- |
| 1 | Superseded | Under (B) there is no Cancel during a download, and Cancel in waiting stops the restart (B1). Keep the text; add a note pointing to D9 and question 1. |
| 2 | Holds in text; re-confirm | Given without a lock; with the lock on, a stuck record stops all work (B3). |
| 3 | Unchanged | Still per user; it is also the lighter exit for B3. |
| 4 | Unchanged | Reminder once per app start per user. |
| 5 | Holds | D9 extends "no Cancel on the layer" from confirm to the earlier phases. |

**Section 13 items**

| # | Action | Why |
| --- | --- | --- |
| 1 | Edited | More urgent: with the lock on, the phone cannot work. Add the runbook (question 9). |
| 2 | Edited (moot for required updates) | No Cancel during a download any more; keep the row for normal updates. |
| 3 | Unchanged | |
| 4 | Unchanged | |
| 5 | Edited | A connection that closes part-way is now held under a layer with no Cancel; covered only by the watchdog. |
| 6 | Edited | "Stop waiting" after a fixed time now also covers the watchdog phases (question 2). |
| 7 | Unchanged | Cancel stays on the waiting screen. |
| 8 | Edited | Add locked phones and run telemetry (M12). |
| 9 | Unchanged | |
| 10 | Unchanged | |
| 11 | Edited | The same applies to the lock switch. |
| 12 | Edited | Field builds also ignore the switch and keep Cancel. |
| 13 | Edited | Add the lock texts. |
| 14 | Edited | The card's lock line has no host test either; the tile wrapper should be its own testable widget. |
| 15 | Unchanged | |
| 16 | Edited | Now a trap without Cancel unless the watchdog is built. |
| 17 | Unchanged | |
| 18 | Replaced | "Built on <date>, see section 6.9 and D8", keeping its still-open parts (questions 5 to 10 above). |
| New 19+ | New | A phase with no exit if the watchdog is not built; lock telemetry; "keep the restart after Cancel" if question 1 picks the words; download before the tap (alternative). |

### Recommended shape, if the owner agrees

1. **(B), first commit.** `_hasCancel` and `cancelRequiredUpdate` only in waiting; waiting texts and "Back to Home" per question 1; the no-progress watchdog in checking, preparing, downloading and verifying (bytes as progress while downloading); errors from `download()` become failures; the layer's no-phase fallback shows an exit. Rewrite the Cancel tests to end runs through `endRequiredRunUnlessUser`.
2. **(A), second commit.** Manifest key and `isHomeLocked`; controller `ValueListenable` and early notify; never skip while locked and no run active, with the 10-minute limit; script question; tile wrapper with semantics and a reason on tap; the card's lock line.
3. **Checks.** `flutter analyze`; per-test comparison against a 76d7b33f4 worktree with the named expected-change list; mutation run over the new branches (manifest, `isHomeLocked`, allow-list, getter and notify, the condition at `:567`, the Cancel guard, the watchdog, the layer's Cancel set, the script); phone checks of section 10 plus the new ones.

**Before the first lock-on release:** the owner approves the runbook for a stuck record and for undoing a bad lock (a release with the switch off, picked up by the never-skip check or "Check for updates").
