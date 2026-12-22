# Stage 6: Comprehension Test

* **Target:** `docs/designs/required-update.md` (draft 6). FeatureRange lines 1-495 (sections 1-6); DetailedRange lines 496-853 (sections 7-15).
* **Date:** 2026-12-18
* **Reviewer:** `egm-comprehension`, completed. It read only the target (no GoldfishContext, no document standard).
* **Result:** both ranges could be paraphrased, so no Blocker. 7 Major, 14 Nits.

## Paraphrase of FeatureRange (lines 1-495, sections 1-6)

**What this proposes.**

- **Required updates.** The publisher can mark a release required for every build below a version code N (`requiredBelowVersionCode` in the release's `manifest.json`). The publish script carries N forward to later releases unless the publisher sets `REQUIRED=clear`. It asks one yes/no question, refuses to publish when GitHub's "latest" release is not the live manifest, and reads the written value back.
- **What the worker sees.** On a phone below N, the update card shows a "Required" tag. Each user gets a reminder popup once per app start. "Update now" works only with zero unsynced records; there is no "Update anyway".
- **The required run.** The tap starts a run. A full-screen layer then covers the whole app and swallows taps and Back, from the tap until Android installs. Download, verify and install happen from one tap.
- **No Cancel (draft 6, D9).** The layer has no Cancel in any phase. There are two exits:
  - "Back to Home", shown at once in the "waiting" phase (connection lost).
  - "Stop waiting", shown after 5 minutes with no progress in other phases.
  - Android's own Cancel on its install screen stays.
- **Home lock (draft 6, D8).** A per-release manifest switch, `lockHome`, which is not carried forward. When the phone is below N, the release is not refused and the switch is on, every Home tile except Sync is dimmed and opens nothing. The card, the side menu and screens already open still work.
  - The lock is worked out each time, never stored.
  - It starts as soon as the app knows of the release, also after a restart and offline.
  - It ends when the phone is updated, a newer release has the switch off, the release is refused, or the server answers 404 or "up to date".
  - While locked, background checks go on (at most one per 10 minutes), and the production Sync tile syncs unless a background sync is running.

**How the existing system works, per this document.**

- A singleton `AppUpdateController` handles every tap that downloads or installs through `runAction`: internet check, a fresh manifest request (up to 15 s), then the action. The tap is recorded in `_request`.
- When the file is verified, the card starts the install, but only while Home is the top screen and the app is in the foreground. It looks once a second.
- A dropped download restarts by itself up to 3 times. With unsynced records, a popup offers "Update/Install anyway". The install closes the app.
- A `mandatory` manifest field exists, but the script always writes `false`. Pause is never used because it is broken.
- At 76d7b33f4 (the draft-5 build), the following already exist: a required run with Cancel; a "Stop waiting" timer only in copying, confirm and installing; background checks skipped while a confirmed update is on the card; `start()` first called from the card; unawaited `download()` calls whose errors are lost; `HomeItemCard` with no disabled state.

## Paraphrase of DetailedRange (lines 496-853, sections 7-15)

- **Section 7** lists the files changed by the draft-5 build and by draft 6. Draft 6 adds `locked_home_tile.dart` and changes `home.dart`, `app.dart`, the controller, the layer, the card, the script and their tests. No native code and no downloader or sync package changes.
- **Section 8** lists rejected alternatives with reasons. Rejected: a per-release yes/no flag for N (but chosen on purpose for the lock), a typed N, the block as a pushed page, Cancel that pauses or deletes the download, Cancel in the confirm phase, stored blocked/locked flags, a grace period, the switch in MDMS, and carrying the lock forward.
- **Section 9** lists risks and accepted limits:
  - Without the lock, nothing forces the update.
  - Builds already in the field ignore N.
  - A record that never syncs strands the phone (runbook P7).
  - The Back key may fail on real phones.
  - An install can finish after "Stop waiting" and close the app over a form.
  - The manifest is unsigned, and GitHub can serve stale answers.
  - A 404 lifts the lock.
  - A slow download holds the worker for as long as it runs.
  - A worker who never returns to Home keeps working.
- **Section 10** is the test plan: host tests per file, for draft 5 and for draft 6; proof of no regression by comparing test verdicts with a baseline worktree; a mutation run; 20 phone checks.
- **Section 11** is the draft-5 build order.
- **Section 12** lists rulings 1-11 (fixed), proposals P1-P9 (open) and two council questions, both answered.
- **Section 13** lists 20 deferred items.
- **Section 14** records the draft-5 build: where it differs from the design, test counts, mutation results and code-review results.
- **Section 15** plans draft 6 as two commits (no Cancel first, then the Home lock) and lists the existing tests that must be changed. Draft 6 is not built.

## Findings (by severity)

### Major

**C-M1. Does `_restoreSaved` notify or not? Two answers.** Lines 451, 456, 521, 658, 668, 833.
- Section 6.9 (line 456): `_restoreSaved` sets `homeLock` before the file check and "does not call `notifyListeners()` there", because a notify would show "Update now" and could open the reminder.
- Section 7 (line 521): "a notify in `_restoreSaved` before the file check". Section 15 (line 833): "the early notify". Mutation scope (line 668): "the notify in `_restoreSaved`".
- Line 451 says `homeLock` is set by the `notifyListeners` override, so it is unclear whether a second writer exists.
- The `homeLocked` getter requires "state is not `UpdateIdle`", but the document never says what the state is during the restore, so the getter and the listenable may disagree at the moment D8 cares about.
- Risk: building from section 7 or 15 adds the notify that 6.9 forbids. (Same as Stage 5 ZO-M3.)

**C-M2. Is a sync-tick check limited by `_lastLockedCheck`?** Lines 458, 659, 435, 443, 613.
- Line 458: while locked, any check that would be skipped goes on only if `_lastLockedCheck` is unset or at least 10 minutes old; sync ticks keep their own limit, "not read by this rule".
- Line 659 expects "a sync tick after a Home-open check is not blocked by `_lastLockedCheck`".
- The text never says whether a sync tick passes through the locked-check gate; as written, it would. Lines 435 and 613 do not settle it. (Same as Stage 5 ZO-M1.)

**C-M3. "Today" and the line numbers refer to two different commits.** Sections 5 and 6; rule at line 5.
- Section 5's first list and the unmarked text of section 6 describe a449df882 (before the build), e.g. line 99 (every path reaches "anyway"), line 103 (the `mandatory` tag), line 210 ("Today `await start()` comes first").
- The "Found for draft 6" list (lines 106-114) describes 76d7b33f4, which already contains the draft-5 build.
- Both are under "What exists today"; a new reader cannot tell which code is current.
- Line 5 does not map drafts 1-5 to commits. Paragraphs mix both: line 229 cites `:398-401` for `_check`, line 110 cites `:567`. (Related: Stage 5 ZO-M6.)

**C-M4. The `download()` call sites do not match.** Lines 112, 318.
- Line 112 (at 76d7b33f4): unawaited at `:776` and `:848`. Line 318: the two a run can reach are `:848` and `:966`; `:771` and `:780` unchanged.
- `:776` and `:966` each appear in only one place, so the handler's coverage cannot be checked from the document.

**C-M5. D9 says "Stop waiting" shows in every phase; the rest says every phase but waiting.** Lines 22, 63, 74 versus 317, 655, 734.
- D9 (line 63): "In every phase, after 5 minutes with no progress" and "in each phase". Ruling 9 (line 734), 6.4 (line 317) and the test at line 655: every phase except waiting. D9 is the fixed acceptance contract, so it contradicts its own tests.

**C-M6. Phone check 16 cannot pass as written.** Lines 697, 460.
- It expects a phone that stays on Home for 10 minutes to unlock. Line 460: after the one Home-open check, a phone on Home gets a check only from sync ticks, which run only while the background service runs. The check does not require the service. (Same as Stage 5 IC-3.)

**C-M7. A locked phone with no Sync tile has no stated way out.** Lines 446, 488, 460.
- A role with no Sync tile gets every tile locked; its records sync only through the background service, which may not start (offline, low battery, no interval). It can neither sync nor update until a release with the switch off. Section 9 does not list this; line 446 says which roles lack the tile is not checked.

### Nits

- **C-N1. D4 says the block ends too early.** Line 58 ends it when "Android starts installing"; the installing phase (line 311), line 437 and phone check 7 keep the layer until the app closes.
- **C-N2. The waiting text does not fit all its cases.** Line 321 says it "fits all three"; the text at line 307 says "because the connection was lost", which does not fit a server error or a restart delay with a working connection, and it tells the worker to tap "Back To Home", which ends a restart that may be seconds away (ruling 8).
- **C-N3. "No unattended run removes a lock" is too strong** (line 163): an unattended `REQUIRED=clear` leaves N empty, so there is no lock prompt and a live lock is removed without a stop.
- **C-N4. The P6 text overstates the wait** (lines 409, 747): the block lasts through verify, copy, confirm and install, not only the download.
- **C-N5. §6.2 item 4 misses a build change** (line 157 vs 800): the as-built stop when a carried N is not a valid build number.
- **C-N6. D7 still uses the old baseline** (line 61, `git diff --name-only a449df882`); the draft-6 proof (line 668) uses 76d7b33f4.
- **C-N7. Rulings and proposals left out** at line 828 (§15: "rulings 6 to 9 and proposals P1 to P8") and line 782 (§13 item 18: "P1 to P8"); rulings 10, 11 and P9 exist.
- **C-N8. Empty table cells** (lines 309-311): "Card after the exit" is blank for copying, confirm, installing; the answer is in the §6.3 table (line 226) with no pointer.
- **C-N9. The error reason is not decided** (line 318): "chosen when building".
- **C-N10. §15's test list is mis-grouped** (line 839): a verifying test (2119) under "Cancel in checking", with a separate verifying bullet at line 841.
- **C-N11. `_shown` and `_working` not explained:** line 189 never says when the card is hidden; `_working` (lines 208, 229, 318) is never defined.
- **C-N12. Code names used but not defined:** `busy` without underscore in `reminderDue` (line 398); `usableSavedUpdate` (lines 464, 620); `_fromSaved` (line 658); `i18.home.syncDataLabel`, and whether a label is a key or the shown text (lines 471, 482); the production/QA/dev/UAT build check (line 486).
- **C-N13. Process terms not defined:** "council", "Fable" (lines 5, 318, 451, 456, 482); "review round 1/2/3" (lines 6, 104, 152, 250); "INFERRED" (lines 153, 296, 319 and others); "op-log" (line 42) and "tenant" (line 45); "runbook" (line 386), which is the one-line P7; "forced logout under the layer" (line 598); "text change only" (line 560).
- **C-N14. The `lockHome` name may change** (line 38: "working name"); the document does not say whether `LOCK_HOME`, `json_raw lockHome` and the tests change with it.
