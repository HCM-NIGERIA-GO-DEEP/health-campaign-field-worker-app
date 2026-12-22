# Council round 2 (validation), Sonnet

Reviewer stance: adversarial. Everything below was checked against the working tree on branch
`smc-mc-base-push-apk-updates` (HEAD 76ca7f635) on 2026-12-19. "UNVERIFIED" = not checked in
code or on a device. Edited nothing except this file.

## A. Code claims in concepts_brief.md

| # | Claim (brief wording, short) | Verdict | Evidence |
|---|---|---|---|
| A1 | `headersBuilder` is sent on the manifest GET and the download request (`digit_installer.dart:111,159`) | TRUE | `:111` `config.headersBuilder?.call()` in `fetchLatest`; `:159` `headersBuilder: config.headersBuilder` in `download()` |
| A2 | Both engines send the headers on HEAD and every chunk (`BackgroundDownloadService.kt:649`) | TRUE | Dart: `digit_downloader.dart:134-135` (HEAD), `chunk_worker.dart:58` (each chunk call). Kotlin: `.kt:649` (GET) and `.kt:686-687` (HEAD). Native headers are built once at start (`native_background_bridge.dart:59,68`), so a key change mid-download is not seen by the service |
| A3 | HEAD status is never checked (`digit_downloader.dart:135-138`, `.kt:415-421`) | TRUE | Dart reads `content-length`/`etag`/`accept-ranges` straight off `client.send`. Kotlin `openConnection(url,"HEAD")` then reads fields, no `responseCode` read |
| A4 | A bad HEAD size deletes the partial file (`.kt:443`) | TRUE | `.kt:443` `if (!canResume && file.exists()) file.delete()` |
| A5 | Chunk retry counts bytes twice (`.kt:619-631`, `chunk_worker.dart:40-79`) | TRUE | Kotlin `position` is only updated when `fetchFrom` returns; on exception it retries from the old `position` while `receivedAtomics` already grew. Dart `_fetchFrom(position)` retries from the same start while `onBytes` already added the delta. The comment at `.kt:636` ("restart from the last confirmed byte") is wrong |
| A6 | Retries have no jitter, retry on any error, ignore `Retry-After` (`chunk_worker.dart:49-53`) | TRUE | `catch (_)`, `300 * attempt` ms, no header read. Kotlin `.kt:627-631` same |
| A7 | A 200 reply to a ranged request corrupts the file (`chunk_worker.dart:63-100`) | TRUE | `:63` accepts 200 and 206 alike, then writes the body at `startPosition`. `.kt:655` same. The sha256 check catches it afterwards, at the cost of the full download |
| A8 | Download task id is `versionCode.sha256`, not the URL (`digit_installer.dart:64`) | TRUE | `:64` `'$taskIdPrefix${manifest.versionCode}.${manifest.sha256}'`. Resume also needs same ETag and size (`digit_downloader.dart:158-162`) |
| A9 | `versionCode <= installed` answers "up to date" (`digit_installer.dart:127`) | TRUE | `:127`, and it runs BEFORE the base-URL/tenant check, so a retire manifest never reaches "refused" |
| A10 | The app ignores "older" while a card is shown (`app_update_controller.dart:1093`) | TRUE | Case starts `:1092`, comment `:1093`, `return` `:1094`. Also needs `!_fromSaved && !isRefused` |
| A11 | "Up to date" hides the card, ends the lock, forgets the saved update (`_apply`) | PARTLY | Lines 1099-1103 do that, but `_apply` returns first when `_working` (`:1076`): a running download, verification or install is untouched |
| A12 | Every tap asks the server again (`runAction`) | TRUE | `:723` `_fetch()` before `_perform`; a non-`same` decision returns without acting (`:727-729`). Already tested: `app_update_controller_test.dart:430-439` and `:1744-1750` |
| A13 | Checks run at most every 10 minutes (`tickCheckInterval`) | PARTLY | Only the auto-sync tick is throttled (`:594-604`). Home open (`installer_card.dart:56`) and the menu (`checkNow`) are not throttled |
| A14 | 404 manifest ends the lock; 403/5xx leave state (`update_decisions.dart:54-57`) | TRUE | `:54-55` 404 -> `notFound`; `_ => unreachable`; `_apply` `:1079-1080` returns on unreachable |
| A15 | 403 and 404 on a chunk stop the download for good (`update_decisions.dart:159-166`) | TRUE | `resumesByItself`: only null, >=500, 408, 429 retry. Status is read from the message text (`:173-174`) |
| A16 | App identifies a release by `versionCode:sha256` (`update_decisions.dart:7-8`) | TRUE | `manifestKey`. Consequence verified below (C9): a flag change under the same key is ignored |
| A17 | `encodeSavedUpdate` stores `repo`; restore needs `saved.repo == repo` (`update_decisions.dart:75-92`) | TRUE | `:71-75` writes `{'repo','manifest'}`; `:92` compares; `:89` returns null when `repo.isEmpty` |
| A18 | E1: a fresh manifest of the same release is thrown away (`app_update_controller.dart:1081-1083`) | PARTLY | `:1082` returns unless `_fromSaved`. For a saved card it does `adopt()` (`:1084`) but does NOT set `_manifest`, so the saved flags (`lockHome`, `requiredBelowVersionCode`) stay stale (see C9) |
| A19 | Cert pin never runs: script writes `publishedCertSha256`, phone reads `signingCertSha256` (`github_publish.sh:332`) | TRUE | `:332` writes `publishedCertSha256`; `grep signingCertSha256 tools/github_publish.sh` is empty; `update_manifest.dart` reads `signingCertSha256` |
| A20 | The installed-cert compare holds (`digit_installer.dart:576-579`) | TRUE | `:576-579`, and it only fires when Android returns both certs |
| A21 | `githubToken` const is empty; manifest URL is GitHub-only | TRUE | `installer_config.dart:21` and `:27-28`. Also `_start` returns early when `!isGithubReleaseHostConfigured` (`app_update_controller.dart:508`) and the menu item is gated by the same getter (`authenticated.dart:653`) |
| A22 | "All releases" screen calls the GitHub API, 60/hour/IP (`releases_page.dart`) | PARTLY | The call is real (`:22-26`), but nothing references `ReleasesPage` (grep over `lib`, `*.gr.dart`: only its own file). It is dead code, so Q8 can be answered "delete it" |
| A23 | Updater is on origin/smc-mc-develop, smc-mc-app-installer, smc-mc-base-push-apk-updates; first commit 3cc51af84 on 2026-10-07; no release tag | TRUE | `git branch -a --contains 3cc51af84` lists exactly those; `git log -1 --format=%cd` = 7 Oct 2026; `git tag --contains` empty |
| A24 | Pushed head is 76ca7f635 | TRUE (push time 00:18 UNVERIFIED) | `git log origin/smc-mc-base-push-apk-updates -1` |
| A25 | `download_image.dart:12` fetches filestore with no login token | TRUE | `:12` `http.get(Uri.parse(imageUrl))`, URL built `:33`. Whether the endpoint is open on UAT is UNVERIFIED |
| A26 | Task id/manifest `UpdateManifest` needs placeholder strings for a retire manifest | TRUE | `update_manifest.dart`: `version`, `downloadUrl`, `sha256` are hard casts; `versionCode as int`; other fields optional. `requiredBelowVersionCode` uses `_positiveInt` |
| A27 | Dart chunk worker is the Dart side of E3 | TRUE | see A5 |

Verdict for A: 23 TRUE, 4 PARTLY, 0 FALSE. The partly-true ones matter: A11 (retire does not touch running work), A13 (load numbers),
A18 (stale flags), A22 (screen is dead).

## B. Trace of the "retire" manifest (`versionCode: 0`) per state

Path: `fetchLatest` -> `UpdateUpToDate` (`digit_installer.dart:127`) -> `recheckDecision` = `upToDate` -> `_apply` (`:1099-1103`):
`_resetCard()` (drops the request and auto-resume), `_state = UpdateIdle`, `notifyListeners()`, `_forgetSaved()`.
`notifyListeners` (`:468-497`) then clears any required run whose phase is now null; `_homeLocked` is false while the state is
`UpdateIdle` (`:362-367`). The guard at the top of `_apply` (`:1076`) skips everything while `_working`.

| State | What happens | Safe? |
|---|---|---|
| 1. No card (Idle / UpToDate) | A check is allowed (`_check` skip rule needs `isVisible`). Answer "up to date" -> reset, Idle, saved update forgotten. Nothing to undo | Safe |
| 2. Confirmed card shown (`UpdateAvailable`, not from saved) | Background checks do NOT ask (`:620-626`: skipped while the card is visible, confirmed, not locked). The card stays until a tap or the menu "Check for updates". Tap -> `runAction` fetches first (`:723`), decision `upToDate`, `_apply` hides the card, the action is not run, outcome says "no longer offered" | Safe at the tap. A phone that is never tapped keeps showing the bad release for days. State this as a limit, not as "reaches every phone" |
| 3. Saved offline update restored at start (`_fromSaved`) | Lock is already on from the saved copy (`:567`). First online check asks (the skip rule excludes `_fromSaved`), answer "up to date" -> Idle -> lock off, saved forgotten. Offline: the lock stays, install impossible (`runAction` needs internet: `:718-722`) | Safe. Offline-for-days phones stay locked until they reach the host; that is today's behaviour, not new |
| 4. Download running (`UpdateInitializing/Downloading`) | `_check` returns `busy` (`:617`); `_apply` returns (`:1076`). The download finishes. After `UpdateVerified` the one-tap flow calls `continueUpdate`, which fetches again (`:723`), gets "up to date", resets and never installs | Safe for install. NOT safe for data and time: 67 MB is downloaded for a retired release. For a required run the app stays covered until verification ends (hours on a weak link). No halt of the download itself, as the brief says |
| 5. File downloaded, waiting for "Install now" (`UpdateVerified`, no request) | Not `_working`, but background checks skip (visible card). Tap Install -> fetch -> "up to date" -> Idle. `installer.lastFilePath` and the adopted manifest stay in memory but nothing can call `install()` without passing `runAction`'s fetch (`openInstallConfirmation` only acts when waiting). File is deleted at next start (`_deleteStaleDownloads`) | Safe |
| 6a. Required run, phase `waiting` (resume pending, covered app) | `_check` skips (visible failed card, `blocked`). The auto-resume timer restarts the download WITHOUT asking the server (`_autoResume` `:1004-1024`), up to 3 times (`maxAutoResumes`). The fetch happens only at `continueUpdate` after verification | Safe for install, but the retire does not reach this phone until the download ends or "Back to Home" is tapped. Cost: data, time, covered app |
| 6b. Required run, phase `downloading/verifying/copying` | `_working` is true: ignored. Verification ends -> `continueUpdate` fetches -> "up to date" -> `_resetCard` -> `notifyListeners` clears the run (phase null) -> app uncovered. Window: between that last fetch and `install()` (`_countPending` plus `_installRequired`, seconds) a retire is not seen | Safe except a seconds-wide race |
| 6c. Required run, Android confirm screen (`UpdateInstalling waitingForUser`) | `_working`: retire is ignored; the worker can still confirm and install the retired build | NOT halted. Matches the brief's "does not stop an install already running" but add it to the runbook: after a retire, phones on this screen may still install |
| 7. Home locked, no run | `_check` always asks while locked and not blocked (`:624`). Answer "up to date" -> Idle -> `_homeLocked` false -> lock off at the next tick (<= 10 min after a sync tick) or Home open | Safe. This is the one state where a retire reliably ends a lock |
| 8. Refusal remembered (`app_update_refused`) | Retire key `0:<placeholder>` never equals a refused key. Refusal row is not cleared by `upToDate` (only `_forgetSaved`). Phone with `UpdateFailed(IdentityMismatch)` as state: `_apply` `refused`/`upToDate` -> Idle | Safe. A later re-publish of the SAME refused release shows the refusal again (existing behaviour) |
| 9. Retire arrives while `UpdateFailed` (download error, not blocked) | `UpdateFailed` is not `_working`: card hidden, Idle | Safe |

Where it fails to halt or does harm:
1. B4/B6a/B6b: running downloads continue; B6c: a confirm screen can still install. Runbook must say "a retire is not a recall".
2. After a retire the in-memory `_manifest` still holds the bad release; only `_state` carries "no card". Any new code that reads `_manifest` without checking `_state` (the reverse of today's `_homeLocked`) would revive the lock. Keep a test "after retire, `homeLock` stays false after 3 further notifications" (partly covered by `app_update_controller_test.dart:2734-2742`).
3. Script side (not app): the existing script reads the live manifest for `packageName`, `publishedCertSha256`, `baseUrl`, `tenantId` and dies with "no identity fields" if all are empty (`github_publish.sh:182-190`). A retire manifest that omits them would force `FIRST_RELEASE=yes` on the next real publish. The retire manifest must carry the identity fields and the true last `versionCode` must be remembered elsewhere (see C4).
4. A retire is channel-wide. It also ends every live required update and every lock, including the one you wanted to keep. Publishing the next release is the only way back.
5. Phones that did not see the retire (offline during the window) still hold the card; a later re-publish of the same APK is "same" and ignored (A16/C9).

Existing tests already cover the tap and the lock for a lower-number answer (`:430-439`, `:1744-1750`, `:2734-2742`). The brief's "controller test must prove ..." is therefore mostly done; what is missing is a test that uses `versionCode: 0` specifically, and tests for B4/B6a (the retire arriving mid-download, install still blocked at `continueUpdate`).

## C. Loopholes and regressions the brief misses

Ranked by damage.

**C1. Key header means no revocation. "Until the key is rotated" is false for phones already in the field.**
The key lives in each APK's `.env`. A phone on build N can only send build N's key. To revoke a leaked key the edge must reject
it, and then every phone still on a build that carries it gets 403 on HEAD and chunks. 403 is permanent
(`update_decisions.dart:159-166`), so those phones can never update in-app again; only a hand-passed APK helps. So the key
can only be added to, never removed, until the last old build is gone. That is the advisor's point in stronger form
(dissent in Q2). If a key stays, the edge must hold a SET of valid keys (CloudFront KeyValueStore), rotation = add, and "revoke" is
not a real operation. The same holds for the channel path and the domain: all three are baked into the APK for life.
Recommend the brief state: every rotation (key, path, domain) costs a bridge release on the OLD location, exactly like the GitHub bridge.

**C2. HEAD 403/404 with a wrong key or wrong path gives silent corruption instead of a clear failure (E2 is worse with a key).**
A function-generated 403 on HEAD has `content-length` 0 or the error body's size. Dart engine: `totalBytes` = that, plan of
that size, file truncated to it (`digit_downloader.dart:177-179`), then sha mismatch -> `DownloadChecksumMismatch`, which
`resumesByItself` treats as final and the card shows "bad checksum", not "forbidden". Kotlin: size mismatch deletes the partial
(`.kt:443`). Zero-byte plan behaviour of `ChunkPlanner` is UNVERIFIED. E2 must be fixed BEFORE the key exists, not "whatever the
host". It is a hard prerequisite of A5, not an add-on.

**C3. The 404 rule is a pure function today.** `recheckDecision` (`update_decisions.dart:42-58`) has no knowledge of the host. The
change needs a parameter (for example `notFoundEndsOffer`) threaded from `_apply` and `runAction` (`:629`, `:725`), and the existing
ruling-P4 test (`app_update_controller_test.dart:2734`, "a 404 or an up to date answer ends the lock") must be split by host. Without a
test per host, a refactor flips the lock rule on one host silently. Decide how a build knows it is on the new host:
presence of `UPDATE_MANIFEST_URL` (explicit), not "host is not github.com" (string guess).

**C4. The retire manifest destroys the script's memory of the highest version ever published.**
`github_publish.sh:176-178` compares the new build with the LIVE manifest. After a retire (versionCode 0) the script would accept any
versionCode, including one equal to the retired bad release. That is dangerous: phones that already installed the bad
code N see a fixed build also numbered N as "not newer" and never update. Rule needed: refuse any versionCode ever published, using
`releases/<vc>.json` (write once, `If-None-Match: *`) or the max over `releases/`. Write-once APK keys (`<vc>-<sha>`) permit two APKs for one
versionCode, which makes this worse, not better.

**C5. Cache-Control is not mentioned and the CloudFront default is 24 hours.** If the manifest object has no `Cache-Control`,
CloudFront's default TTL is 86400 s. Then the "60 second" staleness is a 24 hour staleness, including for the retire manifest and for ending
a lock. The script must set `Cache-Control: max-age=60` (and ideally `stale-if-error`) on the manifest and `public, max-age=31536000, immutable`
on `apk/` and `releases/`, and the publish must create an invalidation for `<channel>/manifest.json` as a belt. The read-back through
one edge proves nothing about the other edges: each PoP has its own cache, so "poll until the new version shows" is only true for the
publisher's PoP. Also set the content type `application/json; charset=utf-8`: `http`'s `response.body` decodes with a Latin-1 default when no
charset is sent (UNVERIFIED for this `http` version), and `releaseNotes` can hold non-ASCII text.

**C6. CloudFront compression and range requests.** If "Compress objects automatically" is on and the `Content-Type` is compressible, a gzip
answer breaks `Content-Length` on HEAD vs the range plan. Both engines send `Accept-Encoding: gzip` by default (Dart `HttpClient.autoUncompress`,
`HttpURLConnection`). APK type `application/vnd.android.package-archive` is not compressed by default (UNVERIFIED), but the setting must be off
on the `apk/*` behaviour and checked in probe P-1 (compare HEAD length with the S3 object size).

**C7. The `downloadUrl` in the manifest is unrestricted and the key header goes to it.** `headersBuilder` is applied to whatever host
`manifest.downloadUrl` names (`digit_installer.dart:159`, `native_background_bridge.dart:59`). Anyone who can write the manifest can point it at a host
they run and receive the key. Today the only protection is the sha256 plus Android's same-key rule. Add: the app refuses a `downloadUrl` whose
host differs from the manifest URL's host (new test), and the key is sent only to that host.

**C8. The one irreversible URL has three single points of failure and no check at build time.**
(a) A typo in `UPDATE_MANIFEST_URL` in a field build: 403/404 forever = "unreachable" under the new rule (C3), the card never shows, no error
anywhere, and the only fix is a side-loaded APK. (b) The domain: if the eGov domain or its DNS ever moves, every phone is stranded. (c) The
distribution: the CNAME must point at a name you control, not a raw `*.cloudfront.net` name, and the domain must be owned by an eGov team that
renews it. Add to the publish script: read `UPDATE_MANIFEST_URL` and the key from the built APK's `.env` (the script already unzips it,
`github_publish.sh:129-131`) and require a 200 + parseable manifest + identity match from that URL BEFORE any upload. The first release of a
channel (FIRST_RELEASE) has no live manifest to compare, so this gate is the only protection there.

**C9. Flags under the same release key are stale in the app, which breaks the brief's "publish retire, then re-publish" recovery.**
`_apply` `same` branch with `_fromSaved` calls `adopt(manifest)` but does not assign `_manifest` (`app_update_controller.dart:1083-1086`). The lock
and required flags come from `_manifest` (`:362-367`), so a phone that restored a saved lock-on release keeps the lock after the server's manifest
loses `lockHome` under the same `versionCode:sha256`, until that phone sees a retire (Idle) or a new release. Fix options: put the flags into the key
(`manifestKey`), or set `_manifest = manifest` in that branch. This is not S3-specific but S3 operations (retire/re-publish) rely on it. Test: saved lock-on, server answers same key
without the lock -> lock must end.

**C10. Cert pin "fix" would turn on a dormant check that can block all updates on old Android.** If the script is changed to write
`signingCertSha256`, `_verifyFailure` (`digit_installer.dart:190-195`) fails with `SignatureMismatch` whenever `getApkSigningCertSha256` returns null
(`actual == null`), unlike `apkMismatch` which skips when Android returns nothing (`:576-579`). The notes record Android 9 cert read as unverified. Enable it only
with the null case treated as "skip" and a test on an Android 8/9 phone or emulator. Also write BOTH field names for a transition, because the script reads
`publishedCertSha256` from the live manifest (`:182`) and dies on a live manifest without identity fields (`:183-190`).

**C11. GitHub bridge: two hosts, two meanings of 404, one APK each.**
- Old GitHub-URL phones: 404 on `releases/latest/download/manifest.json` = "gone" (ends lock). New S3 builds: 404 = nothing. One build has one meaning,
  picked from its own `.env`; the bridge release is the last build that has the old meaning AND carries the new URL, so after installing it the phone
  switches meaning. The brief does not say which meaning governs a phone that holds the bridge release's card but not yet the new APK: the old one.
- The bridge APK cannot live behind the key: GitHub-URL builds send no key, and an A5 edge answers 403 (permanent) to them. The bridge release's `downloadUrl` must
  stay on GitHub, public, forever. That repo remains public and listable (the exact thing the move wants to end) for as long as such phones exist.
- Required updates and locks live on both hosts during the bridge. A GitHub release that is still lock-on while S3 has moved on locks the old phones until
  they take the bridge. The bridge release must have no lock (or an explicit decision), and `check_live_is_newest` / "never delete a lock-on release" must remain in
  force for the GitHub script.
- Two publish scripts or one script with two transports: an S3-URL APK pushed to GitHub dies on `APK_REPO` regex (good); a GitHub-URL APK pushed to S3
  must be refused too (new test).
- versionCode must be monotonic across both hosts. The S3 manifest for the bridge number must exist first, otherwise a bridged phone checks S3, finds no manifest and
  never learns of later releases until one appears.
- The "All releases" screen is dead (A22): delete it and `githubReleasesApiUrl` in the same change; there is nothing to bridge.

**C12. Updater turns OFF if only half the code is migrated.** Three gates read the GitHub-only getter: `_start` (`:508`), the menu item
(`authenticated.dart:653`), and `usableSavedUpdate` (`repo.isEmpty` returns null, `update_decisions.dart:89`). A build with only `UPDATE_MANIFEST_URL`
and a missed gate has no card, no menu entry and no saved restore, with no error. Test: build with each of the two keys alone and with both.

**C13. Saved-update key migration.** Old value `{repo, manifest}`; new build compares `saved.repo` with the new source id and drops it once (the brief says this).
Check two more things: (a) a LOCKED phone that loses its saved update at the switch loses its offline lock until the first successful check; acceptable only if the
build that switches is itself >= `requiredBelowVersionCode`, which holds for the bridge but not for an arbitrary first S3 build; (b) `app_update_refused` is not host-scoped.
Keep it that way (refusals are by release key) and add a test.

**C14. UAT vs PROD share a package name; the channel mapping is a second source of truth.** The brief maps channel -> state in a private repo. The APK's own
`.env` already holds the manifest URL, `BASE_URL`, `TENANT_ID`: the script should derive the channel from the APK and fail if the config repo disagrees,
not choose a channel. Lessons log (2026-12-08): a tree sat on a PROD `.env` when a test publish was about to run. With two buckets the script must refuse a PROD
`BASE_URL` for the non-PROD bucket and the reverse. The phone side is already safe (`targetMismatch`, `apkMismatch`).

**C15. Shared phones and offline-for-days phones.**
- Checks only run after login, so a never-logged-in phone never sees a retire or a lock end; shared phones with one user logged in still do.
- A phone offline for a long time restores the saved update, keeps the saved lock, and cannot install (needs internet). On reconnect it checks first, so a retire or newer release reaches it before any
  install. Good. But it will then jump to the NEWEST release (skipping several); required-below logic still works; confirm with a test that a saved N+1 is replaced by N+3.
- A required update needs the logged-in user's records at zero (`installWhenSynced`), counted for the current user only. A second user's unsynced records on a shared phone are not counted. Existing issue, but the S3 move adds nothing to fix it; list as known.
- Device clock is not used by the update path (good), but TLS to the new host needs a sane clock: a phone with a wrong date fails TLS to CloudFront exactly like to GitHub. No regression.

**C16. HEAD or range answers on CloudFront that must be probed, not assumed (add to P-1).** (a) Second range GET shows `x-cache: Hit` (does CloudFront cache ranges or forward them on
every request?). (b) HEAD returns identical `ETag` from two different edges. (c) The origin domain is the REGIONAL S3 name (`bucket.s3.af-south-1.amazonaws.com`): a
new bucket on the global name can answer 307 redirects to the regional name during the first hours, and the app's clients follow redirects only where the engine does (UNVERIFIED).
(d) SSE-S3 only: SSE-KMS with OAC needs a key-policy grant and fails as 403 on every object.

**C17. Test inventory the brief omits.** (1) both `.env` keys parse/precedence; (2) the key header present on HEAD and every chunk in the Dart engine (fake client) AND the Kotlin engine
(only `StorageCheckTest` exists today under `android/src/test`; a Kotlin header test is new work or a device check); (3) E2: HEAD 403/404/200-with-HTML; (4) E3: a retry after a partial chunk must not double count
(RED first); (5) 404 per host; (6) retire at each state in section B; (7) saved-update migration and C9; (8) `downloadUrl` host rule; (9) bash tests for the new transport with a fake `aws` and a fake CloudFront,
including "manifest overwritten only after read-back" and "reuse of a versionCode refused"; (10) release-build run on the moto e13 for P-3 (lesson: debug and release differ).

## D. Production scoring of the brief's system design

Scale 0-5 (5 = could ship as written). Missing items are concrete numbers or steps to add.

### D1. Consistency: 3.5 / 5
Good: write-once content-addressed APK keys; publish order (APK, read-back, release record, manifest, poll); compare-and-swap on the manifest; manifest and APK are never mixed.
Missing:
- Cache headers (C5): manifest `Cache-Control: max-age=60, stale-if-error=86400`; `apk/` and `releases/` `max-age=31536000, immutable`; an invalidation of `/<channel>/manifest.json` per publish (first 1,000 paths a month are free; state the budget).
- Define "published": 200 from the publisher's PoP is not "published everywhere". Add an external canary (see D6) that must read the new version from at least 2 networks within 3 minutes, else page.
- Retire/re-publish needs C9 fixed, or the runbook must say "flags are final per release; use a new versionCode".
- versionCode registry: `releases/<vc>.json` created with `If-None-Match: *` and a rule "never reuse" (C4). Without it the retire manifest loses the high-water mark.
- The conditional-write support in af-south-1 and in the CLI version used for a 67 MB multipart upload is UNVERIFIED (P-5 must cover `CompleteMultipartUpload`, not only `PutObject`). Fallback: because the APK key includes the sha256, overwrite of the same key with the same bytes is harmless; the real CAS is only needed for `manifest.json` and `releases/<vc>.json` (small, single `PutObject`).
- Replication lag if a second bucket is added (D2): the manifest must be copied last.

### D2. Availability: 3 / 5
Good: single region argued; unreachable keeps state; lock ends only by publishing.
Missing:
- Lock-time outage is the one unsafe case, and the brief solves it with a process rule. Cheaper technical option to price: CloudFront origin group failover to a second bucket (cross-region replication to eu-west-1 or a second Africa AZ-independent bucket) plus `stale-if-error`. Cost is storage of ~67 MB x releases and a replication rule; benefit is the manifest and APK survive loss of the af-south-1 S3 endpoint while the DIGIT backend (Sync) is up. The brief's argument "backend in same region" is true for outages of the whole region but not for a S3-only incident.
- SLA numbers to state: S3 Standard 99.9% availability SLA, CloudFront 99.9%, Route 53 100%. Plan for the worst of them: ~43 min/month. State the longest tolerated lock-on outage (suggest 4 hours before the "pass the APK from phone to phone" fallback starts) and who calls it.
- Origin protocol, TLS: ACM certificate in us-east-1 for CloudFront; auto-renew; alarm 30 days before expiry (ACM metric `DaysToExpiry`).
- Price class: `PriceClass_100` has no African edge. Use `PriceClass_200` or `All` so that Lagos/Johannesburg/Cape Town edges serve the phones (UNVERIFIED which edges serve Nigerian SIMs; P-7 measures it).
- Domain custody (C8): owner, renewal date, DNSSEC off or on, CNAME not alias to a raw distribution name; runbook "move the distribution without changing the hostname".
- Field network: the new hostname needs allow-listing on any MDM or SIM firewall (Q10) before the first build ships; add a hard gate "P-7 passed on every operator in every state" before the URL goes into a field `.env`.

### D3. Rate limiting and throttling: 2.5 / 5
The brief's stance (no block at launch, count-only WAF, 429 not 403) is right, but it has no numbers and no client budget.
Add:
- Per phone per release: 1 HEAD + 4 chunk GETs (`chunkCount = 4`, `installer_config.dart:18`) + up to 3 retries each (`maxRetriesPerChunk = 3`), so 5 to 17 requests; plus up to 3 auto-resumes x (1 + 4 [+ retries]) = at most ~65 requests in a bad network. A carrier NAT with 1,000 phones can therefore produce ~17,000 to 65,000 requests per release in minutes. Any per-IP block below ~100,000 requests / 5 min would hit NAT users. Proposed first thresholds: WAF rate rule (count only) on the `apk/` path at 20,000 requests / 5 min / IP; on `manifest.json` at 2,000 / 5 min / IP; review after one real release; when a block is turned on it must be a custom response 429 with a `Retry-After` header (WAF custom response supports a status code and headers) and must not apply to the `apk/` path.
- Manifest load: Home opens and ticks are not synchronised by design, but 08:00 log-ins are. Plan for 5,000 phones in 5 minutes = ~17 requests/s per state, ~300 requests/s if all 18 environments peak together. Both are trivial for CloudFront; the cost line is WAF per-request pricing and logs.
- Client budget (new app work, small): jitter of +-20% on the 10-minute tick and a random 0-60 s delay before the first check after login; chunk retry delay 300 ms x attempt with +-50% jitter, capped at 30 s; honour `Retry-After` (seconds, cap 120 s); no retry on 4xx other than 408/429 (both engines, same rule); after 3 restarts without progress stop (existing) and show "try later" with the time of the next automatic try. A hard global cap: at most one automatic restart per 5 minutes after the 3rd failure, per phone.
- Server side cost protection: CloudFront monthly budget with an alert at 50/80/100% of the expected 1-release cost (suggest 2x the 335 GB figure per state per month); a bytes-per-day alarm on the distribution (`BytesDownloaded` metric needs additional metrics enabled); a runbook step "if alarm: turn on the WAF block rule on the `apk/` path for the top IP, check logs, decide".
- Throttle at the edge for the key-looping abuse (C1): cannot be stopped by the key; only by a per-IP rule with a high threshold and a budget alarm.

### D4. Security: 3 / 5
Good: honest threat model; OAC; no list right; narrow publisher role; identity checks stay in the APK.
Missing:
- Key design (C1, C7): store the key in KeyValueStore as a set; decide that rotation is add-only; send the key only to the manifest host; do not log it (grep the app for any `debugPrint` of headers before shipping).
- Publisher: short-lived SSO role (maximum session 1 hour), MFA required, role limited by prefix `<channel>/`, no `s3:DeleteObject`, no `s3:PutBucketPolicy`; bucket policy that denies non-TLS; Block Public Access on; SSE-S3; versioning ON with a lifecycle rule that keeps noncurrent versions >= 365 days for `manifest.json` only.
- Audit: CloudTrail S3 DATA events for the bucket (off by default), an EventBridge rule on `PutObject` of any `manifest.json` that posts "who, which channel, which version, required?, lock?" to the team channel. This gives two-person awareness without two-person approval and turns a stolen-role publish into a visible event within a minute.
- Manifest signing is deferred; at minimum record the sha256 of every live manifest in the audit post so a silent edit is detectable.
- Rollback attack: a stolen role could publish an OLD legit APK with a higher versionCode only if the build exists; `apkMismatch` requires the APK's own versionCode to equal the manifest's (`digit_installer.dart:581`). Fine; state it.
- Edge rule: CloudFront Function runtime and cost (a few cents), function code in git with a test; the failure mode "function bug returns 403 for all" is covered by P-1 and a post-deploy canary.
- Public repo hygiene during the bridge: list what the public bridge release reveals (build identity, the S3 URL and key inside the bridge APK!). The bridge APK carries the new URL and key and sits on a PUBLIC GitHub page: the key is public the moment the bridge is published. Decide before the bridge whether the key protects anything at all (strengthens the A5-nokey dissent).
- SSRF/open redirect: manifest `downloadUrl` host rule (C7).

### D5. Cost: 3 / 5
The 35-55 USD per state per release estimate is plausible and marked UNVERIFIED. Missing: 18+ environments x 2 to 4 releases a month x 335 GB is 12 to 24 TB a month, so budget in the hundreds of USD a month, plus WAF (about 5 USD per ACL, 1 USD per rule, 0.60 USD per million requests), logs, CloudTrail data events (0.10 USD per 100,000 events), invalidations beyond the free tier. Put the monthly cap and its owner in the plan.

### D6. Observability: 2.5 / 5
Good: read-back; CloudFront logs; alarms listed by name.
Missing concrete items:
- SLIs: (1) manifest availability = share of synthetic GETs that return 200 + valid JSON + `versionCode` equal to `releases/latest.json`; target 99.9% over 30 days. (2) APK path 200/206 rate for a 1 KB range request every minute from 2 regions, one of them a Nigerian SIM or a cloud probe in Lagos if available. (3) Publish-to-visible time (p95 under 3 minutes).
- Canary: a scheduled Lambda or external monitor that fetches each channel's manifest, checks identity fields, checks the `downloadUrl` host equals the manifest host, and does a HEAD with the key. Alert when the manifest contains `lockHome: true` and 403/5xx rate > 1% (lock-time outage).
- 403 alarm: CloudFront metrics do not split by path. Use standard access logs to S3 + Athena or a metric filter via real-time logs; alarm: 403 on `*/manifest.json` > 5 per minute for 5 minutes.
- Uptake: unknown from the app side (UNVERIFIED whether the sync request carries the app version). Proxy: per-APK-key distinct client IP count in the logs (distorted by NAT). Add a cheap app-side fix: send the installed versionCode in the manifest request as a header (`X-App-Version`) so logs count versions per day without any backend change.
- Runbook entries missing: (a) publish; (b) retire (with the limits of section B); (c) lock-on outage; (d) wrong manifest published (restore previous version of `manifest.json` from S3 versions, then publish a corrected release); (e) key leak; (f) cost alarm; (g) bridge; (h) first release of a new channel; (i) who is on call and on what hours.

### D7. Overall

| Dimension | Score |
|---|---|
| Consistency | 3.5 |
| Availability | 3.0 |
| Rate limiting / throttling | 2.5 |
| Security | 3.0 |
| Cost | 3.0 |
| Observability | 2.5 |

The design is a sound first draft but not production-ready. Blocking items before build: C1/C2 (decide the key and fix E2 first), C3 (404 rule per host), C4 (versionCode registry),
C5 (cache headers), C8 (URL smoke gate in the publish script), C10 (do not turn on the cert pin blindly), C12 (migrate all three GitHub-only gates).


