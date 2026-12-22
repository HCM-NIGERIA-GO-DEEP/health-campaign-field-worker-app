# Goldfish Annotated Review Report

**Status:** rounds 1, 2 and 3 resolved. Round 3 ran on draft 4 and was not clean (0 Blocker, 9 Major after merging). The owner ruled on the escalated item 1 on 2026-12-17: option (a). Every round 3 fix is applied in draft 5 of the target, which has not been reviewed. The owner's gate is open: approve the design, or run round 4. The review has not converged (that needs 2 clean rounds in a row; the cap is 5 rounds).

**Target:** `docs/designs/required-update.md` (full file, draft 1, 341 lines)

**Round 1 reviewers (fresh context, read-only):**

| Id prefix | Reviewer | Blocker | Major | Nit |
| --- | --- | --- | --- | --- |
| S | `egm-structural` | 1 | 10 | 10 |
| R | `egm-implementation-readiness` | 5 | 13 | 8 |
| D | `egm-design` | 1 | 10 | 7 |
| C | `egm-codebase-details` | 5 | 8 | 9 |
| | Total: 87 findings, 41 after merging duplicates | 12 | 41 | 34 |

**Round result:** not clean. All four reviewers said draft 1 could not be built as written.

**What was checked, and how.** The reviewers read the code; they ran no test and no phone. The author re-read these cited places in the source before changing the design: `app_update_controller.dart:195-290`, `420-565`, `572-864`; `installer_card.dart:20-290`; `digit_installer.dart:280-430`; `native_background_bridge.dart` (whole file); `lib/app.dart:385-475`; `tools/github_publish.sh:135-360`; and by `grep`/`sed` the lines cited for the op-log flag, the "No internet" popup, the Android confirmation receiver, the session clean-up, and the Back flag in the Android manifest. The reviewers' statements about `BackgroundDownloadService.kt` and `oplog.dart` line ranges were not re-read line by line by the author.

Finding ids are `<reviewer>-1-<their number>`, with B, M or N for the grade the reviewer gave. Grades are the reviewers'; none was changed.

## Design changes made in draft 2

These five changes answer most of the Blockers. Each is the smallest change that removes the fault.

| # | Change | Why |
| --- | --- | --- |
| 1 | **Cancel no longer pauses the download.** Cancel ends the block; the download finishes in the background and ends at "Install now". | The app has never called pause. The native stream stays open after a pause, so a resumed download reports every event twice and "Install now" can wait for ever (C-1-1, D-1-M6, re-read in `native_background_bridge.dart:48-55`). **This changes the default the owner was shown. It is question 1.** |
| 2 | **The card keeps the install trigger; only its gate changes** (`mayContinueNow`). The layer starts nothing. | Draft 1 let the layer start the install, but every message is shown by the card from the value its own call returns. Three reviewers found no way for the result to reach the worker (R-1-B2, S-1-M2, D-1-M1, C-1-8). |
| 3 | **The phase function has five named inputs and a full table.** | Draft 1 could not tell "download asked, no state yet" from "nothing moves", nor "verified, install to come" from "verified, nothing will install" (D-1-B1, R-1-B3, S-1-M1, C-1-6). |
| 4 | **No Cancel while the file is copied to Android.** Cancel returns on Android's confirmation step. | Draft 1 said both "the layer goes at once" and "the layer shows Cancelling" (S-1-B1, R-1-B1, D-1-M2, C-1-9). Android opens its confirmation screen from native code, so an unblocked worker could get it over a form. |
| 5 | **The "rejected records" proposal is removed.** | The flag it relied on marks rows that clear by themselves; rows the server refuses when sent are never flagged (C-1-4). It is question 2. |

## Prioritized Findings & AI Suggestions

### Blockers

**[1] Cancel during a download depends on a pause that does not work** — C-1-1 (B), D-1-M6, R-1-M5, C-1-3 (B), S-1-M10
* **Affected scope:** draft 1 lines 146, 158-160, 240, 258, 288, 316 (sections 6.3, 6.4, 6.8, 7, 9, 10).
* **Discrepancy:** the bridge closes its stream only on completed or failed; a pause before the service has the task is lost; a pause can take 30 s or lose to a failure; a late event is applied, not ignored.
* ***AI Suggestion:*** PROPOSE FIX (by another route than the reviewers proposed).
* ***Justification:*** the reviewers proposed to fix the bridge. That edits a package normal updates share, against D1. Not using pause removes all four faults with no native or package change.
* ***Applied:*** section 6.3 "Cancel", section 6.4 table, section 5 last bullet, section 8 row "Cancel pauses the download", question 1. Line 240's case is replaced by "Cancel, then a tap on the card while the download goes on".

**[2] Cancel while the file is copied contradicts itself** — S-1-B1, R-1-B1, D-1-M2, C-1-9
* **Affected scope:** lines 38, 40, 143-150, 163.
* ***AI Suggestion:*** PROPOSE FIX.
* ***Justification:*** two reviewers proposed "end at once and remember"; two proposed "stay blocked and show Cancelling". The second is safer, and having no Cancel for those seconds is simpler than either: no remembered state.
* ***Applied:*** phase "copying" has no Cancel (section 6.4); `_installCalled` makes the time before the first install state part of it (row 7); rule 5 of section 6.3 drops a confirmation wait that arrives with no run; the D2 and D4 checks are reworded.

**[3] The phase function cannot produce its table** — D-1-B1, R-1-B3, S-1-M1, C-1-6, S-1-N8
* **Affected scope:** lines 141, 154-166.
* ***AI Suggestion:*** PROPOSE FIX.
* ***Applied:*** section 6.4: enum, signature, 12-row table in match order, sources of `_installCalled` and `_confirmed`. The "nothing moves" check is in one place, the controller's `notifyListeners` override (section 6.3).

**[4] The result of the layer's install step has no route to the worker** — R-1-B2, S-1-M2, D-1-M1, C-1-8
* **Affected scope:** lines 133-136, 175, 181, 251.
* ***AI Suggestion:*** PROPOSE FIX (by another route).
* ***Justification:*** the reviewers proposed a stored "last result" that the card reads. Keeping the trigger in the card needs no new field and no new consumer.
* ***Applied:*** section 6.5 "Install trigger", `mayContinueNow`; section 6.3 sentence under the end table; section 8 row "The layer starts the install step". The limit (the card must be in the tree) is stated.

**[5] The layer is told to use private members** — R-1-B4
* ***AI Suggestion:*** PROPOSE FIX.
* ***Applied:*** section 6.3 table of public members. `continueRequiredUpdate` is not needed after [4].

**[6] The card widget tests of D6 cannot be written** — R-1-B5
* **Discrepancy:** the card reads the controller singleton, `SyncBloc` and the logged-in user; no test mounts it.
* ***AI Suggestion:*** PROPOSE FIX (by another route).
* ***Justification:*** the reviewer proposed a constructor argument and bloc fakes. The smaller change keeps the card's logic in pure functions and the controller, tests those, and checks the wiring on the phone, as the installer does today.
* ***Applied:*** D5 and D6 checks; section 10 sentence on the card's wiring; section 8 last row; phone check 9.

**[7] Three statements of today's behaviour are wrong** — C-1-2 (B), C-1-5 (B), S-1-N3
* Line 72 (which buttons set `_request`), line 237 ("Resume download" after a restart).
* ***AI Suggestion:*** PROPOSE FIX. ***Applied:*** section 5 bullet 6; section 6.8 "App killed" row.

**[8] The premise of the "rejected records" proposal is wrong** — C-1-4 (B), R-1-M6
* **Affected scope:** lines 29, 202-210, 255, 284, 337.
* ***AI Suggestion:*** PROPOSE FIX.
* ***Applied:*** section 6.6 "Records that never sync"; `packages/sync_service` removed from section 7; step 7 removed from the build order; term "Unsynced records" says op-log rows; question 2 rewritten. The stuck-record sentence is now in both popup texts.

### Major

| # | Finding | Ids | Suggestion | Applied in draft 2 |
| --- | --- | --- | --- | --- |
| 9 | Start "before the first await" does not match `runAction`, which opens with `await start()`; no-user and busy cases unstated | S-1-M6, R-1-M2, C-1-7 | PROPOSE FIX | Section 6.3 "Start": guards with no await, run and `_busy` set, then `await start()`; no user id; failed guard. |
| 10 | `_endRequiredRun()` only clears a field; `_request` kept after a user change or "Stop waiting" lets the card install unblocked | S-1-M4, D-1-M10, C-1-10, R-1-N5 | PROPOSE FIX | Section 6.3 "End" (always drops `_request`), rule 3. The generation counter of draft 1 is removed: rule 1 replaces it. |
| 11 | "Install now" counts only after a possible full download; `retry` with the file gone downloads with no count and no `_request`; `download` missing from the table; "anyway" actions drop `_request` before doing nothing | D-1-M10, R-1-M3, S-1-N2, C-1-19 | PROPOSE FIX | Section 6.6 table, all six rows; rule 4. |
| 12 | Cancel during the server check: no checks in `runAction`'s own awaits, outcome unnamed, `_busy` stays set | R-1-M4 | PROPOSE FIX | Rule 1 (checked right before each download and install call, returns "skipped"); section 6.4 "checking" row. |
| 13 | "Stop waiting" after 60 s can unblock while an install still finishes; no owner, no test | D-1-M3, R-1-M12, S-1-M5, C-1-17 | PROPOSE FIX (in part) | 5 minutes, warning text, timer in the controller, end-table row, a test. Not taken: asking Android whether the session still exists (a native call). |
| 14 | With no connection the waiting phase never ends, against "ends after 3 restarts" | D-1-M5 | PROPOSE FIX | The reviewer's second option: honest text on the layer and in sections 6.4, 6.8 and 8. No time limit. |
| 15 | Back: a popup under the layer receives Back, and predictive back is on | D-1-M9, C-1-11, R-1-N3 | PROPOSE FIX | Section 6.5 "Back key": root dispatcher plus `PopScope`; host test for the dispatcher; phone checks 1 and 2. Marked INFERRED. |
| 16 | The publish script can drop N when `/latest` lags | D-1-M7, C-1-12 | PROPOSE FIX | Section 6.2 step 2 and a test case. The list order is marked INFERRED and checked in the dry run. |
| 17 | A requirement cannot be withdrawn | D-1-M8 | PROPOSE FIX | `REQUIRED=clear` (section 6.2 steps 3, 4, 6). |
| 18 | Publish script details open: accepted answers, position, early returns, test of the read-back, the helper | R-1-M10, S-1-N7, D-1-N7, C-1-21 | PROPOSE FIX | Section 6.2 steps 1, 3, 7 and the helper sentence. |
| 19 | An old Android confirmation screen can install over new records; no phone check | D-1-M4 | PROPOSE FIX (in part) | Phone check 8; risk row says what follows. A native change is not added now: it exists today for normal updates and needs its own approval. |
| 20 | The D6 check does not match the design; question 4 contradicts D6; the reminder has no trigger | S-1-M7, R-1-M7, D-1-N5 | PROPOSE FIX | D6 check; section 6.7 (`reminderDue`, `markReminded`, the card's timer, mark on OK); question 4 now asks only how often. |
| 21 | D7 "no data loss" has no check | S-1-M8 | PROPOSE FIX | D7 check; layer test "a child keeps its state". |
| 22 | The install step finding another release has no row | S-1-M3 | PROPOSE FIX | End table row 4; section 6.8 row. |
| 23 | "Required" is three predicates; `requiredNow` reads a manifest that outlives the card | R-1-M1, D-1-N3, C-1-18, S-1-N1 | PROPOSE FIX | Section 2 rows "Required", `requiredNow`, "Layer", "Phase"; code of `requiredNow` uses `_shown`. |
| 24 | Section 7 is not an exact list; three "new" test files exist; the regression proof skips `packages/digit_installer` | R-1-M8, C-1-13, C-1-20, D-1-N4 | PROPOSE FIX | Section 7 with Create or Modify per path; D1 check; section 10 "Proof of no regression". |
| 25 | Tests need more than the existing fakes | R-1-M9 | PROPOSE FIX (in part) | The pause fakes are not needed after [1]. Layer tests that need a blocked controller go in a new group of the existing controller test file, so no fake is moved or renamed. |
| 26 | `lib/app.dart` wiring unclear (who builds the `Stack`, where the `Banner` sits) | R-1-M11, C-1-17 | PROPOSE FIX | Section 6.5 "Where". |
| 27 | Build order has no checkpoints; two triggers between steps 4 and 5; mutation method unnamed | R-1-M13 | PROPOSE FIX | Section 11; the trigger never moves, so the two-trigger gap is gone; mutation method in section 10. |
| 28 | Two alternatives rejected by attribution | S-1-M9, D-1-N2 | PROPOSE FIX | Section 8 rows 3 and 5. |
| 29 | Card result missing for two phases, and when the native call fails | S-1-M10 | PROPOSE FIX | Section 6.4 "Card after Cancel" column; section 6.3 "Cancel". |

### Nits

| # | Finding | Ids | Suggestion | Note |
| --- | --- | --- | --- | --- |
| 30 | No security statement | D-1-N1 | PROPOSE FIX (in part) | Risk row "The manifest is not signed". |
| 31 | `isRequired` should also need N <= the offered version code | D-1-N1 | DECLINE | No behaviour changes: a phone below the offered release is required either way, and a phone at or above it is offered nothing. |
| 32 | "10 places" is 15 calls, 9 with no tap | C-1-14, S-1-N9 | PROPOSE FIX | Section 6.5, section 8. |
| 33 | "handles every tap" | C-1-15 | PROPOSE FIX | Section 5 bullet 1. |
| 34 | "reopens by its icon": a notification also reopens | C-1-16, D-1-N6 | PROPOSE FIX | Section 5 bullet 8; layer text. |
| 35 | "about a minute" has no source | D-1-N6 | PROPOSE FIX | Removed. |
| 36 | "two message texts" unnamed | S-1-N9, R-1-N1 | PROPOSE FIX | Section 7 names the functions; section 6.6 gives both texts. |
| 37 | Popup texts name one button when four can lead there | R-1-N4 | PROPOSE FIX | "start the update again", "start the update from the card". |
| 38 | Count function built at the tap: normal updates too? | R-1-N2 | PROPOSE FIX | Removed: the card passes its count function as today. |
| 39 | Trigger needs an in-flight guard | R-1-N6 | CONTEST | The trigger stays in the card, whose guard exists: `readyToContinue` is false while `_busy` (`app_update_controller.dart:224-231`). |
| 40 | Old tag removal and `_Header` parameter not stated | R-1-N7 | PROPOSE FIX | Sections 6.1 and 6.7. |
| 41 | Bare file names against the path rule; D5 check names the wrong test level; D3 "only from Home" has no check; "All releases" non-goal dropped; questions 2 and 3 not marked in the text; phone checks lack pass conditions; push tap wording differs from the brief; hand-edited manifest wording | R-1-N8, S-1-N4, S-1-N5, S-1-N6, S-1-N10, D-1-N7, C-1-22 | PROPOSE FIX | Full paths throughout; D3 and D5 checks; non-goals; question marks in sections 6.3 and 6.6; phone-check table with a "Pass when" column; sections 6.8 and 9. |

## Counts

* Merged issues: 41. PROPOSE FIX applied: 39 (5 of them by another route than proposed, 3 in part). CONTEST: 1. DECLINE: 1. ESCALATE: 0.
* Open with the owner: questions 1 to 4 of the target's section 12. Questions 1 and 2 are new defaults that come from this round.
* Not verified by anyone: every phone behaviour (Back, the confirmation screen after a kill, slow installs); the order of GitHub's releases list.

# Round 2

**Target:** `docs/designs/required-update.md` (full file, draft 3: draft 2 plus the owner's four rulings and section 13; 504 lines). Draft 3 is kept at `C:\Users\beehyv123\AppData\Local\Temp\claude\s\910954203454\scratchpad\required-update\required-update.draft3.md`.

**Round 2 reviewers (fresh context, read-only; none read this report):**

| Id prefix | Reviewer | Blocker | Major | Nit |
| --- | --- | --- | --- | --- |
| S | `egm-structural` | 0 | 4 | 8 |
| R | `egm-implementation-readiness` | 1 | 6 | 4 |
| D | `egm-design` | 0 | 5 | 5 |
| C | `egm-codebase-details` | 1 | 5 | 8 |
| | Total: 47 findings, 30 after merging duplicates | 2 | 20 | 25 |

**Round result:** not clean. 1 Blocker and 12 Major after merging. The two Blockers are one issue. The result was decided before any fix was applied. All four reviewers ran; none was retried.

**Settled in round 1 and not raised again:** item 31 (`isRequired` and the offered version code, declined) and item 39 (in-flight guard of the trigger, contested). No fixed finding of round 1 was raised again in the same form. Items 2 to 6 below are new faults in parts that round 1 rewrote: the phase table, the end causes, and Cancel.

**What was checked, and how.** The reviewers read the code and ran nothing. The author re-read these places before changing the design:

- `app_update_controller.dart:70-100`, `212-248`, `318-352`, `385-412`, `478-488`, `520-552`, `619-631`, `652-665`, `706-744`.
- `installer_card.dart:88-150`, `228-236`, `455-520`.
- `lib/data/sync_service_mapper.dart:105-157`.
- `tools/github_publish.sh:53-59`, `138-192`, `220-234`, `292-352`; `tools/test/github_publish_test.sh:30-135` and the list of its test functions.
- The Flutter 3.22.2 source on this machine: `packages/flutter/lib/src/widgets/navigator.dart:3515-3532`, `5532-5556`; `widgets/app.dart:1366-1388`, `1820-1830`; `widgets/routes.dart:1806-1822`; `widgets/binding.dart:833`. This turned finding C-2-4 from INFERRED into confirmed by the source; the phone behaviour is still not checked.

Finding ids are `<reviewer>-2-<their number>`. Grades are the reviewers'; none was changed.

## Round 2 findings and what was done

### Blocker

| # | Finding | Ids | Suggestion | Where fixed in draft 4 |
| --- | --- | --- | --- | --- |
| 1 | The new "stale live manifest" stop fails 8 existing publish tests: the fixtures serve live version 2.2.113 and an empty releases list. The stop also rests on the order of the releases list, which GitHub does not document. | R-2-1, C-2-1 (Blocker); D-2-3, D-2-4 (Major) | PROPOSE FIX, by another route | Section 6.2 item 2: the script compares the live version with GitHub's "latest release" from the API, which is the release the script marks itself. Two test helpers get additions; no test function is edited (D1 reworded). New row in section 8; new risk row; section 13 item 15. |

### Major

| # | Finding | Ids | Suggestion | Where fixed in draft 4 |
| --- | --- | --- | --- | --- |
| 2 | An end cause that cannot happen: "the background check finds another release while the download waits". The background check returns "skipped" while a confirmed update is on the card. | S-2-1, R-2-4, D-2-5, C-2-5 | PROPOSE FIX | Row and test removed. Section 6.3 says where another release can be found. New test: `checkForUpdate()` during a run returns "skipped". |
| 3 | A run that ends on Android's confirmation screen left that screen open, and "Open install screen" on the card has no check: a worker, or the next user, could save records and then confirm the install. | S-2-2, D-2-2 | PROPOSE FIX | Rule 5 widened (a run that ends in that state drops the install). New rule 6: "Open install screen" does nothing for a required update unless blocked. Two rows in section 6.6. Tests. |
| 4 | "Try again" after a failed install showed "Checking" with a Cancel while the file was copied to Android, because the copy row needed the "verified" state. | D-2-1, C-2-2 | PROPOSE FIX | Section 6.4, row 8: any state with `installCalled` is copying, above the rows that have a Cancel. Test for "Install now" and for "Try again". |
| 5 | Nothing notified between "install was called" and the installer's first state, so the layer kept its Cancel through the permission read and the file read. | R-2-2, C-2-3 | PROPOSE FIX | Rule 8: one private function checks, sets the flag, notifies and calls `install()`. Cancel does nothing in the copying and installing phases. |
| 6 | After Cancel during the server check, the tap still read the permission and the count, and could open "Sync first" or "Permission needed" over a form. | R-2-3 | PROPOSE FIX, by another route | Rule 7: Cancel, "Stop waiting" and a user change set `_stopped`; the running action returns "skipped" after its next `await`. The proposed single check after the server answer would also have hidden the messages of a run that ends by the tap's own finding. |
| 7 | Back on Android 13+: after a root popup that opened under the layer is closed by code, Flutter tells Android it no longer handles Back, so the next Back sends the app to the background. The card's `PopScope` alone does not hold. | C-2-4 | PROPOSE FIX | Section 6.5, third part of "Back key": the layer stops `NavigationNotification` while blocked and tells Android that Flutter handles Back. Host test. Phone check 2 reworded to produce that popup. |
| 8 | Four acceptance checks had no test in the plan (D2, D3, D5, D7). | S-2-3 | PROPOSE FIX | Section 10: two controller tests and two lines under "Proof of no regression". D7 names the diff base and the five local files. |
| 9 | If Home's card is replaced during a run, the count reads as unknown and no popup shows; the design had no stated result. | S-2-4 | PROPOSE FIX (in part) | Stated as a limit in section 6.5, with a row in sections 6.8 and 9, and section 13 item 16. The behaviour is not changed: the worker taps again. Whether any background job replaces the card is not verified. |
| 10 | The "Stop waiting" test could not run as written (no clock to inject), and what a later state does to `canStopWaiting` was not defined. | R-2-5 | PROPOSE FIX | Section 6.4: `stopWaitingAfter` test argument; every installer state sets `canStopWaiting` to false and restarts the timer. |
| 11 | "Dry run with GET requests only" named a mechanism the script does not have. | R-2-6 | PROPOSE FIX | Section 11 step 2 gives the exact run; the summary gets a `Newest release` line. No flag is added. |
| 12 | The prompt branch of `ask_required` could not be tested: the test harness does not control the terminal. | R-2-7 | PROPOSE FIX | Section 6.2 item 3: pure function `required_choice`, tested by sourcing; an empty `REQUIRED` counts as not set. |
| 13 | The unsynced count was described as every op-log row of the user. It counts listed record types only. | C-2-6 | PROPOSE FIX | Section 2 "Unsynced records"; section 6.8 "Background sync"; new risk row. |

### Nits

| # | Finding | Ids | Suggestion | Where fixed in draft 4 |
| --- | --- | --- | --- | --- |
| 14 | "Armed" had two meanings; the "No connection" text is also shown with a connection | S-2-5, C-2-14 | PROPOSE FIX | Sections 5 and 6.4; new text "The download stopped. …". |
| 15 | The tap-check end cause left out "server not reached" and "older release" | S-2-6 | PROPOSE FIX | Section 6.3 table. |
| 16 | Rule 2 did not say which downloads | S-2-7 | PROPOSE FIX | Rule 2. |
| 17 | "Today's busy message" for a tap the card does not offer | S-2-8, C-2-7 | PROPOSE FIX | Sections 6.4 and 6.8. |
| 18 | Reminder kept per release and user; ruling 4 says per user | S-2-9, D-2-10 | PROPOSE FIX | Marks are per user (D6, section 6.7). |
| 19 | "One row of the table": section 6.4 has two tables | S-2-10 | PROPOSE FIX | Sections 2 and 10. |
| 20 | `requiredNow` missing from the public members; the card's popup predicate not named; section 7 incomplete | S-2-11, R-2-9 | PROPOSE FIX | Sections 6.3, 6.6 and 7. |
| 21 | Script globals unset under `set -u`; "Live now" needs the live version code; no text for "no live manifest"; a double blank line | S-2-12, R-2-10, D-2-6, C-2-12 | PROPOSE FIX | Section 6.2 items 1 and 6; section 11. |
| 22 | The `notifyListeners()` override would call itself | R-2-8, D-2-9, C-2-3 | PROPOSE FIX | Section 6.3 "Rule". |
| 23 | Two pure functions were in no build step | R-2-11 | PROPOSE FIX | Section 11 step 3. |
| 24 | After "Stop waiting" the card does not always show "Installing" | D-2-7 | PROPOSE FIX | Section 6.3 table; button text gets "If nothing happens, close the app and open it again." |
| 25 | Risk row on a hand-edited manifest was wrong about when a new N is read | D-2-8 | PROPOSE FIX | Section 9. |
| 26 | After Cancel a dropped download does not restart | C-2-8 | PROPOSE FIX | Section 6.3 "Cancel". |
| 27 | "Checking the file" was shown during a server check | C-2-9 | PROPOSE FIX | Text is now "Checking the update". |
| 28 | `UpdateInstalled` had no phase, so the layer would go just before the app closes | C-2-10 | PROPOSE FIX | Section 6.4 row 7. The run's release is now compared with the controller's manifest, not with the card's. |
| 29 | "`await start()` can take seconds on the first tap" was wrong | C-2-11 | PROPOSE FIX | Section 6.3 "Start". |
| 30 | `markReminded` must notify, or the card's timer keeps running | C-2-13 | PROPOSE FIX | Section 6.7. |

## Round 2 counts

* Merged issues: 30. PROPOSE FIX applied: 30 (2 by another route than proposed, 1 in part). CONTEST: 0. DECLINE: 0. ESCALATE: 0.
* New items in the target's section 13 "Marked for later": 15 and 16.
* Rounds so far: round 1 not clean, round 2 not clean. Draft 4 has not been reviewed.
* Not verified by anyone: every phone behaviour (Back on Android 11, 12 and 13+, the confirmation screen after a kill, slow installs); that GitHub's API answer is fresh while the download address is stale; whether any background job replaces Home's card or starts a down-sync under the layer; whether the remote repositories throw on a refused row (kind (a) of section 6.6); the count "9 of 15 run with no tap".

# Round 3

**Target:** `docs/designs/required-update.md` (full file, draft 4, 529 lines). The owner asked for this round on 2026-12-17.

**Round 3 reviewers (fresh context, read-only; none read this report or the two concept briefs):**

| Id prefix | Reviewer | Blocker | Major | Nit |
| --- | --- | --- | --- | --- |
| S | `egm-structural` | 0 | 3 | 11 |
| R | `egm-implementation-readiness` | 0 | 7 | 5 |
| D | `egm-design` | 0 | 1 | 5 |
| C | `egm-codebase-details` | 0 | 1 | 6 |
| | Total: 39 findings, 30 after merging duplicates | 0 | 12 | 27 |

**Round result:** not clean. 0 Blocker and 9 Major after merging. The result was decided before any fix; no fix is applied. All four reviewers ran; none was retried.

**Settled earlier and not raised again:** round 1 items 31 (declined) and 39 (contested). No fixed finding of round 1 or 2 was raised again in the same form. Item 1 below is a new fault in the confirm phase that rounds 1 and 2 did not reach. Items 2, 4 and 5 are faults in text that round 2 added.

**What the reviewers found correct.** The 13-row phase table for every state and flag; rules 1 to 4 and 8 against the real `await`s; the `notifyListeners` override; the three Back parts against the Flutter 3.22.2 source and `lib/app.dart`; no changed path for a normal update; the manifest parse rule; the `main` order of the publish script; that existing publish tests keep their verdicts with the two helper additions (given item 4); all counts in the target (8 rules, 13 rows, 9 end causes, 16 "marked for later" items, 115 installer tests).

**What was checked, and how.** The reviewers read the code and ran nothing. The author re-read these places after the reports came in:

- `packages/digit_installer/lib/src/digit_installer.dart:328-345`, `360-369`, `405-434`.
- `packages/digit_installer/android/.../InstallSessionManager.kt:47-58`, `171-200`, `217-240`.
- `app_update_controller.dart:230-258`, `393-416`, `440-449`, `458-463`, `503-510`, `550-558`, `636-641`, `712-718`, `728-742`, `856-861`, `880-885`, and every call of `install()`, `download()`, `cancelInstall` and `openInstallConfirmation` in that file.
- `installer_card.dart:36-40`, `190-195`.
- `test/installer/app_update_controller_test.dart:20-30`, `165-172`, `196-204`, `217-223`.
- `lib/app.dart:185-207`.
- `tools/github_publish.sh:141-153`, `208-224`; `tools/test/github_publish_test.sh:30-48`, `108-130`, `148-153`, `322-330`, and every line with `releases/latest` in both files.

Every Major below was confirmed by that re-read except item 8 (the missing runner path), which the author takes from the reviewer.

Finding ids are `<reviewer>-3-<their number>`. Where reviewers graded one issue differently, the highest grade is used.

## Round 3 findings and the author's suggestion

### Major

| # | Finding | Ids | Suggestion |
| --- | --- | --- | --- |
| 1 | **Cancel is still offered after the worker confirmed on Android's screen.** The app learns of the confirmation only from the first install progress above 0.8 (`InstallSessionManager.kt:49-57`, `232-239`; `digit_installer.dart:334-341`). Until then the layer shows "Confirm the install" with Cancel. Cancel ends the run; the worker can open a form; Android finishes the install and closes the app. `cancelInstall()` cannot report a failure: it swallows every error and always goes to "Install now" (`digit_installer.dart:418-434`, `InstallSessionManager.kt:171-180`). So target lines 201, 253 and 424 ("if `cancelInstall()` fails, the card shows Open install screen / Cancel install") describe a branch that cannot happen. How long the window is on a phone is inferred, not measured. | D-3-1, C-3-1 | **ESCALATE** to the owner: the fix changes what the worker sees. Three ways. (a) No Cancel on the layer in the confirm phase: the worker cancels on Android's own screen, reached with "Open install screen"; "Stop waiting" stays as the way out. Dart only, removes code. Author's pick. (b) Cancel keeps the layer with "Cancelling" for a fixed time and unblocks only if the app is still running. Dart only, needs a time nobody has measured. (c) About 5 lines of Kotlin: the abandon call answers whether Android dropped the session; the run ends only then. Exact, but section 7 allows no native change today. In every case: correct lines 201, 253, 424 and add a phone check "confirm on Android's screen, then Cancel in the app at once". |
| 2 | **The life of `_stopped` contradicts itself.** It is declared as one of the run's flags (lines 138-140); `_endRequiredRun()` "clears the run and its flags" (170); Cancel "sets `_stopped` and ends the run" (201). Read as written, Cancel sets the flag and the same call clears it, so rule 7 never fires. "The start of every action clears it" (198) does not say before or after the guards: cleared before them, a second call refused as "busy" re-arms the cancelled tap. | S-3-1, R-3-5, D-3-6 | PROPOSE FIX. Line 170: clears `_requiredRun`, `_installCalled`, `_confirmed`, not `_stopped`. Rule 7: `_stopped` is set to false only in `runAction`, in the synchronous block that sets `_busy`, after the guards pass. |
| 3 | **Publish tests: three rules have no case, and a short rule pattern answers the wrong request.** No case for a non-200 answer of the latest-release request, for `"mandatory": true`, or for the three summary lines (lines 112, 119, 120 against 455). The fake `curl` matches a piece of the address (`github_publish_test.sh:38`); `releases/latest` is also a piece of the manifest address (line 113 of that file), so a new case written with `rule_first "GET|releases/latest|..."` answers the manifest request, and `called "releases/latest"` matches both. | S-3-3, R-3-2 | PROPOSE FIX. Section 6.2: the new rule's pattern is `api.github.com/repos/egov/hcm-releases/releases/latest`, used in `rules_happy`, `rule_first` and `called`. Section 10: add "latest-release request answers 500, so the script stops with <fixed text>"; the yes, carry and clear cases assert `requiredBelowVersionCode`, `mandatory` and the `Required` summary line. |
| 4 | **`NEWEST_TAG` and N have no first value under `set -u`.** Line 111 gives a first value to three globals. `NEWEST_TAG` is set only when a live manifest exists, yet the summary prints it on every run; on the `FIRST_RELEASE=yes` path `check_against_live` returns at `github_publish.sh:147-150` with nothing set, so the summary would stop with "unbound variable" and the existing case at `github_publish_test.sh:325-329` would fail, against D1. N has no variable name. | R-3-1 | PROPOSE FIX. Five globals get an empty first value beside `RELEASE_ID=""`: the three `LIVE_*`, `NEWEST_TAG`, and `REQUIRED_BELOW` (the N of item 4). `ask_required` sets `REQUIRED_BELOW`; `write_manifest`, `confirm` and `check_required_written` read it. |
| 5 | **`RequiredUpdateBackDispatcher` has no constructor, so its test has no home.** Section 7 puts tests that need a blocked controller in the controller test file because the fakes are private; line 454 puts the dispatcher test in the layer test file. `RequiredUpdatePage` has no constructor either. | R-3-3, S-3-12 | PROPOSE FIX. `RequiredUpdateBackDispatcher({required bool Function() isBlocked})`; `lib/app.dart` passes `() => AppUpdateController.instance.blocked`. Give the `RequiredUpdatePage` arguments: `phase`, `progress`, `canStopWaiting`, `onCancel`, `onOpenInstallScreen`, `onStopWaiting`. |
| 6 | **"New groups only" does not fit the controller tests' shared helpers.** `controller()` passes fixed arguments, so no test can set `stopWaitingAfter`; `tap()` passes no user id; `_release()` cannot set the required number (`app_update_controller_test.dart:22-29`, `167`, `199`, `219-222`). | R-3-4 | PROPOSE FIX. Section 7 and D1: new groups, plus additions to shared helpers: `controller({Duration? stopWaitingAfter})` and a new top-level `_requiredRelease(int versionCode, {required int below})`; the new group has its own `tap` with a user id. No existing test body is edited. |
| 7 | **A listed test expects "skipped" where the code answers "busy", and line 184 is too strong.** `_check` returns "busy" first when `_busy` or `_working` is set (`app_update_controller.dart:398`); "skipped" (399-401) is reached only in the waiting phase and two short gaps. A background check already in flight at the tap can also end a run: the card starts one when Home opens (`installer_card.dart:39`), the tap joins the same request (410-415), and the tap then finds `_working` and returns "busy" (461), or the check shows a newer release. Nothing installs; the worker sees the layer for a moment and taps again. | R-3-6, S-3-5, C-3-3, D-3-4 | PROPOSE FIX. Line 449: "`checkForUpdate()` during a run sends no request and the run goes on: busy in the downloading and confirm phases, skipped in the waiting phase." Line 184: say a check started before the tap can end the run with "busy" or another release; add the case to section 6.8. |
| 8 | **Two proof lines cannot be run as written.** "The runner used for a449df882" has no path; the baselines for the per-test comparison are not named, nor how they are compared (lines 462, 466; section 11 step 6). | R-3-7 | PROPOSE FIX. State the commands: a detached worktree at a449df882, `flutter test test/installer -r json` in both trees, compare test name to result; mutation = one exact-once text swap per run, original bytes restored and compared after, caught only when a test fails. |
| 9 | **The user-change wiring in `lib/app.dart` has no test and no phone check**, and the target does not mention the existing `continueAllowedFor` (`app_update_controller.dart:250-257`), which already drops the request for another user. `lib/app.dart:187-206` already has a `BlocListener<AuthBloc, AuthState>` that reads the user id; a second listener is not needed. | S-3-2, C-3-7 | PROPOSE FIX. Call `endRequiredRunUnlessUser` from the existing listener. Add one widget test (user changes while blocked, the layer goes) or phone check 11. One sentence on `continueAllowedFor`: it stays; it ends a run without `_stopped`. |

### Nits

| # | Finding | Ids | Suggestion |
| --- | --- | --- | --- |
| 10 | `install()` has four call sites; the fourth is the function reference at `app_update_controller.dart:716`, passed to the public `installWhenSynced`, which has its own tests and cannot change. Missing it brings back the round 2 fault (Cancel during the copy for "Try again"). The `update` row omits the direct install at 505-510; rule 7's list of awaits omits `download()` at 554. | C-3-2, R-3-12 | PROPOSE FIX. Rule 8 lists the four sites and names 716 as the one to rewire; say what the wrapper returns when the run has ended. |
| 11 | A normal one-tap update can turn required when the verified state arrives (the saved copy is replaced by the fresh manifest, 731-736, 859-860). If rule 3 returns before today's `_dropRequest()` at 447, the card's timer calls `continueUpdate` every second. Line 430 ("the phone keeps the old N") is wrong for that case. | C-3-5 | PROPOSE FIX. Rule 3: the request is still dropped at 447 before the "not blocked" return. Correct line 430. |
| 12 | Rule 8 does not say `_installCalled` is cleared in a `finally`. `install()` can end with a stream error and no state (`digit_installer.dart:363-367`); the layer would stay on "Preparing to install" for 5 minutes with nothing running. | D-3-2 | PROPOSE FIX. `try/finally`; on a thrown error the wrapper ends the run. |
| 13 | The card builds an empty box when hidden (`installer_card.dart:192-194`). A `PopScope` inside the visible branch unmounts while blocked, and Back can stay "handled by Flutter" after the run: the next Back on Home closes the app's screen instead of Android's own back-to-home. Also possible when a run ends while Android's dialog is in front. Inferred from the source. | D-3-3, R-3-12 | PROPOSE FIX. The `PopScope` wraps the whole builder result. Extend phone check 5. |
| 14 | "Install now" whose file must still be fetched sets no request (551-557): no automatic restart, and after Cancel the card's buttons stay off until the download ends. | D-3-5 | PROPOSE FIX. A required `install` without a verified file goes down the `update` path, as `retry` already does. |
| 15 | "Required manifest" is evaluated on three manifests (the tap's, `_shown`, `_manifest`); rules 3, 5 and 6 have no tap. Rule 5 read alone would cancel a normal update's confirmation wait. | S-3-11, R-3-8 | PROPOSE FIX. One sentence under line 190: for a path with no tap the manifest is `_manifest`; start rule 5 with "For a required manifest,". |
| 16 | `UpdateInstalled` (row 7) probably never reaches Dart for a self-update: Android kills the process first. Inferred. Harmless. | C-3-6 | PROPOSE FIX. Say "not expected; kept as a guard". |
| 17 | D6's check (line 47) is wider than section 6.7. | S-3-4 | PROPOSE FIX. Add "in the states of section 6.7". |
| 18 | Rule 1 says "a download started by a tap"; the `download` action is also a tap and is unchanged. | S-3-6 | PROPOSE FIX. "started by `update`, `install` or `retry`". |
| 19 | "Nothing installs after a run ends without a new tap" (170, 179) against "Android may still finish the install" (181). | S-3-7 | PROPOSE FIX. Add "except an install already handed to Android". |
| 20 | "above rows 9 to 11" (241) should be 9 to 12. | S-3-8 | PROPOSE FIX. |
| 21 | The `requiredPhaseOf` argument `updateRequested` has the name of an existing getter with a wider meaning (`app_update_controller.dart:234`). | S-3-9 | PROPOSE FIX. State the expression passed, or rename to `runRequested`. |
| 22 | Terms: "state" used with two meanings; "refused", the result names and `readyToContinue` not introduced; "a confirmed update" collides with `_confirmed`. | S-3-10 | PROPOSE FIX. Three rows in section 2; reword line 184. |
| 23 | Reading order: section 3 uses names defined later; rule numbers are cited before the list; "step 6" at line 114 means item 6 of section 6.2. | S-3-13 | PROPOSE FIX. One pointer line under section 3; "item 6 of this list". Moving the eight rules is DECLINED: it reorders text two rounds have checked. |
| 24 | The mutation run has no scope or pass mark; the `git diff --name-only` check would list `docs/`; step 5 of section 11 omits the timer. | S-3-14 | PROPOSE FIX. |
| 25 | Position and commas of the new JSON line, and the five texts of the `Required` summary line, are not pinned. | R-3-9 | PROPOSE FIX, with the reviewer's wording. |
| 26 | Small `set -euo pipefail` points: how `required_choice` gives its answer; sourced tests of a stop need their own subshell; `read` at end of input; the dry run meets two prompts. | R-3-10 | PROPOSE FIX. |
| 27 | The case "a saved update written without the key reads as not required" is listed under the package test but needs app code. | R-3-11 | PROPOSE FIX. Move it to `update_decisions_test.dart`. |
| 28 | Smaller gaps: `stopWaitingForInstall()` has no stated guard; a required tap with no user id, offline; the layer's widget tests need `tester.runAsync`. | R-3-12 | PROPOSE FIX. |
| 29 | "15 places" undercounts: four more of the same call at `authenticated.dart:613-658`. The argument does not depend on the number. | C-3-4 | PROPOSE FIX. "At least 19", range 124-658. |
| 30 | Reuse: `requiredRecordsMessage` and the layer's waiting text repeat existing card texts (`installer_card.dart:161`, `580-582`, `815-817`); `waitingForInstallConfirmation` (`digit_installer.dart:382`) already answers what rules 5 and 6 ask. | C-3-7 | PROPOSE FIX. Reuse them. |

## Round 3 counts

* Merged issues: 30. PROPOSE FIX: 29. ESCALATE: 1 (item 1). CONTEST: 0. At the time of the report nothing was applied; see "Round 3 resolution" below.
* Rounds so far: round 1 not clean (12 Blocker), round 2 not clean (1 Blocker, 12 Major merged), round 3 not clean (0 Blocker, 9 Major merged).
* Not verified by anyone: every phone behaviour; the length of the window in item 1 and what Android does with an abandon after the worker confirmed; whether the native install channel can send a stream error (item 12); whether a back gesture on Android 14+ can pass the new dispatcher (needs a predictive-back page transition in the theme; none was found under `lib/`, the theme package was not read); whether a background tracker writes rows during a run; auto_route's own back handling; that GitHub's API answer is fresh while the download address is stale.

## Round 3 resolution

The owner asked what options (b) and (c) of item 1 mean, and on 2026-12-17 said: "draft 5 use option a". Draft 4 is kept at `C:\Users\beehyv123\AppData\Local\Temp\claude\s\910954203454\scratchpad\required-update\required-update.draft4.md`.

| # | What was done in draft 5 |
| --- | --- |
| 1 | Option (a), recorded as ruling 5 (target section 12). The confirm phase has no Cancel on the layer; the worker cancels on Android's screen; `cancelRequiredUpdate()` does nothing in that phase; "Stop waiting" also covers it. The branch "if `cancelInstall()` fails" is deleted from sections 6.3, 6.4 and 9. Options (b) and (c) are rows of section 8; (c) is section 13 item 17. New phone checks 11 and 12; phone check 5 reworded. New risk row for "Stop waiting" or a user change after the worker confirmed. |
| 2 | Fixed as proposed (section 6.3 "End", rule 7, the override). |
| 3 | Fixed as proposed (section 6.2 test helpers, section 10 publish cases). |
| 4 | Fixed as proposed (section 6.2 item 1: five globals). |
| 5 | Fixed as proposed (section 6.5: both constructors). |
| 6 | Fixed as proposed (section 7 and D1). |
| 7 | Fixed as proposed (section 6.3, section 6.8, section 10). The test of the in-flight check is listed with a condition: it needs the file look held open, and is recorded as not tested if the fakes cannot hold it. |
| 8 | Fixed as proposed (section 10: commands for the per-test comparison and the mutation run). The runner is a script kept outside the repo; no path in the repo is named. |
| 9 | Fixed in part. The call goes into the existing listener, and `continueAllowedFor` is described (sections 5 and 6.5). No widget test and no phone check was added for the one call in `lib/app.dart`: a host test would need the whole app mounted, and a worker cannot change the user under the layer. This is stated in sections 9 and 10. |
| 10 to 22 | Fixed as proposed. Item 14: a required "Install now" whose file is not verified takes the `update` path. Item 21: the argument is renamed `runRequested`. |
| 23 | Fixed in part: a pointer line under section 3 and "item 6 of this list". DECLINED: moving the eight rules above "End", because it reorders text that two rounds have checked. A pointer to the list was added instead. |
| 24 to 29 | Fixed as proposed. |
| 30 | Fixed in part. `waitingForInstallConfirmation` is used at the end of a run. DECLINED: reusing the card's two texts. They are private to the card or end with a sentence that is wrong under the layer, and changing them edits what normal updates show (D1). The target now says so where each new text is defined. |

* Applied: 30 merged issues, 3 of them in part (9, 23, 30). DECLINED parts: 2 (in 23 and 30). CONTEST: 0.
* New in the target: ruling 5; section 13 item 17 (17 items in total); phone checks 11 and 12 (12 in total); 3 rows in section 8; 4 rows in section 9; 5 rows in section 6.8.
* Draft 5 is 569 lines. It has not been reviewed.
