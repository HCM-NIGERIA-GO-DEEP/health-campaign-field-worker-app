# Concept brief: Home lock for a required update

* **Author:** amitverma-egov
* **Date:** 2026-12-18
* **Mode:** BRAINSTORM (seven reviewers with fresh context, read-only)
* **Outcome wanted:** one item for section 13 "Marked for later" of `docs/designs/required-update.md`. Nothing is built now.

Short paths: `lib/…` is under `apps/health_campaign_field_worker_app/`. Paths that start with `packages/` or `tools/` are from the repo root. INFERRED means a reviewer did not read it in code.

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

The synthesizer checked these points in code itself: the background-check skip (`app_update_controller.dart:567-569`), the side menu items (`lib/pages/authenticated.dart:605-665`, and `buildLanguage` at `:766` has no caller), the tile look (`lib/widgets/home/home_item_card.dart:37-82`), and the one place where Home builds its tile list (`lib/pages/home.dart:2779`).

## 1. Overview

**The concept, as the owner confirmed it.** When the app reads a manifest that requires this build, and that manifest's new lock switch is on, Home locks.

- Sync, the update card and the side menu stay usable. Every other Home tile is greyed out and opens nothing.
- The lock starts as soon as the app knows about the update. It survives a restart. An offline phone has no way out.
- It ends when the phone is updated, or when a newer release's manifest has the switch off.
- The switch is in the manifest. The publish script sets it per release and asks every time. It is not carried over to later releases (N is).
- Clear storage is the manual way out for a record that can never sync.

**Short verdict.** The code side is small: one manifest key, one derived getter, one wrapper where Home builds its tiles, and a script question. The risk is in the rules:

- a record that never syncs turns "cannot update" into "cannot work", and the only exit destroys data (the one blocker);
- the lock does not lift by itself when a newer release turns it off: the worker must tap "Check for updates" or restart (lowered to Major after the owner's review);
- a broken lock release locks phones until a fixed release reaches them (lowered to Major for the same reason).

The concept also contradicts four statements of the built design (section 1, D2, the non-goal, section 8). It needs a new owner ruling, not an edit of D2.

## 2. Analysis

Findings from all seven lenses, merged and ranked. Lenses that raised each point are in brackets.

### Blockers (must be settled before the item can be built)

B1 and B3 were lowered to Major after the owner's review on 2026-12-18; they are under "Lowered from Blocker" below.

**B2. A record that can never sync makes the phone unusable, and the exit destroys data.** [all seven]
- Today such a phone keeps working on its old build (design doc 6.6). With the lock it can do no campaign work.
- Clearing storage removes more than "that record": every user's unsynced records, the login and all downloaded data (INFERRED for the exact scope). It needs internet to log in again. This goes against D7 ("no data loss").
- After the clear, the next online check finds the same manifest and locks again. The update can then install, because the count is 0.
- A lighter exit already exists: the count is per user (ruling 3). Another user with zero records, such as a supervisor, can log in on that phone and install. Android keeps the app's data across an update, so the stuck record survives. INFERRED: that a supervisor can log in on any field phone, and that logout needs internet (`authenticated.dart:665-668` checks the connection first).
- The loop: the release that fixes a server-side refusal may be the one the record needs, and it cannot install until the record syncs.

### Lowered from Blocker (owner's review, 2026-12-18)

The owner pointed out that the side menu stays usable, so a worker can always reach the server. Checked in code: a locked phone can always be unlocked by a step the worker takes, so neither point below stops the item. What is left is that the phone does not unlock by itself.

**M-B1 (was B1). A newer release with the switch off reaches a locked phone only when the worker acts.** [design, implementation-readiness; checked in code]

| Path | Fetches the new manifest? | Evidence |
| --- | --- | --- |
| "Check for updates" in the side menu | Yes, always (a check the user asked for is never skipped) | `installer_card.dart:403` calls `checkNow`, `app_update_controller.dart:561` |
| Restart the app | Yes: the card then comes from the saved copy, so the Home check fetches | `app_update_controller.dart:516`, `:567` |
| Logout and login | Only if the update shown came from the saved copy; not if it was fetched live in the same session | `installer_card.dart:47` calls `checkForUpdate`, skipped at `app_update_controller.dart:567` |
| A sync while online | No: the sync tick runs the same background check, which is skipped while an update is on the card | `app_update_controller.dart:552`, `:567` |

- Rule for the later design: while Home is locked, a background check is never skipped (one more condition at `:567`). Then a login or a sync with internet also picks up a release that turns the lock off.
- Until then, the runbook for undoing a lock says: publish a release with the switch off, then tell workers to tap "Check for updates" or restart.

**M-B3 (was B3). A broken lock release keeps the lock on until a fixed release reaches the phone.** [design, implementation-readiness, comprehension]
- Lowered because the fixed release does reach the phone (M-B1). The list of "can never install" states below is still needed.
- Proposed rule: `homeLocked = requiredNow && lockHome`. `requiredNow` is already false for a refused release, a hidden card and an unreadable build number (`app_update_controller.dart:322-325`).
- It stays true in failure states: wrong checksum, APK missing from the release, no storage, install permission blocked by device policy. Each of these locks the phone with no update it can take. Whether field phones are managed by a device policy is INFERRED.
- The way out is a fixed release with the lock off, which reaches the phone as described in M-B1.
- Needed: a list of the "can never install" states, and for each, whether it lifts the lock or is accepted.

### Major

**M1. The concept reverses recorded decisions.** [structural, comprehension, design]
- Section 1: "A required update is not a lock on the app." D2: before the tap the worker works as usual. Non-goal: "Locking the app until the worker updates." Section 9: "Tag and reminder only."
- Section 8 rejects "Greying out each tile and button" and "A stored 'blocked' flag that survives a restart". Both rejections were about the run's block and stay right for it.
- Section 3 says the decisions are fixed. The later design should add a new owner decision for lock-on releases and leave D2 as written for other releases.

**M2. Use a separate term; "Blocked" is taken.** [structural, comprehension, design]
- Section 2 defines "Blocked" as a required run under the layer. Reusing the word, the `blocked` getter, the layer or the Back dispatcher would tie two state machines together.
- Use a separate pure function beside `isRequired` (for example `isHomeLocked`) that does not read `_requiredRun`. Comprehension suggests "Work paused" for the worker-facing text, because "lock" can read as an account lock or a punishment.

**M3. The side menu in the concept does not match the code.** [codebase-details, implementation-readiness, design, inventive-catalyst; checked in code]
- The menu has: profile QR (opens `UserQRDetailsRoute`, `authenticated.dart:611-615`), Home (`:629-638`), "View downloaded data" for distributors (opens `BeneficiariesReportRoute`, which runs a beneficiary down-sync, `:639-649`), "Check for updates" (`:653-661`), and Logout, which needs internet (`:665-668`).
- There is no Projects item and no Language item. `buildLanguage` (`:766`) has no caller.
- "The whole side menu stays usable" is still safe: none of these items creates records (INFERRED for "View downloaded data").
- The concept text should list the real items.

**M4. "Sync stays enabled" matches more than one tile.** [codebase-details, comprehension, zoom-out, inventive-catalyst]
- `syncDataLabel` (`home.dart:2356-2406`): sends records. In production it syncs only when the background service reports `enablesManualSync`; otherwise it shows a "sync in progress" toast (`:2389-2399`).
- `stockSyncDataLabel` (`:2407-2414`): stock down-sync.
- `beneficiaryIdLabel` (`:2648-2664`): opens the beneficiary ID download screen.
- Data Share (`:2618-2631`): peer-to-peer transfer whose page also calls `attemptSyncUp`. It may be an offline way to move stuck records off the phone (INFERRED).
- Non-production `db` and `analyticsDb` tiles (`:2773-2776`).
- The owner must name the exact labels that stay open.

**M5. The lock shows late after a restart.** [codebase-details, design, implementation-readiness]
- `start()` is first called from the card's `initState` (`installer_card.dart:47`). `_restoreSaved` waits for the file check (`app_update_controller.dart:517`) before it notifies. Home's first frames show live tiles, and the file check can take seconds.
- Fix: notify right after reading SharedPreferences, or call `start()` before Home is built.

**M6. The grey look is incomplete and not accessible.** [codebase-details, comprehension, implementation-readiness, design; checked in code]
- `HomeItemCard` has no enabled flag. With `onPressed == null` only the Material icon turns grey (`home_item_card.dart:59-63`). SVG icons (`:44-55`) and every label (`:71-78`) stay in full colour.
- Grey alone is colour-only meaning (WCAG 1.4.1). A tap that does nothing gives no reason, to a worker or to a screen reader.
- Needed: tiles announced as disabled with the reason ("Register beneficiary, paused until you update"), the label greyed too, and a short message on tap. Do not use `ExcludeSemantics` here.
- The help tour (`home.dart:1733`) will point at grey tiles.

**M7. One place to apply the lock exists, so section 8's "a missed flow is a hole" does not apply to the grid.** [zoom-out, design, inventive-catalyst, codebase-details; checked in code]
- Every tile goes through `filteredLabels.map((label) => homeItemsMap[label]!)` (`home.dart:2779`).
- One wrapper there, with an allow-list, locks every tile not on the list. Tiles added later are locked by default.
- The update card (`home.dart:1738`) and the side menu are outside the grid and need no change.
- Rebuild cost: the controller notifies on every download progress event. Home should listen to a `ValueListenable<bool>` that changes only when the lock flips. A whole-Home rebuild could also reset the `serviceRunning` stream built inside `_getItems` (`home.dart:2358`), so production Sync would show a toast (INFERRED).

**M8. Other ways into work, outside the grid.** [codebase-details, inventive-catalyst, implementation-readiness]
- A form already open when the lock starts. The sync-tick check runs at most every 10 minutes (`app_update_controller.dart:122-124`). Many flows end with `replaceAll([HomeRoute()])` (for example `lib/utils/utils.dart:277-340`), so the worker lands on a locked Home mid-household.
- Push notifications only start down-syncs (`authenticated.dart:322-333`; referral and stock handlers). No deep-link code was found.
- StockBalanceCard, the progress bars and the pending-sync card have no tap handlers.
- Proposed rule: open routes are never closed; the lock applies to Home only.

**M9. The switch is not carried over, so the next release unlocks the fleet.** [all except comprehension-only points]
- N carries over (`tools/github_publish.sh:230-238`); the switch does not. A routine hotfix published with Enter unlocks every phone that is still below N.
- A phone that never checked while the lock release was newest never locks.
- This is also the simpler rule: a skipped or stale release errs towards unlocked, never towards locked, and it needs no live read, stale check or "clear" answer.
- Needed in the script: ask the lock question only when N is set (no lock without N); read the live lock for a warning only; add a summary line ("Home lock: on for builds below N" / "off (was on in live vX)"); a read-back like `check_required_written` (`:245-250`); `setup_case` exports the new variable, as it does `REQUIRED=no`.
- Open: what happens with no terminal and no variable. Readiness says stop; design and zoom-out say off. Note: a left-over shell variable has the same risk as `REQUIRED` (design doc section 14).

**M10. A 404 or "up to date" answer clears the lock and the saved copy.** [implementation-readiness, codebase-details]
- Both answers hide the card and delete the saved update (`app_update_controller.dart:1032-1036`). A revoked token or a renamed repo gives a 404 and unlocks every phone. "Server not reached" keeps the lock.
- Needs a ruling: intended exit, or not.

**M11. "It had internet, so update now" proves little.** [zoom-out, design, inventive-catalyst]
- A manifest check is about 1 KB. Ending the lock needs a full sync and then an APK download (size INFERRED). One bar of signal in the morning can lock a worker for the day.
- For a release that only fixes a business rule, a lost service day can cost more than the bug.
- The owner has reasoned on this; the reviewers ask that it be confirmed with this case in mind, and that the switch be kept for data-loss fixes.

**M12. Only phones that already have the lock code obey the switch.** [zoom-out, structural, implementation-readiness]
- Builds in the field ignore new keys (design doc section 9, item 12). The phones that lag most are the least likely to have the lock build.
- Zoom-out asks the owner to write down the goal: "stop new records on a bad build" (only a lock does that) or "get phones updated" (showing the existing reminder each time Home opens may be enough, at almost no cost).

**M13. Undoing a bad lock costs a full release.** [implementation-readiness, design]
- A live manifest is not edited (design doc section 9). To unlock, the team builds and publishes a new APK with the switch off, and phones see it only through B1.

**M14. No way to see which phones are locked.** [codebase-details]
- `AnalyticsService.instance.logEvent` exists (`lib/app.dart:212-218`). Logging lock on, lock off with the reason, and taps on locked tiles would let support tell a stuck phone from a healthy one (design doc item 8).

**M15. Texts are English only.** [comprehension]
- Installer texts are English (design doc item 13). The lock and tile-tap texts are the ones a worker most needs to understand.

### Nits

- **N1. Manifest key.** Read leniently: on only for JSON `true`. Written only when true. Not part of `manifestKey`. Do not reuse `mandatory`: it has a hard cast (`update_manifest.dart:61`) and the script sets it whenever N is set. [codebase-details, design, readiness]
- **N2. Survives a restart for free.** The saved update is `manifest.toJson()` (`update_decisions.dart:71-75`); adding the key to `toJson` keeps the lock, and `usableSavedUpdate` drops it once the phone is updated (`:95`). A saved copy from today's build has no key and reads as off. [zoom-out, codebase-details, inventive-catalyst]
- **N3. Per phone.** SharedPreferences is per phone, so the next user after a logout gets a locked Home. The reminder stays per user. [readiness]
- **N4. Same-release edits.** On a "same release" answer `_manifest` is not replaced (`app_update_controller.dart:1014-1019`), so a hand-edited switch is seen only at verify. Same limit as N. [design, codebase-details]
- **N5. GitHub request limits.** If B1 is fixed with more checks, thousands of phones on one token could reach GitHub's limit (INFERRED). Check on Home open and every 30 to 60 minutes while locked. [design]
- **N6. Doc hygiene.** Cite symbol names, not line numbers: some controller line numbers in the design doc are out of date. Add a Status line when item 18 is added; do not edit section 14. [codebase-details, structural]

## 3. Goals vs. Non-Goals

**Goals (for the later change)**
1. A release marked required can also lock Home on phones below N, chosen per release by the publisher.
2. While locked, only Sync, the update card and the side menu work on Home. Every other tile is visibly off, announced as off, and says why.
3. The lock is worked out from data the app already keeps (the saved manifest and the build number), so it survives a restart with no stored flag.
4. The lock ends by itself when the phone is updated, and when a newer release with the switch off reaches the phone (B1).
5. The lock is never on when the phone cannot take the update (refused, hidden card, unreadable build).

**Non-goals**
- Closing screens that are open when the lock starts. Only Home locks.
- Locking side-menu pages, notifications or routes outside the Home grid.
- Locking builds already in the field.
- A grace period or an offline exemption. The owner rejected both; listed under alternatives.
- Changing the required run, the layer, Back handling or rules 1 to 8 of the design doc.
- A server report of locked phones (design doc item 8), unless the owner asks for the telemetry in M14.

## 4. Alternatives weighed

| Alternative | For | Against | Lens |
| --- | --- | --- | --- |
| **Derived getter `requiredNow && lockHome` (recommended)** | No new state; survives restart through `toJson`; ends by itself on update, refusal, hidden card, clear storage | Needs B1 to end on a switch-off release; shows late after a restart (M5) | design, inventive, readiness, zoom-out |
| A stored "locked" flag | Known at once at start | Section 8 rejected it: it can lock a phone with nothing to install | structural, design |
| Reuse the `RequiredUpdateLayer` over the whole app | Tested: taps do nothing, state kept | Covers the side menu and the card, which must stay usable; ties the lock to the run | design |
| A layer over the tile grid only | Reuses the tested pattern; card and menu stay outside | Hides the tiles from screen readers unless semantics are rebuilt | inventive |
| **One wrapper with an allow-list at `home.dart:2779` (recommended)** | One place; new tiles locked by default; tile semantics kept | Holes outside the grid stay (M8) | zoom-out, design, inventive, codebase |
| `onPressed: null` on each tile | No new widget | Greys only the Material icon; scattered edits; section 8's objection applies | codebase, design |
| A route guard on every flow entry | Closes holes outside the grid | Touches the router; must not stop pages inside an open flow | inventive |
| Lock only when the update is one step away (file verified, worker on Home) | Never locks a worker who cannot comply | Against the owner's "as soon as known"; uses data before a tap | inventive |
| A stronger reminder in place of a lock (each Home open) | Almost no code | Does not stop new records on a bad build | zoom-out |
| Carry the switch forward like N | A phone that skipped the lock release still locks | Needs the live read, stale check and "clear" answer of N; errs towards locked | zoom-out, design |
| **Switch not carried; warn in the summary (recommended, owner's rule)** | Simple; errs towards unlocked | Next release unlocks the fleet unless the publisher sees the warning | all |
| Supervisor login as the exit for a stuck record | No code; record kept | Depends on ruling 3; needs internet to log out (INFERRED) | inventive, design |
| Quarantine refused rows, export them, leave them out of the count | No data loss | Changes the sync package and relaxes D3 | inventive |
| Clear storage as the exit (owner's) | Always works | Deletes every user's unsynced records and downloaded data | all |

## 5. Key decisions and staging for next steps

### Questions for the owner (before the later design)

1. **Ending by a newer release (M-B1).** Settled in direction on 2026-12-18: the menu check and a restart already unlock; the later design adds "never skip a background check while locked". Open: none, unless the owner wants a slower interval.
2. **Stuck record (B2).** Is "another user with zero records logs in and installs" the first documented exit, with clear storage last? Who may decide to clear storage?
3. **Broken lock release (M-B3).** For wrong checksum, missing APK and blocked install permission: lift the lock, or accept it until a fixed release?
4. **"Sync" (M4).** Which labels stay open: `syncDataLabel` only, or also stock sync, beneficiary ID download, Data Share?
5. **Side menu (M3).** Answered by the owner on 2026-12-18: the whole side menu stays usable. The real menu has profile QR, Home, View downloaded data (distributors), Check for updates and Logout; no Projects or Language item.
6. **Open forms (M8).** May a form already open when the lock starts finish and save?
7. **Script with no terminal and no variable (M9).** Stop, or treat as off?
8. **404 or "up to date" (M10).** Should these answers end the lock?
9. **Goal (M12).** Is the goal "stop new records on a bad build" or "get phones updated"?
10. **Tap on a grey tile (M6).** Nothing, or a short message saying why?

### Proposed changes to `docs/designs/required-update.md`

Applied on 2026-12-18 at the owner's go-ahead. The row in the design doc is the version of record; it adds the "never skip a background check while locked" rule and the lighter exit to the text below.

**New row 18 in section 13** (do not renumber; items 1, 15, 16 and 17 are cited by number):

| # | Case | Where | What a later change would need |
| --- | --- | --- | --- |
| 18 | Home lock for a required update. Today a worker who has not tapped "Update now", or who taps Cancel, works as usual (D2). The owner wants, later: when the manifest requires this build and its lock switch is on, Home locks as soon as the app knows, also after a restart and while offline. Sync, the card and the side menu stay usable; every other Home tile is greyed out and opens nothing. The lock ends when the phone is updated, or when a newer release has the switch off. Clearing storage is the manual way out. | Sections 1, 2 ("Blocked"), 3 (D2), 4, 6.6, 6.8, 8 (greying out; a stored flag), 9; item 1. Brief: `concepts_brief_home_lock.md`. | A new owner decision in place of D2 for lock-on releases. A new optional manifest key, read leniently, written by `toJson`, set per release by the publish script only when N is set, not carried forward, and shown in the summary with a warning when a live lock is dropped. A lock worked out from the saved manifest and the build (`requiredNow` and the key), with no stored flag and its own term, apart from "Blocked" and the layer. While locked, a background check (Home opens, login, sync) is never skipped, so a release that turns the lock off reaches the phone without a restart; today only "Check for updates" and a restart fetch it. Notify the lock before the file check at start. One allow-list wrapper where Home builds its tiles; tiles that tell screen readers they are off and why. A list of ways into work outside the grid, and a rule that open screens are not closed. Rulings for a release that can never install (B3) and for 404 or "up to date". A rule for item 1, because clearing storage deletes every unsynced record on the phone; another user with zero records logging in is a lighter exit to check first. |

**Other edits (pointers only; no design change):**
- Item 1, last column: add "Item 18 makes this more urgent: on a locked phone the only exit today is clearing storage, which deletes the unsynced records."
- Section 4, non-goal: "Locking the app until the worker updates. A Home lock switched on per release is marked for later (section 13, item 18)."
- Section 1, end of the last paragraph: "A Home lock for chosen releases is marked for later (section 13, item 18)."
- Section 9, rows "The worker can cancel every time" and "A record that never syncs", Handling column: add "see section 13, item 18".
- Status: "2026-12-18: section 13 item 18 added and item 1 extended (owner request); no design change."

### Recommended shape, if the owner goes ahead later

1. Manifest key `lockHome`: lenient bool, written only when true, not in the release key.
2. A pure `isHomeLocked` in `update_decisions.dart` and a controller getter `requiredNow && lockHome`, exposed as a `ValueListenable<bool>` that changes only when the lock flips. No new stored state, no link to the required run.
3. Start: notify the restored lock before the file check. While locked, never skip a background check (`app_update_controller.dart:567`), so a login or a sync with internet picks up a switch-off release.
4. Home: one wrapper at `home.dart:2779` with an allow-list (at least `syncDataLabel`), disabled semantics, a reason on tap, and one sentence on the card. The side menu and the card are not touched.
5. Script: `LOCK_HOME=yes|no`, asked only when N is set, checked before the build, read back after writing, never carried, shown in the summary with a warning when a live lock is dropped.

**Build order (later):** manifest key, pure function and allow-list, controller getter and restore, script, tile wrapper and accessibility, Home wiring, card text, mutation run and per-test comparison against HEAD 76d7b33f4, phone checks (lock then offline restart; production Sync under the lock; each side-menu item; logout and another user; switch-off release unlocks; clear storage; SVG tiles grey; TalkBack reads tiles as off).

**Before the first "yes" at publish time:** the owner approves a runbook for a stuck record and for undoing a bad lock (a fixed release with the switch off).
