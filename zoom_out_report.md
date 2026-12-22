# Stage 5: Initial Zoom Out Review

* **Target:** `docs/designs/required-update.md` (draft 6, 853 lines)
* **Date:** 2026-12-18
* **GoldfishContext:** `concepts_brief_lock_no_cancel.md`, `concepts_brief_home_lock.md` (repo root)
* **Reviewers:** `egm-zoom-out` (standard `zoom-out-standard`): completed. `egm-inventive-catalyst` (Mode: REVIEW): completed.
* **Line numbers** refer to the target at the time of this review.

## Summary

| Reviewer | Blocker | Major | Nit |
| --- | --- | --- | --- |
| Zoom Out | 0 | 7 | 6 |
| Inventive Catalyst | 0 | 2 | 3 |

Both reviewers independently found the same contradiction: whether `_restoreSaved` notifies before the file check (§6.9 says no; §7, §10 and §15 say "the early notify"). Both also question the 10-minute limit on checks while locked: the app fetches the manifest from a release-asset address, not `api.github.com`, so the GitHub API limit that motivated it may not apply (not checked by either reviewer).

---

## Zoom Out (egm-zoom-out)

**Verdict:** No Blocker. Context is sufficient: section 1 states what is done and why.

### Major

**ZO-M1. The 10-minute limit on checks while locked is a premature optimization, and the document contradicts itself about it.**
- Scope: §6.9 "Background checks while locked" (L458); §6.8 rows L435, L443; §9 rows L612-613; §10 test bullet L659.
- The rate-limit worry came from the briefs (INFERRED). The manifest is fetched from `https://github.com/<repo>/releases/latest/download/manifest.json` (`installer_config.dart:27-28`), a release-asset address, not the REST API; the reviewer assumes the API quota does not apply (not checked against GitHub's limits).
- No new load: `_check` already fetches on every Home open when no confirmed update is on the card (`app_update_controller.dart:567`), the normal state of every up-to-date phone.
- Cost: a second timestamp `_lastLockedCheck`, its own risk row (up to 10 minutes to unlock, L613) and phone check 16.
- Inconsistent: L458 applies the rule inside `_check`, which covers sync ticks too, while L659 expects a tick after a Home-open check not to be blocked; `_check(userAsked: false)` cannot tell them apart without an unstated parameter.
- Suggestion: drop `_lastLockedCheck`; while locked with no run, do not skip; ticks keep their existing limit.

**ZO-M2. Calling `start()` from `MainApplicationState.initState` buys almost nothing and changes behaviour for every build.**
- Scope: §6.9 "Start" bullet 1 (L455); §7 draft-6 row for `lib/app.dart` (L526); phone check 19 (L700); D1, D7 (L55, L61).
- Home already starts the controller: `InstallerCard` is built on every Home (`home.dart:1738`) and its `initState` calls `checkForUpdate()`, which awaits `start()`.
- The early `homeLock` set in `_restoreSaved` (L456) already removes the long delay; what remains is a PackageInfo and SharedPreferences read ("milliseconds", L456, L605).
- Side effects not weighed: `_start` also runs `_deleteStaleDownloads()` and subscribes to the background service before login (`app_update_controller.dart:479-486`), a change for normal updates that D1 and D7 do not list.
- Suggestion: keep only the early `homeLock` set; drop the app-start call and phone check 19.

**ZO-M3. The document contradicts itself on whether `_restoreSaved` notifies.** (Also raised by the Inventive Catalyst.)
- §6.9 (L456) and the test at L658: sets `homeLock` and does not call `notifyListeners()`, because a notify would show "Update now" and could open the reminder during the file check.
- §7 (L521): "a notify in `_restoreSaved` before the file check"; §10 mutation scope (L668): "the notify in `_restoreSaved`"; §15 (L833): "the early notify". L451 also says `homeLock` is set by the `notifyListeners` override, while L456 sets it directly.
- Suggestion: one term throughout, for example "sets `homeLock` (no controller notify)".

**ZO-M4. The `download()` error handler fixes a package bug in the wrong layer, for a failure not shown to happen.**
- Scope: §6.4 bullet "A download that throws" (L318); §7 controller row (L521); §10 bullet (L656).
- The root cause is `DigitInstaller.download()` running `await for` with no `try` (`packages/digit_installer/lib/src/digit_installer.dart:169-184`). The design feeds a made-up failure into `_onState`, which also classifies refusals and sets `_failedWhileUpdating`/`_failedDuringInstall` (`app_update_controller.dart:1109-1133`), with a reason "chosen when building".
- The brief marked "a stream that throws" INFERRED. The standard prefers a structural fix.
- Suggestion: catch inside `download()` and emit `UpdateFailed` there (helps normal updates too; note under D1), or drop the handler and record the remaining gap in §9.

**ZO-M5. D7's "no change to existing flows" does not list three draft-6 changes to existing flows.**
- Scope: D7 (L61); §6.9 Sync tile (L486), Start (L455), Background checks (L458).
- D7 lists only "locked Home tiles do not open". Not listed: the Sync tile's production rule (ruling 10, P9); when the controller starts (ZO-M2), including stale-file deletion and the subscription before login; the background-check skip in `_check`.
- Suggestion: list them in D7's exception, or drop the ones not needed (ZO-M1, ZO-M2).

**ZO-M6. The document has become a layered change log, and its altitude has dropped to individual lines of code.**
- Worst examples: header (L5-9); §6.4 "Stop waiting" bullet (L317) citing `:1139` and `:1151`; two file tables in §7 (L498-535); two test lists in §10 including a replaced draft-5 bullet (L627); §15's test line numbers (L837-851); line numbers from two commits in one text (L5).
- The draft-6 design itself is small (one manifest key, one derived value, one tile wrapper, an exit-set change, a timer scope change) but hard to see under 850 lines; line numbers age fast.
- Suggestion: keep §1-§6, §8, §9, §12 as the current-state design, rewritten with no "draft 5/6" markers, symbol names instead of line numbers, no test line numbers. Move §7, §10, §11, §14, §15 into an implementation plan and record. Drop or move the §8 alternatives that only explain removed Cancel variants (L549-553).

**ZO-M7. The purpose of D8 and D9 is not stated where a reader can judge it against the root problem.**
- Scope: §1 (L13-24); D8, D9 (L62-63); §9 rows L579, L606, L609.
- §1 says what the lock does, not what outcome it secures; D9's purpose appears only in an alternatives row (L558: "finished in one sitting").
- The lock covers part of the problem by design: ruling 11 (workers in flow loops keep working), field builds ignore the switch, lock-off D9 is "a trade-off, not enforcement" (L579).
- Tension with the project's stated principle: the root `README.md` lists "Offline Mode: Perform all tasks without active internet connectivity" first; an offline lock with no grace period works against it. §9 L606 records the effect, not the conflict.
- Suggestion: one sentence each in §1 for the goal of the lock, the goal of D9, and the known holes (rulings 9 and 11).

### Nits

- **ZO-N1. Two exits doing one job.** `cancelRequiredUpdate()` (waiting or no phase) and `stopWaitingForInstall()` (`canStopWaiting`) both end in `_endRequiredRun()`. One predicate and one callback, label by phase, would remove a parallel API, the fallback rule and a guard. The name `cancelRequiredUpdate` misleads in a design whose rule is "no Cancel". (§6.3 L202, L204, L248; §6.4 L307, L317, L319; §6.5 L329.)
- **ZO-N2. Two public members for one value:** `homeLocked` and `homeLock`; `homeLock.value` is enough. (§6.3 L203; §6.9 L451.)
- **ZO-N3. Home and sync policy in the installer's decisions file:** `manualSyncAllowed` and the one-line `tileLocked` could live with the Sync tile and in `LockedHomeTile`. (§6.9 L471-475, L486; §10 L661.)
- **ZO-N4. Script near-copies:** `lock_choice` is `required_choice` without `clear` (`tools/github_publish.sh:208-215`); `check_lock_written` is `check_required_written` with another key (`:245-250`); one `check_written KEY EXPECTED` would do. `LOCK_HOME_CHOICE` is declared with no stated purpose. Reusing `json_raw` is good. (§6.2 items 8-9, L161-165.)
- **ZO-N5. §13 item 18 omits P9** (asks for P1 to P8; P9 at L750 is also open).
- **ZO-N6. §7 test row says "New groups"** but L664 adds a `lockHome` parameter to the shared `_requiredRelease` helper; D1 (L55) allows helper additions only where §6.2 and §7 name them.

### Reuse checks (no finding)

- No disabled or locked tile wrapper exists in `lib/`, and `HomeItemCard` has no enabled state, so `LockedHomeTile` is justified; one wrap at `home.dart:2779` and the `IgnorePointer`/`ExcludeSemantics` shape match `required_update_layer.dart`.
- The locked-tile message uses the existing `Toast.showToast`, as the card and the Sync tile do (`home.dart:2393`).

---

## Inventive Catalyst (egm-inventive-catalyst)

**Verdict:** False compromises found. Most of draft 6 is balanced: the lock is a derived value kept apart from `blocked`, and the background-check rule protects a running update.

### Major

**IC-1. The download is tied to the run, so "a slow download holds the worker" is accepted when it need not be.**
- Scope: D9 (L63), §4 non-goal (L80), §6.4 first bullet (L313), §6.3 "What an exit does to a download" (L257), §6.8 rows L430, L440, §8 row "Download before the tap" (L570), §9 rows L584, L601, §13 items 19 and 20, ruling 8.
- Accepted contradiction: "finish in one sitting with a one-tap install (D5, D9)" against "the worker's time" (hours on a slow live connection; killing the app is the only exit).
- The §8 rejection reasons do not hold against the document: (1) "downloads on mobile data with no tap": the document already accepts that cost at L584 ("The file is needed in the end") and L592 (every phone below N downloads; handling "None"); (2) "changes rule 1": rule 1 (L239) covers only downloads started by `update`, `install` or `retry`, and a run-free fetch already exists (`UpdateAction.download` → `unawaited(installer.download())`, `app_update_controller.dart:770-772`, excluded from runs at `:656`; §6.6 L369 "starts no run and cannot install"); a tap would still find `UpdateVerified` and go through the count and rule 8 (`:725-731`), so D3, D4, D5 and D9 hold; (3) "not asked for" is scope, not a limit.
- The same coupling causes four other accepted limits: "Back to Home" kills the restart (ruling 8, item 19); "Stop waiting" leaves a download with no restart and a card with no button (L257, L430); the refused-release lock (L445, L611), since refusal is learned only after a download that needs zero records; the 5-minute no-exit window in preparing and verifying.
- Proposed resolution: **Segmentation** (split "fetch the bytes" from "the run") plus **Preliminary Action** (prefetch the APK through the existing `download` path when a required release is first seen: always, only for lock-on releases, or only on unmetered networks). The run then covers the count, the copy and the install, which take seconds.
- Secondary liabilities: data, battery and foreground-service use with no tap (needs a network rule); no-space and checksum failures before any tap, with a retry cap so a broken release does not download again and again; a tap during a prefetch returns "busy" today (`_busy || _working`, `:615`), so the tap must adopt the running download (new transition, new tests); superseded files must be deleted (`_deleteStaleDownloads` runs only at start); D1 comparison: new card behaviour before any tap.

**IC-2. The zero-records rule plus the lock makes a phone with a stuck record unusable, while the rule's own guarantee already has a gap.**
- Scope: §6.6 "Records that never sync" (L381-393), §9 (L582, L607), P7 (L748), ruling 2, item 1.
- With the lock on, a kind (a) row stops all work. The gate does not buy full safety: Android keeps app data across an update, so the row survives the install (L597; P7); the count is per user (ruling 3), and P7 itself gets round it with a second user; the update may be the fix the row needs (home-lock brief B2, "the loop").
- Proposed resolution: **Blessing in Disguise**: count send attempts per row; a row refused with a client-error response K times is "stuck", kept on disk, shown to worker and supervisor, and left out of the required-update gate only. If changing the gate is not acceptable, **Extraction**: an in-app supervisor approval that runs the same install the P7 runbook performs, logged, with no logout/login (which needs internet). Advisory; ruling 2 is pending reconfirmation (P7).
- Secondary liabilities: a per-row counter changes `packages/sync_service` and the op-log schema (shared with normal updates); transient 5xx or network errors must not count as refusals; it weakens D3 for a defined class of rows and needs an audit trail; extra tests in the sync package.

### Nits

**IC-3. Unlock delay accepted when no check trigger runs.** §6.9 L458-460; §9 L612-613; phone check 16 (L697). The 10-minute limit is justified by GitHub API limits, but the manifest comes from a release-asset URL (`installer_config.dart:28`); the API limit is INFERRED. Phone check 16's third phone ("stay on Home for 10 minutes … unlock") passes only if the background service runs, which contradicts L460. Resolution: **Dynamics**: a controller-owned periodic check only while `homeLocked`, no run, app resumed, reusing `_lastLockedCheck` and `tickCheckInterval`; optionally ETag/If-None-Match (whether the asset CDN honours ETags is INFERRED). Liabilities: one more timer, some network use in front, cache state in the shared `fetchLatest`.

**IC-4. Unbounded awaits are covered by a watchdog instead of being bounded where they start.** §6.4 L320; §9 L610. `start()`, the connection look-up, the permission read, the count and `_verify` have no time limit; after "Stop waiting" `_busy` stays set (`app_update_controller.dart:657`, `:687`). Resolution: **Beforehand Cushioning**: generous timeouts mapped to existing outcomes (count → unknown = "records waiting", `_countPending` `:878-885`; connection → no internet; permission → allowed, as `_mayInstallApps` does on error `:865-874`; `_verify` → a failure that keeps the file). Liabilities: a slow count on a large database could time out by mistake; a `_verify` timeout must not delete the file; some timeouts sit in the shared `packages/digit_installer`.

**IC-5. Locking for a release the phone can be shown in advance to refuse.** §6.8 L445; §9 L611; §6.9 "End" L466. The manifest carries `signingCertSha256`, `baseUrl`, `tenantId` (`update_manifest.dart:35`, `:50-51`); server and tenant are checked before download (`digit_installer.dart:129-135`); the installed certificate can be read with no APK (`platform.getPackageIdentity()`, `digit_installer.dart:219`). Resolution: **Preliminary Action**: compare the manifest's certificate with the installed one when the manifest is adopted; if different, `isHomeLocked` is false; the APK check stays the authority for the install. Also resolved by IC-1's prefetch. Liabilities: the manifest is unsigned (§9 L590), so a wrong manifest could avoid the lock (errs toward unlocked); one more platform call at start; the certificate can be null on some Android versions (falls back to the lock).

### Out of lens (for the coordinator)

- The early-notify contradiction (same as ZO-M3).
- Phone check 16's third case conflicts with L460 (see IC-3).
