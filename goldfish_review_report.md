# Goldfish Annotated Review Report

**Target:** `docs/designs/required-update.md` (lines 1-495, sections 1-6: the feature part)
**Stage:** 7, Critic Review, round 1 (2026-12-18). Reviewers: `egm-design` (feature-spec-standard), `egm-structural` (feature-spec-standard), `egm-style`. All three completed.
**Raw counts:** design 0 Blocker / 8 Major / 10 Nit; structural 0 / 8 / 11; style 0 / 10 / 12. Merged below into 24 Major items and 14 Nit items; the reviewer ids in brackets show where each came from (D = design, S = structural, T = style).
**Earlier report:** the draft-5 report is kept as `goldfish_review_report.draft5.md`.

Checked in code by the resolver for this round: `_working` is true for `UpdateInitializing`, `UpdateDownloading`, `UpdateVerifying`, `UpdateInstalling` (`app_update_controller.dart:299-308`); an "older" answer is ignored while a confirmed card is shown (`:1025`); `UnknownFailure(error)` exists in `packages/digit_installer/lib/src/state/update_failure.dart:149`.

## Summary of suggestions

| Category | Count |
| --- | --- |
| PROPOSE FIX | 29 items (R1-1 to R1-20, R1-22 to R1-24, R1-N1, N2, N3, N5, N6, N9) |
| CONTEST | 2 (R1-21; the reorder part of R1-20) |
| ESCALATE | 2 (D9's goal in R1-1; R1-N10) |
| DECLINE | 3 (R1-N4, N7, N8) |

Items that change the design, not only the text, are marked **(design change)**: R1-4, R1-6, R1-8, R1-9, R1-10, R1-11. The owner decides them by accepting or skipping the fix.

## Prioritized Findings & AI Suggestions

### Major

### [R1-1] [`egm-design` D1, `egm-structural` S-M2; also Stage 5 ZO-M7] - Severity: Major
*   **Affected Scope:** [Lines 13-24](docs/designs/required-update.md#L13-L24) (§1 Problem)
*   **Discrepancy Description:** §1 lists what the owner decided (D8, D9) but not the business problem they solve or how success is judged. Lines 19-22 also repeat §3 and already differ from D8 (no "logout and login").
*   **Rationale:** Without the goal, the accepted holes (ruling 11; with the lock off a worker escapes by not tapping) cannot be judged.
*   ***AI Suggestion:*** PROPOSE FIX (lock goal); ESCALATE (D9 goal)
*   ***Justification:*** The lock's goal is recorded: the owner's plan answered "stop work on a bad build" (`concepts_brief_lock_no_cancel.md`, line 310). The owner never stated why Cancel goes; the only text is the author's alternatives row ("finished in one sitting"). That reason is the owner's to give.
*   ***Proposed Edit:***
    *   Location: §1, replace lines 19-24 (from "The owner's decisions of 2026-12-18" to the end of §1).
    *   Change: "Some of these releases must also stop new work on the old build. The owner's goal (2026-12-18) is to stop work started from Home on a build with a known bug until the phone is updated; it does not close screens already open (ruling 11), and builds already in the field cannot be stopped (§9). Success is judged by the phones below N that reach the new build, and by no new work started from Home on them meanwhile. The decisions are D8 (Home lock) and D9 (no Cancel in the app) in §3. D9's goal: [OWNER TO STATE]." The decision list itself moves out of §1 (it is in §3).

### [R1-2] [`egm-design` D2, `egm-structural` S-M8] - Severity: Major
*   **Affected Scope:** [Lines 21](docs/designs/required-update.md#L21), [62](docs/designs/required-update.md#L62), [462-469](docs/designs/required-update.md#L462-L469)
*   **Discrepancy Description:** §1 and D8 name two ends of the lock (updated, newer release off); §6.9 has four (also refused, 404/"up to date"). D8 states "every Home tile except Sync" as decided, but that allow-list is P1; the 404 end is P4.
*   **Rationale:** A fixed decision must not carry unconfirmed defaults, and P4 has a fleet-wide effect.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid; D8 is the acceptance contract.
*   ***Proposed Edit:***
    *   Location: D8 decision cell, line 62.
    *   Change: "Home lock. When the manifest requires this build and its lock switch is on, Home tiles are greyed out and open nothing, except the tiles of the allow-list (proposed P1: the Sync tile). The card and the side menu stay usable. The lock starts as soon as the app learns of the release, also after a restart and while offline. It ends when the phone is updated, when a newer release has the switch off, when the release is refused, or (proposed P4) when the server answers 404 or "up to date". Screens already open are not closed (ruling 11)."

### [R1-3] [`egm-structural` S-M6, `egm-style` T1] - Severity: Major
*   **Affected Scope:** [Lines 22](docs/designs/required-update.md#L22), [63](docs/designs/required-update.md#L63), [74](docs/designs/required-update.md#L74)
*   **Discrepancy Description:** D9, §1 and goal 6 say "Stop waiting" shows in every phase; §6.4 (line 317) and ruling 9 say every phase but waiting.
*   **Rationale:** D9 is the acceptance contract; built as written it would add "Stop waiting" in waiting.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid; the error is the author's.
*   ***Proposed Edit:***
    *   Location: line 22, D9 (line 63, decision and check), goal 6 (line 74).
    *   Change: "in every phase" → "in every phase except waiting, which shows "Back to Home" at once"; goal 6: "every phase has an exit: "Back to Home" at once in waiting, "Stop waiting" after 5 minutes with no progress elsewhere."

### [R1-4] [`egm-design` D4; also Stage 5 ZO-M1, IC-3; Stage 6 C-M2, C-M6; `egm-style` T9] - Severity: Major **(design change)**
*   **Affected Scope:** [Lines 435](docs/designs/required-update.md#L435), [443](docs/designs/required-update.md#L443), [458-460](docs/designs/required-update.md#L458-L460); outside range: line 613, test line 659, phone check 16
*   **Discrepancy Description:** The 10-minute limit inside `_check` also limits sync ticks (they call `checkForUpdate()`, `:552`), which the test at line 659 says it must not; `_check` cannot tell who called it; set "before the request" lets an offline Home-open use up the window. Line 443 reads as a periodic check that does not exist.
*   **Rationale:** Three reviewers found the rule self-contradictory; two found it unnecessary (the manifest comes from a release-asset address, `installer_config.dart:28`, not the REST API; today every up-to-date phone already fetches on every Home open, `:567`).
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** The limit was the author's addition (the owner's plan said "never skipped"; "at most once every 10 minutes" was the author's). Dropping it removes the contradiction, a field, a risk row and a phone-check case. Whether GitHub limits the asset address is not checked; the load equals today's for an up-to-date phone.
*   ***Proposed Edit:***
    *   Location: §6.9 "Background checks while locked" (line 458), line 435, line 443; and outside range: §9 row "Checks from Home while locked" (delete), test line 659, phone check 16, §7 and §15 mentions of `_lastLockedCheck`.
    *   Change: "In `_check`, the skip for a confirmed update on the card does not apply while `homeLocked` is true and no run is active, so a locked phone checks at every Home opening and every sync tick, as an up-to-date phone does today. Sync ticks keep their own 10-minute limit. No new field." Line 443: "A locked phone unlocks at its next check: Home opening, a sync tick while the background service runs, "Check for updates", or a restart." Line 435: drop "(at most one per 10 minutes)". Phone check 16, third phone: "open Home again" instead of "stay on Home for 10 minutes".

### [R1-5] [Stage 5 ZO-M3, IC; Stage 6 C-M1; in range: line 451 vs 456] - Severity: Major
*   **Affected Scope:** [Lines 451](docs/designs/required-update.md#L451), [456](docs/designs/required-update.md#L456); outside range: lines 521, 658, 668, 833
*   **Discrepancy Description:** §6.9 says `_restoreSaved` sets `homeLock` with no notify; §7, §10 mutation scope and §15 say "the notify in `_restoreSaved`". Line 451 says only the `notifyListeners` override sets `homeLock`, which hides the second writer.
*   **Rationale:** Building from §7 or §15 would add the notify §6.9 forbids.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid; the author's leftover from before the council fix.
*   ***Proposed Edit:***
    *   Location: line 451: "which the `notifyListeners` override of section 6.3 sets" → "which two places set: the `notifyListeners` override of section 6.3, and `_restoreSaved` (below)". Lines 521, 668, 833: "a notify in `_restoreSaved`" / "the notify in `_restoreSaved`" / "the early notify" → "the early `homeLock` set in `_restoreSaved` (no controller notify)".

### [R1-6] [`egm-design` D3(c); Stage 5 ZO-M2] - Severity: Major **(design change)**
*   **Affected Scope:** [Line 455](docs/designs/required-update.md#L455) (§6.9 "Start", first bullet); outside range: §7 `lib/app.dart` row, phone check 19
*   **Discrepancy Description:** Calling `start()` from `MainApplicationState.initState` changes every build (stale-file deletion and the sync subscription before login, against D1), and line 455's "it only reads the manifest" is false: `_check` → `_apply` can save the manifest, forget the saved copy, and call `download()` through `_skipDownloadIfAlreadyPresent` (`:1032-1036`, `:1047-1063`, `:1180-1196`).
*   **Rationale:** Home already starts the controller (the card's `initState`); the early `homeLock` set closes the gap.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** The lock matters only on Home, and Home builds the card, which starts the controller; the remaining delay is a PackageInfo and SharedPreferences read. The owner's "as soon as the app knows" holds: the app knows when the saved copy is read.
*   ***Proposed Edit:***
    *   Location: line 455 (delete the bullet); §6.9 "Start" intro: "One change, so the lock shows as soon as the app knows:"; §7 draft-6 `lib/app.dart` row (delete); phone check 19 (delete); §15 commit 2 ("`start()` at app start", delete).

### [R1-7] [`egm-design` D3(a)(b); Stage 5 ZO-M5; `egm-style` T11] - Severity: Major
*   **Affected Scope:** [Lines 55](docs/designs/required-update.md#L55), [61](docs/designs/required-update.md#L61)
*   **Discrepancy Description:** D7 lists one exception (locked tiles do not open) but draft 6 also changes the production Sync tile (ruling 10, P9); P7's last step, clearing storage, deletes data against "No data loss"; D7's file check still uses a449df882.
*   **Rationale:** D7's check cannot catch changes it does not list.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid. (With R1-6 accepted, the `start()` change drops out of the list.)
*   ***Proposed Edit:***
    *   Location: D7 decision cell (line 61) and check.
    *   Change: decision: "No data loss and no change to existing flows, with these exceptions (draft 6): Home tiles do not open while Home is locked (D8); while locked, the production Sync tile syncs without waiting for the service's permission (ruling 10). The app itself deletes no data; the stuck-record runbook (proposed P7) may clear storage, which deletes data, as a supervisor's last step." Check: "`git diff --name-only 76d7b33f4` (draft 6) lists only files of section 7…".

### [R1-8] [`egm-design` D5; earlier council (Opus M6)] - Severity: Major **(design change)**
*   **Affected Scope:** [Lines 305](docs/designs/required-update.md#L305), [308](docs/designs/required-update.md#L308), [317](docs/designs/required-update.md#L317), [320](docs/designs/required-update.md#L320)
*   **Discrepancy Description:** "Stop waiting" in a stuck preparing or verifying phase ends the run, but the state stays `UpdateInitializing` or `UpdateVerifying`, so `_working` stays true (checked, `:299-308`): the card has no button and every check, "Check for updates" included, answers "busy". With the lock on, Home is dead until the app is killed. The 6.4 "Card after the exit" cells and the "Nothing installs without a new tap" text are wrong for this case.
*   **Rationale:** This is the trap "Stop waiting" exists to remove.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Checked in code. The same synthetic failure the throw handler uses clears it. A native download that later reports progress overrides the failure through `_onState`.
*   ***Proposed Edit:***
    *   Location: §6.4 "Stop waiting" bullet and "A download that throws" bullet (lines 317-318); table cells lines 305, 308.
    *   Change: add: "When "Stop waiting" ends a run in preparing or verifying and the state is still `UpdateInitializing` or `UpdateVerifying`, the controller passes `UpdateFailed(UnknownFailure(...))` to `_onState`, so `_working` clears and the card shows "Try again". In downloading, the native read timeout of 30 s ends a stalled download into a failure by itself." The throw handler (line 318) uses the same `UnknownFailure(error)` (R1-N6). Cells: preparing and verifying → "Today's failure view and "Try again"".

### [R1-9] [`egm-design` D6; Stage 6 C-M7] - Severity: Major **(design change)**
*   **Affected Scope:** [Lines 446](docs/designs/required-update.md#L446), [488](docs/designs/required-update.md#L488); §9 (no row)
*   **Discrepancy Description:** A role whose Home has no Sync tile gets every tile locked and syncs only through the background service, which stops with no interval configured or at low battery (`background_service.dart:164-180`, `346-348`). The "Sync first" popup tells the worker to sync with nothing to tap. Such a phone can neither update nor work. §9 has no row.
*   **Rationale:** A possible permanent dead end for a whole role.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid. The card is on every Home (`home.dart:1738`) whatever the role, so a Sync action on the card covers every role without reading role data.
*   ***Proposed Edit:***
    *   Location: §6.7 "Draft 6: the card while Home is locked", §6.9 "What stays usable", §6.8 row line 446, §9 new row, §12 new proposal.
    *   Change: "While `homeLocked`, the card shows a "Sync now" button under its lock line. It calls `attemptSyncUp` with the rule of ruling 10 (`manualSyncAllowed`). So every role can sync while locked, with or without a Sync tile on Home (proposed P10)." §6.8 row: replace "Every tile is locked; records sync only by the background service…" with "Every tile is locked; the card's "Sync now" syncs (P10)." §9 row: "A role with no Sync tile | Without P10 it could neither sync nor update | P10."

### [R1-10] [`egm-design` D7] - Severity: Major **(design change: a rule for the publisher)**
*   **Affected Scope:** [Lines 462-469](docs/designs/required-update.md#L462-L469) (§6.9 "End")
*   **Discrepancy Description:** Deleting a bad lock-on release does not unlock: an "older" answer is ignored while a confirmed card is shown (checked, `:1025`); the next download of the deleted APK fails as "file missing", and P5 keeps the lock; phones that restart show the older release, so the fleet splits.
*   **Rationale:** Deleting is the natural undo; the design must say it does not work.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Checked. Making "older" end the lock would weaken the "GitHub's latest can lag" guard; a publishing rule is smaller.
*   ***Proposed Edit:***
    *   Location: §6.9 "End", after the list; §9 new row; P5 text.
    *   Change: "A lock-on release is never deleted or unpublished. To undo it, publish a newer release with the switch off. Deleting it leaves phones that confirmed it locked (an older answer is ignored while a confirmed card is shown) and the download fails as "file missing"."

### [R1-11] [`egm-design` N2 (raised as Nit, treated here with the fix it needs)] - Severity: Nit, fixed as **(design change)**
*   **Affected Scope:** [Lines 408](docs/designs/required-update.md#L408), [481](docs/designs/required-update.md#L481)
*   **Discrepancy Description:** The lock texts say "tap Update now", but the card can show "Install now" or "Try again", and the card can be hidden while locked (after a failure the worker did not start, `isVisible` false, while `homeLocked` stays true): grey tiles, no card, and a toast pointing at a missing button.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** A locked Home with no card has no way forward except the menu.
*   ***Proposed Edit:*** §6.9: "While `homeLocked`, the card is visible whatever its state (the card's `isVisible` gate adds `|| homeLocked`)." Texts (P2): "…then use the update card at the top of Home." instead of "tap Update now".

### [R1-12] [`egm-design` D8, `egm-style` T8, `egm-structural` S-M4; Stage 5 ZO-M6; Stage 6 C-M3, C-M4] - Severity: Major
*   **Affected Scope:** [Line 5](docs/designs/required-update.md#L5); e.g. lines 97, 112, 210, 229, 241, 244, 246
*   **Discrepancy Description:** Line references use two or three bases; many are wrong at 76d7b33f4: rule 8's `install()` sites "507, 539, 562, 716" are now 727, 768, 803, 976; `openInstallConfirmation` "482-484" is 697-703; line 229's `:398-401`, `:410-415`, `:461` now point at other code; line 112's `:776` is not a `download()` call (`:771`, `:780`, `:848`, `:966`, `:1195` are).
*   **Rationale:** An engineer reading at HEAD lands on the wrong code.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid and mechanical.
*   ***Proposed Edit:*** Every `file:line` in §1-§6 is checked against 76d7b33f4 and corrected, or replaced by the symbol name where the line is not needed. Line 5's rule becomes: "Line numbers are at 76d7b33f4." Line 112: "`:771`, `:780`, `:848`, `:966`, `:1195`".

### [R1-13] [`egm-style` T7, `egm-structural` S-M3, S-M4; Stage 5 ZO-M6] - Severity: Major
*   **Affected Scope:** [Lines 3-11](docs/designs/required-update.md#L3-L11) (header); history sentences at lines 152, 245, 295, 386; draft markers throughout
*   **Discrepancy Description:** The header has three status bullets and a stale sentence ("The text below is draft 5, corrected where the build differs"); review history and draft markers in five forms are woven into the specification; some draft-6 edits are unmarked.
*   **Rationale:** A new reader must separate history from what is specified.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid. Fix scoped to keep the numbered decisions, rulings and items.
*   ***Proposed Edit:*** Header → four lines: Author; Status ("Draft 6, 2026-12-18, not built. Draft 5 was built on 2026-12-17 (commit 76d7b33f4; section 14)."); Base; Records (briefs, review reports, `required-update.draft5.md`). The reading rules at line 11 gain the line-number rule and a definition of INFERRED ("not read in code; marked so a reader can check it"). Draft markers in §1-§6 are removed; the history sentences at lines 152 ("Draft 3 compared…"), 245 ("Two known differences from draft 5…"), 295 ("Draft 3 had this row…"), 386 ("Draft 1 proposed…") and the "Edited in draft 6" notes in §3 move to §15 as a change log.

### [R1-14] [`egm-style` T2] - Severity: Major
*   **Affected Scope:** [Line 56](docs/designs/required-update.md#L56) (D2)
*   **Discrepancy Description:** D2 says the worker works as usual after an exit, but after "Stop waiting" from the copy on, Android may still install and close the app (lines 226, 317).
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid.
*   ***Proposed Edit:*** D2: "after an exit" → "after "Back to Home", or after "Stop waiting" before the copy".

### [R1-15] [`egm-style` T3] - Severity: Major
*   **Affected Scope:** [Lines 22](docs/designs/required-update.md#L22), [40](docs/designs/required-update.md#L40), [63](docs/designs/required-update.md#L63)
*   **Discrepancy Description:** "The app has no Cancel" is too broad: the card keeps "Cancel install" for normal updates (line 371).
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** "The app has no Cancel; Cancel exists only on Android's install screen" → "The layer has no Cancel. For a required update the worker cancels only on Android's install screen."

### [R1-16] [`egm-style` T4, `egm-design` N3] - Severity: Major
*   **Affected Scope:** [Line 409](docs/designs/required-update.md#L409) (P6 text)
*   **Discrepancy Description:** "You cannot use the app until the download finishes" understates the block (it lasts to the install) and leaves out the exits.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** P6 text → "Once you start, the app stays on the update screen until the update installs. If the connection drops, you can go back to Home." (and in P6, §12).

### [R1-17] [`egm-style` T5] - Severity: Major
*   **Affected Scope:** [Line 447](docs/designs/required-update.md#L447)
*   **Discrepancy Description:** "creates no records" for "View downloaded data" is stated as fact; the brief marks it INFERRED.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** "but creates no records" → "but creates no records (INFERRED from `beneficaries_report.dart:129-130`; not traced further)".

### [R1-18] [`egm-style` T6] - Severity: Major
*   **Affected Scope:** [Line 482](docs/designs/required-update.md#L482)
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** "Phone check 14 confirms it." → "Phone check 14 is to confirm it."

### [R1-19] [`egm-style` T10, `egm-structural` S-N9] - Severity: Major
*   **Affected Scope:** [Lines 317](docs/designs/required-update.md#L317), [351](docs/designs/required-update.md#L351), [451](docs/designs/required-update.md#L451), [245-246](docs/designs/required-update.md#L245-L246)
*   **Discrepancy Description:** Bullets of up to 330 words mix behaviour, line-level mechanics, worker texts, capitalisation and attribution.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** Valid for line 317 and 451 (draft-6 text). Lines 245, 246 and 351 are built draft-5 text that section 14 records; splitting them is cosmetic.
*   ***Proposed Edit:*** Line 317 and line 451 are split into "Behaviour", "Texts" and "Why" sub-bullets; the mechanics ("`_onState` compares before it assigns `_lastBytes`…") move to §15 as build notes. Lines 245, 246, 351 are left as they are.

### [R1-20] [`egm-structural` S-M7] - Severity: Major
*   **Affected Scope:** [Lines 116-494](docs/designs/required-update.md#L116-L494) (§6)
*   **Discrepancy Description:** §6 has no overview of the parts and how data moves between them; the Home lock is spread over 6.1, 6.2, 6.3, 6.5, 6.7, 6.8, 6.9; the cases (6.8) come before the lock (6.9).
*   ***AI Suggestion:*** PROPOSE FIX (overview); CONTEST (reorder)
*   ***Justification:*** An overview helps any reader. Swapping 6.8 and 6.9 renumbers sections that §8, §9, §10, §12, §13 and §15 cite by number ("section 6.9" appears about 20 times); the brief's own rule was "do not renumber" (`concepts_brief_lock_no_cancel.md`, line 314).
*   ***Proposed Edit:*** New paragraph at the top of §6: "Parts: the manifest (6.1) carries N and the lock switch; the publish script (6.2) writes them; the controller (6.3) decides whether an update is required, runs a required update and works out the lock; the layer (6.4, 6.5) covers the app during a run; the card (6.6, 6.7) starts runs and shows the tag, reminder and lock line; the tile wrapper on Home (6.9) applies the lock. Flow: manifest → controller (`requiredNow`, `homeLock`, `blocked`) → card, layer and Home tiles. The lock rows of the cases table (6.8) are specified in 6.9. Alternatives are in section 8, risks in section 9."

### [R1-21] [`egm-structural` S-M1] - Severity: Major
*   **Affected Scope:** Lines 1-495 against §8 (537) and §9 (575)
*   **Discrepancy Description:** Alternatives and risks sit after "Files changed", so the review's split puts them in the implementation part.
*   ***AI Suggestion:*** CONTEST
*   ***Justification:*** §8 and §9 exist and are complete; the split at line 496 is this review's boundary, chosen as the nearest single cut (the owner picked it). Moving them renumbers §7-§9, which §12, §13 and §15 cite by number. The overview of R1-20 points to both.
*   ***Proposed Edit:*** None beyond R1-20.

### [R1-22] [`egm-structural` S-M5, `egm-style` T20; Stage 6 C-N8] - Severity: Major
*   **Affected Scope:** [Lines 309-311](docs/designs/required-update.md#L309-L311); [226](docs/designs/required-update.md#L226)
*   **Discrepancy Description:** "Card after the exit" is empty for copying, confirm, installing; line 226 says "the card shows its state".
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** The three cells: "After "Stop waiting": "Installing", or "Install now" with its button off until the install call returns (section 6.3)." Line 226: "the card shows its state" → "the card shows "Downloading", "Install now", or the failure view with "Try again" (R1-8)".

### [R1-23] [`egm-design` N1] - Severity: Nit, fixed with the terms
*   **Affected Scope:** [Lines 39-40](docs/designs/required-update.md#L39-L40)
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** "Home locked": add "and the update state is not `UpdateIdle` (a 404 or "up to date" answer)". "Exit": add "("Back to Home" also shows when a run has no phase)".

### [R1-24] [`egm-structural` S-N3, S-N4, S-N6, S-N1; `egm-style` T15, T21, T22; `egm-design` N4, N7, N8, N9] - Severity: Nit, cheap fixes grouped
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:***
    *   Line 329: move "(draft 6; `onCancel` in draft 5)" out of the code span.
    *   Lines 375-377, 402-404: add line breaks in the popup quotes.
    *   Button names: prose uses the design names ("Back to Home", "Stop waiting", "Try again"); quoted worker texts use the rendered label ("Back To Home", "Stop Waiting", "Try Again"); one sentence in §6.4 says so.
    *   Line 203: "(section 6.9)" → "(sections 6.7 and 6.9)".
    *   P-labels: "proposed Pn" throughout; line 486 says ruling 10 is decided and P9 is its proposed guard.
    *   Line 55: "Tests of required runs that ended a run through Cancel change" → "Tests that end a required run through Cancel change". Line 63 check: "ends the run only in waiting or with no phase". Line 62: "the side menu, logout and login" → "the side menu (Logout included)". Line 24: deleted (R1-1).
    *   Line 163 (P8): "so no unattended run removes a lock" → "so no unattended run with a requirement removes a lock; `REQUIRED=clear` removes it with the requirement". Line 166: "cannot start work until they update" → "cannot start work from Home until they update".
    *   Line 482: the semantics label is the translated tile text; the Home help tour may point at locked tiles (accepted).
    *   D8 and P7: "Logout needs a connection (`lib/pages/authenticated.dart:665-668`)."
    *   Goal 3: add "or by killing the app"; §6.6 line 391: add P7's other-user exit.

### Nit

### [R1-N1] [`egm-style` T12, T13, T14] - Severity: Nit
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** Line 314: "The copy takes seconds." → "The copy takes seconds (INFERRED)." Line 441: "usually fails first" → "fails first by its 30 s read timeout when no byte arrives; a connection that sends a byte now and then keeps it going (accepted risk)". Line 316: "nothing can stop the install" → "the app cannot stop the install".

### [R1-N2] [`egm-design` N5] - Severity: Nit
*   **Discrepancy Description:** P9 treats "last event `false`" as "a sync is running"; a tick that throws before it sends `true` leaves a stale `false`, and the locked production tile shows "Sync in progress" until Home is rebuilt.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** P9 text: add "A stale `false` (a background tick that failed before it sent `true`) is treated as running until the next event; the card's "Sync now" (P10) has the same rule. Accepted."

### [R1-N3] [`egm-design` N6; Stage 5 ZO-M4] - Severity: Nit
*   **Discrepancy Description:** The failure reason for a throwing `download()` is "chosen when building".
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Justification:*** `UnknownFailure(error)` exists (`update_failure.dart:149`).
*   ***Proposed Edit:*** Line 318: "with a reason that does not restart by itself (the exact reason type is chosen when building)" → "as `UpdateFailed(UnknownFailure(error))`, which does not restart by itself".

### [R1-N4] [`egm-design` N10] - Severity: Nit
*   **Discrepancy Description:** No estimate of request volume for locked checks.
*   ***AI Suggestion:*** DECLINE
*   ***Justification:*** With R1-4 accepted, a locked phone checks as often as an up-to-date phone does today; no new load class.

### [R1-N5] [`egm-style` T16, T17, T18, T19] - Severity: Nit
*   **Discrepancy Description:** Reviewer attribution ("council"), defensive asides ("on purpose"), the slow-download risk stated five times, and three "has no Cancel" bullets now settled by D9.
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** Remove "(council)" and model names from §1-§6 (history goes to §15, R1-13); drop "on purpose" / "that is intended" asides; keep the slow-download risk once (§6.4 first bullet) and cross-refer elsewhere; merge the copying/confirm/installing "no Cancel" bullets into the D9 bullet and restate row 8's order reason without Cancel.

### [R1-N6] [`egm-structural` S-N2, S-N10, S-N11] - Severity: Nit
*   ***AI Suggestion:*** PROPOSE FIX (covered by R1-7, R1-13)
*   ***Proposed Edit:*** D7's edit note says what changed (R1-7); INFERRED is defined in the reading rules (R1-13); §5's draft-6 list gets the sub-heading "At 76d7b33f4 (the first build)" and the older list "Before the first build (a449df882)".

### [R1-N7] [`egm-structural` S-N7] - Severity: Nit
*   **Discrepancy Description:** Bold run-in labels act as subheadings and cannot be linked.
*   ***AI Suggestion:*** DECLINE
*   ***Justification:*** They are cited by name in the text; converting them changes no meaning. Line 233 "this table" is fixed in R1-12's pass ("the table above").

### [R1-N8] [`egm-structural` S-N5] - Severity: Nit
*   **Discrepancy Description:** The `dart` block with `requiredPhaseOf(…);` has no body.
*   ***AI Suggestion:*** DECLINE
*   ***Justification:*** It is a signature in a design document; readers take it as such.

### [R1-N9] [`egm-structural` S-N8] - Severity: Nit
*   ***AI Suggestion:*** PROPOSE FIX
*   ***Proposed Edit:*** Heading "6.9 Home lock (draft 6, D8)" → "6.9 Home lock (D8)" (with R1-13).

### [R1-N10] [`egm-design` outside range: §8 owner rejections] - Severity: Nit
*   **Discrepancy Description:** §8 rows 558-569 say "Rejected by owner" with no link, and some give no trade-off.
*   ***AI Suggestion:*** ESCALATE
*   ***Justification:*** The owner's decisions were given in this working session and are recorded in `concepts_brief_lock_no_cancel.md`, section 5, and section 12 of the design; no issue or PR exists. The owner decides whether those records are enough.
*   ***Proposed Edit:*** None unless the owner asks; option: each row cites "section 12, ruling n" or "brief section 5".

## Not in this round's range

Stage 6 Nits C-N1 (D4's end of the block), C-N2 (waiting text for server errors), C-N7 (rulings 10, 11 and P9 missing in §13 item 18 and §15), C-N10 (§15 grouping), C-N11/N12 (undefined `_shown`, `_working` and other names) and Stage 5 ZO-N1, N2, N4, N5, N6, IC-1, IC-2, IC-4, IC-5 are not part of this report. They are open for Stage 8 and Stage 9.
