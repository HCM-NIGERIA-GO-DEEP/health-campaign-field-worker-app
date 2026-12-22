# Fact pack: moving in-app update hosting from GitHub Releases to AWS S3

Author of the question: Amit (app developer, HCM field worker app, Nigeria campaigns).
Date: 2026-12-19. Every fact below has a source; "UNVERIFIED" marks things taken
from general knowledge that nobody has checked for this setup yet.

## 1. What the question is

Today the Android app updates itself from a GitHub Release. Amit's test repo
(`amitverma-egov/hcm-update-test`) is PUBLIC: anyone can list releases, download every
APK and read the manifest. Amit wants the APK to be private ("nobody in public should be
able to just download the APK") and asked whether GitHub can take 4,000-5,000 field
workers downloading. He now leans to an S3 bucket in eGov's existing AWS infra and wants
a production-ready plan covering consistency, availability, rate limiting and throttling.

Amit's answers so far:
- Reason to move: releases are on a public repo; a private place would help.
- AWS: existing eGov infra.
- "Private" = nobody in public can just download the APK.
- One bucket per tenant? "probably, not sure" (open).
- Field phone network restrictions (MDM/firewall)? "not sure" (open).
- Still unanswered: what exactly must outsiders not get (APK, server URLs, history);
  must a logged-out / expired-login phone still get a required update; who publishes
  PROD (person or CI) and may their laptop hold AWS credentials; staged rollout wanted?

## 2. How the updater works today (code facts, branch smc-mc-base-push-apk-updates)

App: `apps/health_campaign_field_worker_app/lib/installer/`. Packages:
`packages/digit_installer` (manifest, verify, install) and `packages/digit_downloader`
(chunked resumable download, Dart engine + Android foreground service in Kotlin).

Hosting coupling (the only GitHub-specific code):
- `installer_config.dart`: `.env` key `UPDATE_RELEASE_REPO` = GitHub `owner/repo`; empty or
  malformed turns updates OFF. Manifest URL =
  `https://github.com/<repo>/releases/latest/download/manifest.json` (GitHub redirects
  "latest" to the newest non-draft, non-prerelease release). `githubToken` const is ''.
- `releases_page.dart`: "All releases" screen calls `https://api.github.com/repos/<repo>/releases`
  unauthenticated (GitHub: 60 requests/hour per IP).
- `tools/github_publish.sh` (519 lines, with a bash test suite): reads identity from the
  BUILT APK (package, versionCode, signing cert, bundled .env BASE_URL/TENANT_ID/
  UPDATE_RELEASE_REPO); compares with the LIVE manifest (stops on lower/equal version,
  other server/tenant/package/key); asks "required?" (requiredBelowVersionCode) and
  "lock Home?" (lockHome; a live lock is never carried silently, unattended runs stop if
  a lock is live); checks the tag is free; publishes as a DRAFT release -> APK -> manifest
  -> makes the draft public, deleting the draft on any failure so phones never see a
  half-published release; `check_live_is_newest` guards against GitHub's /latest lagging
  a publish (seen ~20 s lag on 2026-12-08).
- Saved update in SharedPreferences `app_update_saved` = {repo, manifest}; restored only
  when `saved.repo == current repo` (`update_decisions.dart:92`).

Host-neutral parts (do not depend on GitHub):
- `UpdateManifest` JSON: version, versionCode, downloadUrl (absolute), sha256,
  signingCertSha256?, size?, releaseNotes?, mandatory, requiredBelowVersionCode?,
  lockHome (true only for JSON true), baseUrl?, tenantId?.
- `DigitInstaller.fetchLatest`: one GET of manifestUrl with optional `headersBuilder`
  headers, 15 s timeout; non-200 -> NetworkFailure(status); bad JSON -> parse failure
  (a captive portal's HTML lands here); versionCode <= installed -> up to date; manifest
  baseUrl/tenantId != the app's own .env -> IdentityMismatch (refused).
- Before install: sha256 of file, APK signing cert, APK package name, APK's own bundled
  .env server/tenant are all checked (the APK, not the manifest, is trusted for identity).
- Decision mapping (`update_decisions.dart`): 200+newer -> newer/replaced/older/same;
  up to date -> upToDate; **404 -> notFound (hides card, ends Home lock via UpdateIdle,
  forgets saved update)**; IdentityMismatch -> refused; anything else (403, 5xx,
  timeout, parse error) -> unreachable (keeps current state).
- "older" while a confirmed card is shown is ignored ("GitHub's latest can lag a publish").

Download engine (`digit_downloader`, Dart `digit_downloader.dart` + Kotlin
`BackgroundDownloadService.kt`):
- Sends `HEAD url` first (reads Content-Length, ETag, Accept-Ranges), then parallel
  ranged `GET` chunks (`Range: bytes=a-b`), headers fixed at start of the download.
- Resume snapshot keyed on ETag + size; changes restart from zero.
- Only 200/206 accepted; failures carry text "Unexpected status NNN for ranged request".
- Auto-resume (`resumesByItself`): retries when no status, 5xx, 408, 429, or transfer
  ended early; **403 and 404 are permanent** (no retry). 3 restarts without progress
  (5/15/30 s), waits for connectivity.
- Free-space rule: 2 APK copies + 100 MB checked before any byte.

When checks run (`app_update_controller.dart`): only AFTER login - when Home opens
(installer card) and on the auto-sync tick, at most once per 10 min
(`tickCheckInterval`); "Check for updates" in the side menu (checkNow) always asks;
while Home is locked and no run is active a background check always asks.

Required update + Home lock (committed 76d7b33f4, c3f18f0e1, 76ca7f635, not pushed;
design `docs/designs/required-update.md`):
- `requiredBelowVersionCode` makes the update required for older builds: the app syncs
  the logged-in user's records first, covers the app, installs in one tap, no Cancel.
- `lockHome: true` greys Home tiles except Sync, the update card and the side menu until
  updated. The lock ends only through a manifest that no longer requires it, a 404, or
  up-to-date. Rule: never delete a lock-on release (it would 404 and drop the lock).
- Known open item: a record that can never sync blocks a required update.

Other app facts:
- APK size ~67 MB (release builds, Dec 2026). One build per state + environment; UAT and
  PROD share a package name; the APK's bundled `.env` names its server.
- Offline-first app; logout clears only secure storage; phones are shared between users.
- Device clocks are unreliable in the field (past bug: stock card froze when the clock was
  set back) - never trust device time for anything security- or expiry-related.
- Debug vs release builds behaved differently before on network/date code: verify on a
  release build.

## 3. GitHub facts (docs.github.com, fetched 2026-12-19)

- Releases: "Each file included in a release must be under 2 GiB." "There is no limit on
  the total size of a release, nor bandwidth usage."
- REST API: unauthenticated 60 requests/hour per IP; token 5,000 requests/hour per user,
  shared across all that user's tokens.
- Private repo assets: `GET /repos/{o}/{r}/releases/assets/{id}` with
  `Accept: application/octet-stream` + token; API "will either redirect ... or stream".
- Acceptable Use Policy section 9: GitHub may "throttle your file hosting" for usage
  "significantly excessive in relation to other users".
- A private repo needs a token in the APK: anyone holding the APK can extract it and read
  every release (PROD included); 4,000-5,000 phones would share one 5,000/hour limit.

## 4. eGov infra facts (local Nigeria-DevOps repo, commit 7e191a995, 2026-10-07)

- One central PROD deployment (`bauchi-central-prd`) hosts most Nigerian states (schemas
  ba oy ko na ab pl bo ke so od ad kd jg kb ch go chad zf), each on its own domain
  `<state>-hcm.digit.org`, AWS region `af-south-1` (Cape Town). `kebbi-azm` and
  `chad-prod` are standalone deployments. 18 environment files in total.
- DIGIT file service (`egov-filestore`) exists in every deployment: S3-backed
  (`minio-enabled: false`), ONE fixed bucket (`is-bucket-fixed: true`), a format allowlist
  (jpg, png, pdf, docx, xlsx, csv, zip, geojson ... **no apk**), upstream default
  `spring.servlet.multipart.max-file-size=5MB` (Nigeria override value not checked),
  presigned link expiry default 86400 s (24 h). The app already calls
  `<BASE_URL>filestore/v1/files/id?tenantId=..&fileStoreId=..` for a signature image
  (`lib/utils/download_image.dart:33`). CORRECTION (round 1, code-checked): that call is a
  plain `http.get` with NO login token (`download_image.dart:12`).
- Who can create buckets/IAM/CloudFront in that account: unknown (DevOps team).

## 5. General AWS knowledge (UNVERIFIED for this setup)

- S3 gives strong read-after-write consistency for new objects and overwrites (since 2020).
- S3 scales to ~5,500 GET/HEAD per second per key prefix; above that it answers 503 SlowDown.
- A missing key returns 404 only if the caller may list the bucket; otherwise 403.
- A presigned S3 URL is signed for one HTTP method: a GET-signed URL used with HEAD is
  expected to fail with 403. Max expiry 7 days with long-term IAM keys; with temporary
  role credentials (e.g. a pod's IAM role) the URL stops working when that session ends,
  whatever expiry was asked for.
- CloudFront signed URLs/cookies are not method-bound, support Range, cache at the edge;
  cached objects can be stale until TTL or an invalidation.
- af-south-1 is an opt-in region; data transfer out costs more than in us-east-1.
- One release to 5,000 phones = about 5,000 x 67 MB = 335 GB per state per release
  (more with retries/restarts).
