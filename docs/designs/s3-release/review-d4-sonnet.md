# D4 review (Sonnet, adversarial): Detailed Implementation Plan + To-Do List

Checked against the repo on 2026-12-21. Items 1-24: every Modify path exists; every Create path
(`installer_config_test.dart`, `chunk_worker_test.dart`, `tools/lib/release_common.sh`, Kotlin test) is absent today, as marked.
Citations checked: `digit_installer.dart:127` vs `:129-135` OK; `:229-233` OK; `app_update_controller.dart:508` OK;
`authenticated.dart:653` OK; tests `:2734`/`:2746` OK; `update_decisions.dart:75-92` OK; `chunk_worker.dart:40-79`, `:63-65` OK;
Kotlin `:415-443`, `:619-631`, `:655-657` OK. Wrong or stale: see F10, F11.
Commands that ran here: `flutter test` in digit_downloader (18 pass) and in the app (`install_when_synced_test`, 6 pass);
`./gradlew :digit_downloader:testDebugUnitTest --offline` from `apps/.../android` (BUILD SUCCESSFUL, StorageCheckTest runs).

## Findings

**F1 HIGH. `movedTo` is invisible to a phone that is already up to date (design hole in file 12 / A4).**
`fetchLatest` returns `UpdateUpToDate(currentVersion)` when `manifest.versionCode <= currentVersionCode`
(`digit_installer.dart:127`), and `UpdateUpToDate` carries no manifest (`update_state.dart:26`). A moved manifest is "the same release",
so every phone on the latest build gets UpToDate and the controller never sees `movedTo`. Those are exactly the phones that must learn F2.
Fix: add `Uri? movedTo` (or the parsed manifest) to `UpdateUpToDate` and to `UpdateAvailable` handling in file 12; the controller follows
`movedTo` before it acts on the verdict. Add the test "phone at the latest version follows a move" to files 8 and 13.

**F2 HIGH. `tools/lib/release_common.sh` breaks the existing bash test and Windows checkouts (files 18-21).**
`github_publish_test.sh:81` copies only `github_publish.sh` into the fixture (`$T/repo/tools/`); a `source "$script_dir/lib/release_common.sh"`
then fails in every end-to-end case. This machine has `core.autocrlf=true` (a CRLF checkout of the new lib gives `$'\r': command not found`).
Fix: say in file 21 that the fixture copies `tools/lib/` too; add `.gitattributes` with `*.sh text eol=lf`; source with `BASH_SOURCE`-relative path.

**F3 HIGH. "Move unchanged" is wrong for `read_apk_identity` (file 19).**
`github_publish.sh:130-134` dies unless the APK `.env` has `UPDATE_RELEASE_REPO`. An S3 APK has `UPDATE_MANIFEST_URL` and no repo.
Fix: split the function: a host-neutral reader (package, version, cert, BASE_URL, TENANT_ID) goes to `release_common.sh`;
each script keeps its own source-key check. `github()`, `check_against_live`, `check_tag_free` stay host-specific; list them.
Also `github_publish.sh:327` (the hard-coded notes) is in the manifest writer, not shared.

**F4 HIGH. The installed AWS CLI cannot do the conditional writes the script depends on.**
`aws --version` here: 2.14.5 (Windows). `put-object --if-none-match` / `--if-match` need a much newer 2.x. Plan says only "a recent AWS CLI".
Fix: P-5 records the minimum version; `s3_publish.sh` refuses to run below it; add the version to the M0 DevOps/Amit to-do and the runbook.
The fake `aws` in file 21 must also reject unknown flags, or the tests pass on a CLI that does not have them.

**F5 HIGH. The controller test seam breaks on a big scale (files 4, 8).**
`AppUpdateController.test(installer:, repo:, ...)` (`app_update_controller_test.dart:281-331`) receives a built `DigitInstaller` and a `repo`.
A4 (address function) and A2 (source-aware rules) need the controller to own the address provider and know its source, so `.test(...)`
and the `newInstaller` seam change signature; so do all `encodeSavedUpdate(repo:)` / `usableSavedUpdate(repo:)` calls
(`update_decisions_test.dart:71-97, 324-334`; controller test `:311, :329`). That is a compile-level change to a 2,700+ line test file.
Fix: name the new `.test` parameters (`source`, `identityKey`, `addressProvider`) in file 4, and say the compare rule "only 7-9 may change"
means results, not compile edits. Do this first, as its own commit, before any behaviour change.

**F6 MED. Retry-After has no home (file 3, A7).**
File 3 puts `Retry-After` in `resumesByItself`, which only answers yes/no from the failure text (`downloadStatusIn`, `update_decisions.dart:159-176`).
The wait happens inside the engines (files 15, 16), and the Dart side learns only a message string (`native_background_bridge.dart:165`).
Fix: drop it from file 3; state that engines honour it inside the chunk retry loop; and state the exact failure text for E2
("Unexpected status 403 for HEAD request"), because `downloadStatusIn` matches `Unexpected status (\d{3})`; any other wording makes a 403 retry 3 times.

**F7 MED. Random retry waits need a test seam (files 15-17).**
`chunk_worker.dart:52` uses `Future.delayed(300ms * attempt)`; the Kotlin one `Thread.sleep(300 * attempt)`. A 2-3x random growing wait makes
the new tests slow or flaky. Fix: inject a `delay` function and a seeded `Random` in `ChunkWorker`; Kotlin takes a `sleeper` lambda.
Kotlin: `downloadChunk`/`fetchFrom` are private methods of `DownloadJob` (not the Service). File 17's `BackgroundDownloadServiceTest.kt`
should be `DownloadJobTest.kt`, driven through `run()` with a JDK `com.sun.net.httpserver.HttpServer` and a mock `Context`
(destinationPath set so `filesDir` is not touched). No Robolectric is in `build.gradle.kts`.

**F8 MED. Missing file entry: where each state's `.env` values come from.**
`.env` is gitignored; CI writes it (`.github/workflows/build-apk.yml:99`, `flutter-build-apk.yml:38-48`, neither has `UPDATE_RELEASE_REPO` today).
Nothing in the plan says who puts `UPDATE_MANIFEST_URL` and `UPDATE_MOVE_TARGETS` into each state's `.env`, though D3 says the list is frozen in every field APK.
Fix: add file "CI workflows / `.env` template (Modify)" and a to-do for the app team (per-state values) and DevOps (hand over bucket URL + spare folders before M1/M2 builds).
Add a build-time check in `s3_publish.sh` that the APK's `UPDATE_MOVE_TARGETS` equals the state's spare list.

**F9 MED. File 2 and A8 leave dead code.** Deleting `releases_page.dart` leaves `githubReleasesApiUrl` (`installer_config.dart:32`).
Fix: remove it in file 2. Also rename `githubReleaseHost`, `isGithubReleaseHostConfigured` call sites: `_start :508`, `_repo :108,:152,:510`,
`authenticated.dart:653`, and `install_when_synced_test.dart` (it already tests `releaseRepoFrom`; put the new source tests there or cross-link, not a second file).

**F10 LOW. Citation fix.** E2 "cuts it to the error page's size (`digit_downloader.dart:135-138`)": those lines only read the HEAD headers.
The cut is `raf.truncate(totalBytes)` at about `:186-188`, reached because `canResume` is false when `totalBytes` is the error-page size. Cite both.
A6 `:751-754` is now `:754-760`. Line numbers will drift: cite function names.

**F11 LOW. No-regression rule is too narrow.** "Only the tests named in files 7-9 may change result" covers the app suite only.
Files 13 and 17 change package tests (`digit_installer_test` has an "older manifest is never refused" case that A3 flips on purpose).
Fix: run the per-test comparison also for `packages/digit_installer` and `packages/digit_downloader`, and name the intended flips.
Also split the "up to date ends the lock (ruling P4)" test (`:2734-2744`), not only 404 and refused, because A2 must say what "up to date" does on S3.

**F12 LOW. `manifestUrlProvider` beside a `required manifestUrl` (file 10).** Callers must pass a dummy URL. Make `manifestUrl` nullable with an
assert that exactly one of the two is set (24 test call sites in `digit_installer/test` keep working). Update the package README and CHANGELOG.

**F13 LOW. Verification commands.** (a) The Kotlin command must say its directory: `cd apps/health_campaign_field_worker_app/android && ./gradlew :digit_downloader:testDebugUnitTest --offline`
(no wrapper in the package; works here). (b) No `fvm` on PATH here; `flutter` is `~/dev/flutter`; the plan should say "the repo's Flutter 3.22.2" and
print `flutter --version` into the evidence. (c) `digit_installer` and `digit_downloader` have no `pubspec_overrides.yaml`; standalone `flutter test` works (checked), but a fresh worktree
needs the app's override file and the app's gitignored `android/gradlew*` copied (known trap). (d) `bash tools/test/github_publish_test.sh` takes more than 2 minutes here: give a timeout or run it in the background.

## To-do list gaps (by owner)

*   **Amit / app team:** missing: split `read_apk_identity` (F3); `.gitattributes` (F2); CI `.env` (F8); file 24 (QA rows) is in the plan but in nobody's list;
    file 20's "refuse lockHome on a bridge APK" has no milestone; probes P-3 (device) and P-4 have no owner (need an A1 build, so after M1 starts, not M0).
*   **DevOps:** missing: AWS CLI minimum version for publishers (F4); hand over bucket URLs and spare folders before the first M1 build; P-8 (price) owner; O20 private folder map location; IaC repo (O14) PR.
*   **Team lead:** OK; add "approve the per-state `UPDATE_MOVE_TARGETS` list" (D3 is frozen per APK).
*   **QA:** M1 "CUJs 1-5 and 10" is right (no `movedTo` yet) but CUJ 5 (lift a wrong lock) uses retire, which needs A3 identity fields; make that the first M1 row. CUJ 6/7 need F1's fix.
*   **Order:** do the `.test(...)` signature change (F5) and the `release_common.sh` split (F2/F3) as behaviour-free commits first; the plan's step order does not say so.
