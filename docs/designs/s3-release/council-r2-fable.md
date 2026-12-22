# Council round 2 (validation) - Fable

Target: `concepts_brief.md` (2026-12-19, round 1). Branch read: `smc-mc-base-push-apk-updates` at 76ca7f635.
Method: every code line below was read in this session. AWS / GitHub behaviour was NOT probed; those items say UNVERIFIED.
Paths: `ctl` = `apps/health_campaign_field_worker_app/lib/installer/app_update_controller.dart`,
`dec` = `.../installer/update_decisions.dart`, `inst` = `packages/digit_installer/lib/src/digit_installer.dart`,
`dl` = `packages/digit_downloader/lib/src/digit_downloader.dart`, `cw` = `.../engine/chunk_worker.dart`,
`kt` = `packages/digit_downloader/android/.../BackgroundDownloadService.kt`.

## A. Code claims in the brief

| # | Claim (brief section) | Verdict | Evidence |
|---|---|---|---|
| 1 | `headersBuilder` is sent on the manifest GET and passed to the download (`digit_installer.dart:111,159`) | TRUE | inst:111-112 (manifest GET), inst:159 (DownloadRequest) |
| 2 | The header goes on HEAD and on every chunk in both engines (`kt:649`) | TRUE | Dart: dl:134-135 (HEAD), cw:58-60 (each chunk fetch calls the builder again). Kotlin: kt:687 (HEAD), kt:649 (each chunk). Kotlin gets the headers once, as an Intent extra (kt:325, 339-341; `native_background_bridge.dart:59-68`), and the service is `START_REDELIVER_INTENT` (kt:83), so a redelivered start reuses the same header values |
| 3 | A 200 reply to a ranged request corrupts the file (`chunk_worker.dart:63-100`) | TRUE | cw:63 accepts 200 and writes the body from `startPosition`. Same in Kotlin kt:655. Only harmful when the chunk does not start at byte 0 |
| 4 | Checks run at most every 10 minutes (`tickCheckInterval`) | PARTLY | ctl:124, 594-604 limit only the auto-sync tick. Every Home build of the card also checks (`installer_card.dart:56`), with no interval. Both are skipped while a confirmed card is shown (ctl:620-626) |
| 5 | A confirmed card ignores "older" (`ctl:1093`) | TRUE | ctl:1092-1094. Not ignored when the card is from the saved copy or refused |
| 6 | `fetchLatest` says "up to date" for a version code at or below the installed one (`inst:127`) | TRUE | inst:127. Note: this line runs BEFORE the server/tenant check (inst:129-135), so identity is never checked for such a manifest (see C1) |
| 7 | "Up to date" hides the card, ends the lock, forgets the saved update (`_apply`) | TRUE | ctl:1099-1103; lock ends through `_state is! UpdateIdle` (ctl:362-367). `_apply` does nothing while `_working` (ctl:1076) |
| 8 | Retire reaches "locked phones at any check" | PARTLY | Only when no run is active and nothing is busy: ctl:617 and `!(_homeLocked && !blocked)` at ctl:624 |
| 9 | Retire reaches "every phone at its next tap, because each tap asks the server again (`runAction`)" | PARTLY | TRUE for every `UpdateAction` (ctl:723-729). Two buttons do not ask: "Open install screen" (ctl:754-760) and "Cancel install" (ctl:763-765). The automatic download restart does not ask either (ctl:1004-1023) |
| 10 | The retire manifest must still parse; `version`, `downloadUrl`, `sha256` need placeholder strings | TRUE | `update_manifest.dart:59-62` hard casts. `versionCode` must be a JSON integer (`as int`, line 60); `"0"` or `0.0` gives a parse failure = "unreachable" = nothing halts |
| 11 | The app identifies a release by `versionCode:sha256` (`dec:7-8`) | TRUE | dec:7-8 |
| 12 | Flags edited in place for the same APK are "seen as same and ignored by running apps" | PARTLY | A confirmed card ignores them (ctl:1081-1082). But a phone with no card takes the new flags (ctl:1095-1098), and a phone with the card takes them when the file is verified (`_manifest = state.manifest`, ctl:1212-1214; the comment at ctl:846-850 describes this). So an in-place edit gives a MIXED fleet, which is worse than "ignored". The rule "never edit in place" is right |
| 13 | Download task id is `versionCode.sha256`, not the URL (`inst:64`) | TRUE | inst:64 |
| 14 | E2: the HEAD status is never checked (`dl:135-138`, `kt:415-421`); the partial file is then deleted (`kt:443`) | TRUE | dl:135-138; kt:415-421; kt:443. The Dart engine instead truncates the file to the wrong size (dl:177-178) |
| 15 | E3: a Kotlin chunk retry counts the same bytes twice (`kt:619-631`) | TRUE | `position` is assigned only when `fetchFrom` returns (kt:625); on an exception it keeps the start value while `receivedAtomics` already grew (kt:670). The comment at kt:636 says the opposite of what the code does |
| 16 | The Dart worker has the same defect (`cw:40-79`) | TRUE | Outer `position` (cw:41) is never updated; `onBytes` (cw:79) already counted |
| 17 | E1: a fresh manifest of the same release is thrown away (`ctl:1081-1083`) | TRUE | ctl:1081-1082 returns before `adopt`; a changed `downloadUrl` never reaches the installer |
| 18 | Chunk retries: no jitter, retry on 4xx, ignore `Retry-After` (`cw:49-53`) | TRUE | cw:49-53; Kotlin kt:627-631 (300 ms x attempt, every exception) |
| 19 | 404 manifest ends the lock; 403/5xx change nothing (`dec:54-57`) | TRUE | dec:54-57; ctl:1079-1080; ctl:1099-1103 |
| 20 | A 403 or 404 on a chunk stops the download for good (`dec:159-166`) | TRUE | dec:159-166, ctl:957-964. "For good" = until the worker taps "Try again". Each chunk is first retried 3 times (inst config: `maxRetriesPerChunk = 3`) |
| 21 | `encodeSavedUpdate` stores `repo` (`dec:75-92`) | PARTLY | Right content, lines are dec:71-92 |
| 22 | Updater is on 3 origin branches, first commit 3cc51af84 (2026-10-07), no release tag | TRUE | `git branch -r --contains 3cc51af84` = smc-mc-app-installer, smc-mc-base-push-apk-updates, smc-mc-develop; `git tag --contains` empty (local tags only) |
| 23 | The 3 required-update commits are pushed (origin at 76ca7f635) | TRUE | `git rev-parse origin/smc-mc-base-push-apk-updates` = 76ca7f635. The push time 00:18 is UNVERIFIED |
| 24 | "All releases" calls the GitHub API (60/hour per IP) | TRUE (code) | `releases_page.dart:22-27`, `installer_config.dart:32-33`. The 60/hour number is UNVERIFIED by me |
| 25 | `download_image.dart:12` is a plain `http.get` with no token | TRUE | `download_image.dart:12`, URL built at :32-33 |
| 26 | The script writes `publishedCertSha256` (`github_publish.sh:332`); the phone reads `signingCertSha256`; the APK cert is still compared (`inst:576-579`) | TRUE | script:332; `update_manifest.dart:63`; inst:229-234 never runs; inst:576-579 runs only when Android returns both certificates |
| 27 | The phone refuses a manifest or APK made for another server or tenant | PARTLY | TRUE for a manifest above the installed version (inst:129-135) and for the APK (inst:588-593). NOT for a manifest at or below the installed version (see row 6) |
| 28 | "logcat prints URLs in release builds" (P1, A5-nokey row) | UNVERIFIED | I found no log line in `lib/installer`, `digit_installer` or `digit_downloader` (Dart or Kotlin) that prints a URL or a header. The manifest GET uses a plain `http` client, not the logged Dio client. A URL can appear inside an exception text (`DownloadNetworkFailure(e.toString())`, dl:300), but I found no place that prints it |
| 29 | `digit_downloader` and `digit_installer` need no change for the host move itself | TRUE for the packages | The app must change: `ctl:508` turns the updater off when the repo is empty, and `ctl:517-519` builds headers only for a GitHub token |
| 30 | The 15 s check timeout, chunk count | TRUE | `installer_config.dart` (package): `checkTimeout` 15 s, `chunkCount` 4, `maxRetriesPerChunk` 3 |
| 31 | Filestore allowlist, 5 MB limit, 18 environments, af-south-1 | UNVERIFIED | Other repo; not re-read in this round |
| 32 | A controller test for "tap on a card after a retire answer does nothing" is needed | PARTLY | Two tests already cover a tap that gets "up to date": `app_update_controller_test.dart:435` and `:1747`. Missing: `versionCode: 0` through the real `fetchLatest`, and the states in section B |

Net: no claim is plainly FALSE. Eight are PARTLY, and three of those change the design (rows 6/27, 9, 12).

## B. The retire manifest (`versionCode: 0`) traced per state

In every case `fetchLatest` returns `UpdateUpToDate` (inst:127) and the decision is `upToDate` (dec:53).

| State | What happens | Safe? |
|---|---|---|
| No card | Check runs (ctl:620 is false because `isVisible` is false). `_apply` resets, `UpdateIdle`, forgets the saved copy (ctl:1099-1103). No visible change | Safe |
| Confirmed card shown, no lock | Background checks are SKIPPED (ctl:620-626). The card stays, and for a required release the "Update required" reminder still opens (ctl:393-400). At the next tap: fetch, `upToDate`, card hidden, toast "This update is no longer offered", `_perform` not reached (ctl:727-729). A tap on a required card first sets `_requiredRun` (ctl:679); the notify after `UpdateIdle` clears it (ctl:473-476) | Safe. Halts only at a tap or "Check for updates". A phone nobody taps keeps offering the retired release for as long as the process lives |
| Saved offline update restored at start | `_fromSaved` is true, so the background check asks (ctl:623). Online: card hidden, lock off, saved copy removed. Offline: card and lock stay; every tap answers "Internet needed" (ctl:720-722) | Safe. The verified file stays on disk until the next start (`_deleteStaleDownloads`, ctl:578-592) |
| Download running | Checks answer `busy` (ctl:617); `_apply` returns at once (ctl:1076). The download finishes and is verified; `_onState` SAVES the manifest again (ctl:1212-1214). One-tap run: the card calls `continueUpdate`, which fetches, gets `upToDate`, resets. Plain download: "Install now" shows; the tap fetches and halts | Safe (nothing installs), but **does not halt**: the full 67 MB is still pulled. The native service also restarts the download by itself after the OS kills the process (kt:79-83), with the app gone |
| Download stopped, automatic restart waiting (not required) | State is `UpdateFailed`, card visible, not locked: background checks skipped. `_autoResume` (ctl:1004-1023) starts the download again WITHOUT asking the server, up to 3 times without progress | Safe, does not halt the download; the install step halts |
| File downloaded, waiting for "Install now" | Background checks skipped (no lock) or asked (lock). The tap: `runAction(install)`, fetch, `upToDate`, reset; `installer.install()` is not reached. Offline tap: "Internet needed" | Safe |
| Required run, covered app, `waiting` phase | Background checks skipped even with a lock, because `blocked` is true (ctl:624). The side menu is covered. The automatic restart continues the download without asking. When verified, `continueUpdate` fetches, gets `upToDate`, sets `UpdateIdle`; the notify clears the run (ctl:473-476) and the cover and the lock end. "Back to Home" (ctl:412-415) ends the run; then the lock rule lets the next check ask | Safe. Halts late: only after the whole download, or after "Back to Home" |
| Required run, Android's confirm screen is open (`UpdateInstalling(waitingForUser)`) | `_working` is true: every check is `busy`. "Open install screen" is local (ctl:754-760). The worker confirms and Android installs the retired release | **Fails to halt.** This is the one state where a retired release still installs after the retire was published. The brief says "does not stop an install already running"; it should name this state, because Android can wait on that screen for hours |
| Home locked, no run | Every check asks (ctl:618-626): tick (10 min), each Home build, menu. `UpdateIdle`, lock off, saved copy removed | Safe, and this is the intended lock release. It is also the cheapest way to unlock a whole state by mistake (see C1, C2) |
| Refusal remembered | `isRefused` true, so the check asks (ctl:622). `UpdateIdle`, saved copy removed. The `app_update_refused` entry is never removed; if the same `versionCode:sha256` is offered again it is refused from memory (ctl:1117-1123) | Safe |

### B findings that the brief does not have

- **B1. "Retire, then publish a lower version" leaves phones stuck, and locked phones stay locked.**
  Bad release = 130 (lock on). Publish retire. Publish 129 (the previous good build) for phones on 128.
  A phone that showed the confirmed 130 card and did not see the retire answer in between (offline for a day, or
  a 10-minute gap) now gets 129 = `older`. `ctl:1092-1094` keeps the card. Every tap answers "Couldn't confirm
  this update" for ever. With `lockHome` on 130, Home stays locked until the process restarts (after a restart
  the card is `_fromSaved`, and `older` then shows 129).
  Rule for the runbook and the script: **the first release after a retire must have a version code above the
  highest ever published in the channel.** The script cannot know that number from the live manifest once it is
  a retire manifest (next point).
- **B2. The retire manifest erases the script's memory.** `check_against_live` (script:154-194) compares with
  the live manifest only. With `versionCode: 0` live, any version passes `APK_VERSION_CODE > live_code`
  (script:178), the live lock and required number read as empty (script:169-171), and placeholder identity
  fields make the script stop and ask for `FIRST_RELEASE=yes` (script:185-189), which then skips the
  package / key / server / tenant comparison. So right after an incident, the publish checks are at their
  weakest. Fix in the design: the retire manifest must carry the real `packageName`, `publishedCertSha256`,
  `baseUrl`, `tenantId`, plus `retiredVersionCode` and the previous flags; the script compares with the highest
  `releases/<versionCode>.json`, not with `manifest.json`.
- **B3. Halting needs a tap on most phones.** A confirmed card without a lock never asks in the background. So
  "retire" stops new offers and stops installs at the tap. It does not remove the card from idle phones.
  That is safe, but the brief's wording "it reaches ... every phone" will be read as "the card goes away".
- **B4. The halt is not faster than the cache.** With a 60 s CloudFront TTL, a tap in that minute gets the old
  manifest, decision `same`, and installs. The retire step must also invalidate `/<channel>/manifest.json` and
  the runbook must state the real halt time: invalidation time + up to 10 minutes for locked phones, "next tap"
  for the others.
- **B5. Retire also ends every Home lock in the channel.** There is no way to "end the lock but keep offering
  this APK", and no way to "halt the release but keep the lock". Changing only the flag needs a new build
  (another sha256), because the same key is ignored by confirmed cards (A, row 12).

## C. Loopholes and regressions the brief misses

Ranked by impact. "Test" names the test that should exist before the move.

### C1. Any manifest at or below the installed version ends the lock, with no identity check
`inst:127` returns "up to date" before the server/tenant check (`inst:129-135`). So a manifest written to the
wrong channel (UAT into PROD, state A into state B, a retire into the wrong folder) is NOT refused when its
version code is at or below the phone's: it hides the card, ends the Home lock and forgets the saved update on
every locked phone within 10 minutes. The brief's P8 line "the phone already refuses a manifest made for
another server or tenant, a second line of defence against cross-channel mistakes" is true only for a higher
version. UAT and PROD share a package name and UAT version codes are often lower, so this is the likely mistake.
- Fix option (app, small): check identity first; a mismatching manifest of any version = `refused` or
  `unreachable`, never `upToDate`. This changes today's comment "an older manifest is never refused" (inst:126),
  so Amit must rule.
- Fix option (no app change): the script refuses to write any manifest, retire included, whose `baseUrl` /
  `tenantId` / `packageName` / cert differ from the channel's registered identity (a small `channel.json` in the
  channel folder, written once).
- Test: controller test "locked; fetch returns a lower-version manifest of another tenant" documents the result.

### C2. The 404 rule moves the design from fail-open to fail-closed, and the brief understates it
Ruling P4 in `required-update.md` (lines 611, 730) is explicitly "fail open". After the change, a lock on the
new host ends only by a successful write of a correct manifest. Cases with no exit:
- The host name stops resolving, the certificate lapses, or the distribution is deleted: locked phones stay
  locked and cannot download. Field work in a state stops until DNS is repaired.
- The publisher cannot get credentials (SSO outage, the one person with the role is away).
- A hand-edited manifest that is not valid JSON, or has `"versionCode": "0"`: parse failure = "unreachable"
  (dec:57), so nothing changes and no phone reports it.
Missing in the brief: a break-glass role with a named second person, a 15-minute drill of "publish retire"
on non-PROD before the first lock release, and a JSON + type check in the script before every manifest write.
Also note: with no list right, S3 answers 403 for a missing object (UNVERIFIED), so the origin never sends a
404 at all. The app change is defence against a misrouted name only. It is worth keeping, but it is not what
makes the lock safe; the missing list right is.

### C3. The key (A5) cannot be rotated, and the bridge release publishes it
- Rotation: the key sits in the APK's `.env`. A phone on an old build needs the OLD key to download the APK that
  carries the NEW key. So the edge must accept old and new keys until the last phone has moved, and phones can
  be offline for weeks. "Until the key is rotated" (threat table) has no workable procedure in the brief.
  A wrong key gives 403 on HEAD and on chunks: permanent failure (dec:159-166), and on Android the partial file
  is deleted (kt:443, defect E2). Required design items: the edge function accepts a SET of keys; keys live in
  CloudFront KeyValueStore or the function code, per distribution at least (PROD and non-PROD must differ,
  because QA APKs travel widely); a written rule for when an old key is removed (never, or after N months).
- Bridge: P9 step 3 puts an APK with the S3 URL and the key on the PUBLIC GitHub repo, and step 4 keeps it
  public "for as long as such phones exist". Anyone can unzip it and read the channel path and the key. For a
  channel that has a bridge, A5-with-key gives no more privacy than A5-nokey. Amit should know this before Q2.
- Old GitHub-only builds send no header (ctl:517-519). So the bridge APK must be served by GitHub, not by the
  S3 `downloadUrl`. The brief does not say where the bridge manifest's `downloadUrl` points.
- The header must not be named `Authorization`: origin access control signs the origin request and replaces
  that header (UNVERIFIED). Use a custom name, checked in a viewer-request function (an origin-request check
  would be skipped on cache hits, UNVERIFIED).

### C4. The key header is sent to whatever host the manifest names
`headersBuilder` has no host scope: inst:159 passes it to the download of `manifest.downloadUrl`, which is any
absolute URL (`update_manifest.dart:61`, no scheme or host check). Whoever can write the manifest can make
every phone send the key to another server, or download over `http`. Both engines follow redirects with their
defaults; whether the custom header is repeated to a redirect target on another host is UNVERIFIED (Android
`HttpURLConnection`, Dart `http`).
- Fix (app, small): send the key only when `downloadUrl` is https and has the manifest URL's host; refuse a
  manifest whose `downloadUrl` is not https. Test: unit test of that rule; a manifest with an `http` or
  other-host URL.
- The brief says "`UPDATE_MANIFEST_URL`, https only" but sets no rule for `downloadUrl`.

### C5. The GitHub bridge period (two hosts, two 404 meanings)
- Three kinds of phone exist at once: old GitHub-only builds (404 ends the lock, for ever), dual-key builds on
  the GitHub URL, dual-key builds on the S3 URL. The 404 rule must be decided from the URL in use, with a test
  per row: (GitHub, 404) = `notFound`; (S3, 404) = `unreachable`; (S3, 403) = `unreachable`; menu text for each.
  `qa_update_verification_cases.tsv` and `required-update.md` (D8, P4, section 6.3) need the same split.
- GitHub "latest" follows the newest release, not the highest version. One later publish to that repo (old
  script, old habit) replaces the bridge. Needed: the old script refuses to publish to a bridged repo, and the
  repo is archived after the bridge (archived = public and read-only; that `/releases/latest/download` still
  works on an archived repo is UNVERIFIED and needs a probe).
- The bridge manifest's flags are frozen for years. If it has `lockHome`, a phone that comes back after a year
  is locked by a manifest nobody can change or retire (an archived repo cannot take a retire release).
  Recommendation to rule on: bridge = required, never `lockHome`.
- The repo is under a personal account (`amitverma-egov`). If the account or repo goes, old builds get 404:
  locks end and updates stop silently. Move it to the org first (GitHub redirects a transferred repo;
  UNVERIFIED) or accept it in writing.
- Two hops for a late phone: bridge build, then the current S3 build: 2 x 67 MB and the free-space rule twice.
- The publish script reads the destination from the APK (`UPDATE_RELEASE_REPO`, script:130-134). A bridge APK
  must carry BOTH keys or the GitHub script refuses it; an S3-only APK must be refused by the GitHub script.
  Bash tests for both.
- `ctl:508` turns the updater off when the repo is empty. Test: "URL set, repo empty: updater is on";
  "both set: URL wins"; "URL malformed (http, spaces, CRLF from a Windows `.env`): updater off, not GitHub".

### C6. UAT and PROD share a package name
- A PROD build that carries the UAT manifest URL (the tree's `.env` follows the last build; this happened on
  2026-12-08) is refused at every check and never updates. The refusal is not shown on the card (ctl:1104-1110),
  only in the side menu. A UAT build with the PROD URL reads "up to date" or is refused. Both are silent.
  The script must compare the APK's `UPDATE_MANIFEST_URL` with the channel it publishes to, and with the
  bucket for the APK's `ENV_NAME`. Bash test.
- A wrong URL in a shipped build is the irreversible mistake the brief names, but there is no gate for it. Add
  to the APK pre-build checks: the URL answers 200 with a manifest whose identity equals the APK's.
- One non-PROD bucket holds dev, QA and UAT channels: the publisher role for UAT must not write dev folders,
  or C1 applies inside non-PROD too.

### C7. Shared phones and logged-out phones
- Checks run only after login, from Home (`installer_card.dart:56`) and the sync tick; a required run needs a
  user id (ctl:676-678). So "required updates still reach a phone whose login has expired" (P1, Level 1) is
  true only while a user is inside the app. A phone at the login screen takes no update on any host. Q3 should
  say so, or the answer will be given on a wrong picture.
- The saved update, the refusal and the downloaded file belong to the phone, not the user. Nothing in the move
  changes that. The key is per build, so every user of a phone shares it: no per-user revocation.

### C8. Phones offline for days
- They miss a short-lived retire (B1). They resume a download days later: fine with a write-once key, IF the
  ETag and Content-Length are stable. Risks to probe (all UNVERIFIED): CloudFront compression on the APK path
  (would change ETag and drop Content-Length; turn it off for `apk/`), a multipart upload ETag, HEAD served
  from another edge than the chunks.
- A phone that downloaded half a file and then gets a key-rotated edge loses the partial file (kt:443).
- A saved offline card with `lockHome` keeps Home locked while offline: unchanged, but with the fail-closed
  rule (C2) it now also stays locked when online and the host is unreachable.

### C9. Saved-update key migration
- `usableSavedUpdate` drops a saved copy whose `repo` differs (dec:92) and `_restoreSaved` deletes it
  (ctl:558-560). In the normal path this is a no-op, because the saved manifest is the build just installed
  (dropped anyway at dec:95). It matters only for a hand-installed build: the card and an offline lock vanish
  until the next online check, and the downloaded file is deleted at start (ctl:584-586).
- Smallest change: keep the field name `repo` and store the manifest URL in it. No migration code, no new
  decoder. Tests: saved under the GitHub repo + build on the S3 URL = dropped; saved under URL A + build on
  URL B = dropped; same URL = restored.
- Do not key on the full URL if the path can move (channel rename): then every phone forgets once more.

### C10. Publish-side gaps
- "Write-once" is only the publisher's good manners: a role with `PutObject` on a versioned bucket can
  overwrite `apk/...` (a new version, another ETag: every running download restarts from zero). Enforce it in
  the bucket policy (deny a put on `apk/*` without `If-None-Match`; condition key support is UNVERIFIED) or
  with Object Lock. `aws s3 cp` may switch to multipart and may not offer the condition flag (UNVERIFIED);
  the script should use one `put-object`.
- The read-back runs from the publisher's edge (India), not from the edges Nigerian phones use. It proves the
  origin and the policy, not the caches. Add an invalidation of `manifest.json` to every publish and retire.
- `releases/<versionCode>.json` has no name for a retire. Use `releases/retire-<utc>.json`.
- "No expiry rule on `apk/`" must not stop a rule that aborts incomplete multipart uploads.
- The APK object needs an explicit `Content-Type` and `Cache-Control: immutable`; the manifest needs an
  explicit `Cache-Control` (s-maxage vs max-age), or CloudFront's default TTL (24 h, UNVERIFIED) applies.

### C11. Existing behaviour that needs a test before the move (not host-specific, but now load-bearing)
1. `versionCode: 0` through the real `fetchLatest` and `_apply`, for each state of section B (10 cases).
2. Retire while Android's confirm screen waits: document that it installs (B, row 8).
3. Retire, then a lower version than the card's: card and lock stuck until restart (B1). RED today by design.
4. Automatic restart after a retire: downloads again, does not install.
5. HEAD answers 403 with a body: Android deletes the partial file (E2), Dart truncates it.
6. Chunk answers 429 with `Retry-After`: today 4 chunks x 4 attempts x up to 4 runs = 64 GETs in about a
   minute per phone, per tap (cw:49-53, ctl:128-135).
7. Key header present on HEAD and on each chunk, in both engines, and absent for another host (C4).
8. Release build on the moto e13 (debug and release differed before on network code).

## D. Production scores (1 = not ready, 5 = ready)

| Area | Score | Why |
|---|---|---|
| Consistency | 3 | Publish order, write-once APK and compare-and-swap are right. Missing: enforcement of write-once, invalidation, the post-retire version rule |
| Availability | 2 | One region is fine. The fail-closed lock (C2) has no break-glass path, no DNS/certificate ownership, no drill |
| Rate limiting | 2 | "Count-only, decide later" is honest but has no numbers and no owner |
| Throttling (client) | 2 | Three right ideas, no values; the 64-request burst is not stated |
| Security | 2 | Good threat table. Key rotation impossible as written (C3), key leak by manifest (C4), identity skipped for low versions (C1), write log not specified |
| Observability | 2 | Read-back and logs listed. No uptake signal, no alarm thresholds, no runbook |

### Missing concrete items

**Consistency**
- Manifest `Cache-Control: public, max-age=0, s-maxage=60` (values to confirm in P-4); APK
  `max-age=31536000, immutable`; compression off on `apk/*`.
- Invalidation of `/<channel>/manifest.json` in publish and retire; the script waits for it.
- Bucket policy or Object Lock that makes `apk/*` truly write-once; a rule that aborts incomplete multipart
  uploads after 1 day.
- Script rule: new version code > highest `releases/*.json`, not > live manifest.
- Script validates the manifest it is about to write: JSON, integer `versionCode`, https `downloadUrl` on the
  channel's host, identity equal to `channel.json`.
- Stated halt time for a retire (B4) and stated manifest staleness bound (TTL + invalidation time).

**Availability**
- Named owner of the DNS zone and the certificate; a CNAME on an eGov zone so the CDN behind it can change;
  renewal alarms. The ACM certificate and the WAF for CloudFront live in us-east-1; whether the org allows
  that region is UNVERIFIED and belongs in Q9.
- Break-glass: a second named publisher, credentials tested monthly; "publish retire" as a 15-minute runbook,
  drilled on non-PROD.
- Gate for a lock release: read-back passed, hand-pass fallback tested on a device, a second publisher
  reachable, and (suggested) the same APK live as non-lock for 24 h first.
- What CloudFront serves when S3 errors (stale object or error) and for how long: UNVERIFIED, add to P-2.
- Decision on a channel whose campaign ended: leave a retire manifest for ever.

**Rate limiting**
- A first number to test against: per phone and release about 1 HEAD + 4 chunk GETs + retries; behind one NAT
  address with 500 phones that is several thousand requests in 5 minutes (the WAF window; UNVERIFIED).
  So any per-IP block below roughly 20,000 per 5 minutes is unsafe before measurement.
- Block answer = 429 with `Retry-After`, never 403; the manifest path exempt from any block.
- Owner and date for the count-mode review; a budget alarm in USD per day per distribution (suggest 3x the
  expected release-day cost) and a bytes-per-day alarm per channel.

**Throttling (client)**
- Values: tick jitter 0-120 s; chunk retry base 1 s, factor 2, cap 30 s, full jitter; honour `Retry-After` up
  to 120 s; no retry on 4xx except 408 and 429; keep `maxAutoResumes = 3`.
- A random start delay (0-30 min) for non-required background offers is NOT possible today, since downloads
  start only at a tap; say so, so nobody expects release-morning load to be spread by the client.
- Staged rollout stays the only real spread; Q6 should carry the 335 GB burst number.

**Security**
- Edge function accepts a key set; keys differ per distribution (better per channel); rule for removing a key.
- Header name not `Authorization`; key sent only to the manifest's host over https (C4).
- Identity checked before "up to date", or enforced by the script per channel (C1).
- CloudTrail data events for writes on both buckets (not on by default, UNVERIFIED) or the brief's "log of
  every write" does not exist; log bucket separate, no publisher access; the channel path in logs is a secret.
- Publisher role: put on its channel only; no delete, no version delete, no policy, lifecycle or versioning
  rights; session at most 1 hour.
- TLS policy of the distribution checked against the app's `minSdk` (not read in this round, UNVERIFIED).
- The signed manifest (Q5) is the only item that removes "bucket write = lock a state". With C1 and C2 open,
  I would move it from "deferred" to "before the first lock release on the new host".

**Observability**
- Uptake with no backend work: add the app's version code to the request (`User-Agent` or `X-App-Version`
  through `headersBuilder`, not a query string, so the cache key stays one). CloudFront logs then give
  phones per version per channel per day. Without this, item 4 in P10 stays UNVERIFIED for ever.
- Alarm thresholds (to tune after one release): 5xx rate > 1% for 5 min; 403 rate on `manifest.json` > 0
  for 5 min (a correct manifest never gives 403); 403 rate on `apk/*` > 5% for 15 min; zero manifest requests
  for 30 min in working hours (DNS or certificate gone).
- A synthetic check every 5 min from an African location: GET manifest, parse, HEAD the APK with the key,
  one ranged GET. This is the only signal that sees what phones see.
- Runbook pages: publish; retire; "locked phones cannot update"; key added; host unreachable; bridge repo
  touched by mistake. Each with who, command, expected read-back, time bound.
- Standard CloudFront logs arrive late (minutes to hours, UNVERIFIED); do not promise live numbers.

## Verdict
The direction (private bucket + CloudFront + own name + narrow role) holds. Not ready to approve:
C1 (identity skipped below the installed version), C2 (fail-closed lock with no break-glass), C3 (key cannot
rotate; bridge publishes it), C4 (key sent to any host) and B1/B2 (retire followed by a publish) each need a
ruling or a design line first. All are small in code; none needs new infrastructure.
