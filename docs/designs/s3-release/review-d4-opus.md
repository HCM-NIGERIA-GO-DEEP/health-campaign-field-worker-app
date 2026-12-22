# Review D4 (Opus, adversarial): Detailed Implementation Plan + To-Do List

Checked against branch smc-mc-base-push-apk-updates @ 76ca7f635. Paths: all "Modify" files exist; all "Create" files are absent. Citations right: `app_update_controller.dart:508` (inside `_start` at :506), `authenticated.dart:653`, `update_decisions.dart:75-92`, `digit_installer.dart:127`, `:129-135` and `:229-233`, `chunk_worker.dart:40-79` and `:63-65`, `BackgroundDownloadService.kt:415-443`, `:619-631` and `:655-657`, controller tests `:2734` and `:2746`, `github_publish.sh:130-134` and `:327`, `github_publish_test.sh:190`.

## CRITICAL

C1. **Phones that are up to date never see `movedTo`.** `fetchLatest` returns `UpdateUpToDate(currentVersion)` with no manifest when versionCode <= installed (`digit_installer.dart:127`; `update_state.dart:26-29`). In a move, F2 holds the same release the phones already run (CUJ 6). So most phones get "up to date" and never read `movedTo`. Retire manifests (versionCode 0) are lost the same way, and so are refused answers.
*Fix:* add `packages/digit_installer/lib/src/state/update_state.dart` (Modify). `UpdateUpToDate` and the refused `UpdateFailed` carry the parsed manifest, or a new `fetchManifest()` returns the raw manifest and the decision together. Also say how the controller fetches the target once (pass a URL to `fetchLatest`, or use a separate fetch that runs the same identity check). Without that, the implementer must design the API alone.

## HIGH

H1. **A2 "refused APK: nothing changes" has four more code paths than item 4 names.**
- `_saveRefusal` deletes the saved update (`app_update_controller.dart:1168`).
- `usableSavedUpdate` drops a refused key on restart (`update_decisions.dart:96`), so the lock still ends at the next app start.
- `requiredNow` has `!isRefused` (`:334`), so the required run and its tag end while Home stays locked.
- The `_check` skip rule has `!isRefused` (`:622`).

*Fix:* list all four sites under item 4. Add one decision line: for a refused lock-on release on S3, is Home still locked, is the card the only way out, does the lock survive a restart? Add a test for "after restart" to item 8.

H2. **Status codes and `Retry-After` have no way through the layers.** Item 3 (`resumesByItself` + `Retry-After`) and E2 ("fails with that status") need a status code and a retry delay on the failure. Today a download failure carries only text: `DownloadNetworkFailure(message, cause)` in `download_failure.dart`, mapped by `_mapDownloadFailure` (`digit_installer.dart:480-492`); the app reads the status back out of the text (`downloadStatusIn`, `update_decisions.dart:173`).
*Fix:* add these files as Modify:
- `packages/digit_downloader/lib/src/state/download_failure.dart`;
- `lib/src/engine/native_background_bridge.dart` (event map at :123-143);
- the Kotlin `onTerminal` failure map;
- `packages/digit_installer/lib/src/state/update_failure.dart` and `_mapDownloadFailure`.

H3. **The publish script has no stated source for state data, and the move check cannot be computed.**
- The script needs, per state: the bucket, the folder list, the spare folders, "which folders moved into F" (publish step 1 and step 6), and the chat webhook. Nothing says where these come from.
- The move check needs "F2 is on the allowed list of every APK still in use (from the register)". But a register entry is only "manifest copy, publisher, time" (section 3), with no allowed list.

*Fix:* add an item `tools/release_states.<state>.env` (or similar; gitignored, private like O20) and say who owns it. Add the APK's `UPDATE_MOVE_TARGETS` and `UPDATE_MANIFEST_URL` to every register entry.

## MEDIUM

M1. **Item 13 names the wrong test file.** `test/digit_installer_test.dart` is a 9-line barrel test. The `fetchLatest` tests are in `test/digit_installer_facade_test.dart`. Its test at `:443`, "a manifest that is not newer reads as up to date, whatever server it names", pins today's order and goes red under A3. It must be listed as rewritten.

M2. **Item 11 leaves out `UpdateManifest.toJson`** (`update_manifest.dart:77-91`). The saved update (`encodeSavedUpdate`) and the controller-test fake server (`app_update_controller_test.dart:289`) both go through `toJson`. Without the change, `packageName` and `movedTo` disappear from saved data and from every test answer.

M3. **Testing seams for A2/A4/A5 are missing.** `AppUpdateController.test({required String repo, ...})` (`:91-112`) takes an installer that was built outside it. Tests have no way to pass a source, move targets or an address provider.
*Fix:* item 8 states the new `.test` signature and where the saved address and failure counter live (prefs keys, owner class).

M4. **Goal 12's random wait on automatic checks has no file entry.** A7 covers chunk retries only. The 10-minute tick, Home-open checks and `_resumeDelays` get no jitter. Add this to item 4.

M5. **A6 offline case is open.** `openInstallConfirmation` is "local only, no internet check" (`:749-754`). State what happens when the re-check gets no answer: go on, or stop. Otherwise the implementer decides the emergency-stop behaviour alone.

M6. **The K counter can run out in hours.** "K = 30 checks ≈ a few days" ignores the design's own note that Home opens and locked phones are not limited to one check per 10 minutes (section 9).
*Fix:* count at most one failure per 10-minute window, and say so in item 3 and in O24.

M7. **Item 20 is worded wrongly.** "Refuse a bridge APK that carries `lockHome`": `lockHome` is a manifest answer, not part of the APK.
*Fix:* for a bridge, never ask the lock question. Also refuse an APK whose `UPDATE_MANIFEST_URL` is empty, because a bridge without it leaves phones on GitHub (goal 10). Add both as refused cases in item 21.

M8. **CI builds ship with updates off.** `.github/workflows/build-apk.yml:99-112` and `flutter-build-apk.yml:38-51` write `.env` without the `UPDATE_*` keys. Add them as items, or state that field APKs are built only by hand.

M9. **To-do gaps:**
- P-3 and P-4 have no owner;
- P-8 is not linked to O16;
- probe P-2b (goal 5) appears nowhere;
- the DevOps M2 PROD item leaves out the PROD folder, spare folders, policy, metrics, logs and write event that the M1 UAT item lists;
- nobody hands the per-state `.env` values to the people who build;
- O25 = "yes" has no file entry (a public key in `.env` or assets) and no M2 task.

## LOW

L1. **Item 2 `isAllowedMoveTarget`:** "path segments start with" also accepts `folder/apk/x.json` or `folder/sub/manifest.json`. Require `target == entry + "manifest.json"`, as A4's "exact" says.

L2. **Item 17:**
- `test/digit_downloader_test.dart` already exists, so it is Modify.
- The Kotlin class to test is `DownloadJob` (`BackgroundDownloadService.kt:391`), which needs a mocked `Context`, a local HTTP server and the existing kotlin-test + mockito.
- Running it in a worktree needs the gitignored gradlew + key.properties (lesson 2026-12-04).

L3. **E4 restarts "as one stream".** The orchestrators must re-plan the chunks: `digit_downloader.dart` ~:164-218 and Kotlin `run()`. Item 14 and item 16 should say so, not only item 15. An open-ended single stream (`endInclusive < 0`) must keep accepting 200.

L4. **Citations:**
- the Dart cut is at `digit_downloader.dart:177-178`, not `:135-138`;
- `openInstallConfirmation` is at `:754`;
- also list the `recheckDecision` call sites at `:629`, `:725` and `:1078`, all of which need the new `source` argument.

L5. **Docs that will contradict this design:**
- `docs/designs/required-update.md`: ruling P4 and the D8 row say "404 ends the lock";
- `packages/digit_installer/README.md`: manifest fields and the GitHub publish section.

Add both as Modify.

L6. **Small additions:**
- item 8: add S3 twins for `:441`, `:799`, `:846` and `:2965`;
- mutation list: add A6, A7 and A1 precedence;
- O23: also name the team lead in its to-do.
