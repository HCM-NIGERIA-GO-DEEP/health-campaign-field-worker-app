# Council round 1 (Opus): private S3 hosting for in-app updates

Reviewer: Opus, independent member of a 3-model council. Date: 2026-12-19.
Branch read: smc-mc-base-push-apk-updates (HEAD 76ca7f635). Every code claim names
file:line from my own read. "UNVERIFIED" marks AWS or DIGIT behaviour nobody has
probed for this setup. "CODE-READ" marks a behaviour I found by reading code but did
not reproduce with a test.

## 0. Findings that change the question (read first)

1. **The threat model has a ceiling.** Anything a phone can fetch without a per-user
   login can be fetched by anyone who holds one APK: the `.env` sits in plain text in
   `assets/flutter_assets/.env` (the publish script reads it with `unzip`,
   `tools/github_publish.sh` `read_apk_identity`). APKs travel between field workers
   by WhatsApp/Xender. So "private" can mean one of two things, and the options
   split on it:
   - **P1 (no public discovery):** a stranger without an APK cannot list or fetch
     releases; a leaked link alone does not work. Holding any APK still gets you the
     newest one.
   - **P2 (per-user):** only a phone with a valid DIGIT login gets the newest APK.
   Amit has not said which. P2 costs a backend service or an MDMS change; P1 costs
   only infra. Question Q1 below.
2. **The facts pack is wrong about filestore auth.** `lib/utils/download_image.dart:12`
   calls `http.get(Uri.parse(imageUrl))` with **no login token** (plain `package:http`,
   no interceptor). So either `filestore/v1/files/id` is open without login on these
   deployments, or that signature download fails today. Either way "with the user's
   login" (facts.md section 4) does not hold. If it is open, an APK in filestore is
   only as private as its fileStoreId (the same as an unguessable S3 path).
3. **Three existing code behaviours break any option with expiring links** (details in
   section B):
   - **E1** `app_update_controller.dart:1081-1082`: when a tap re-checks the server and
     the answer is the same release, `_apply` returns without adopting the fresh
     manifest (only a card restored from the saved copy adopts it). The installer keeps
     the manifest from the first check of this process (`_show`, `:1125`), so its
     `downloadUrl` is whatever was signed then. Background checks are skipped while a
     card is shown (`:620-625`). Auto-resume (`:1004-1023`) also reuses it. A link
     that expired stays expired until the app process restarts.
   - **E2** both download engines ignore the HEAD status: Kotlin
     `BackgroundDownloadService.kt:415-421`, Dart `digit_downloader.dart:135-138`. A
     403 (expired link, GET-only signature) or a captive-portal page gives a wrong or
     missing Content-Length and ETag, so `canResume` is false and the partial file is
     **deleted** (`BackgroundDownloadService.kt:443`) before the GET fails. Expiry
     mid-download therefore throws away every byte already downloaded.
   - **E3** (CODE-READ) a chunk retry counts the same bytes twice: Kotlin
     `downloadChunk` keeps `position` from before the failed attempt (`:619-631`) while
     `fetchFrom` already added the bytes it wrote (`:670`); Dart has the same shape
     (`chunk_worker.dart:41-53`, `:78-79`). The inflated count is saved
     (`BackgroundDownloadService.kt:502-504`). A later resume starts the chunk past
     bytes never written; the file fails the checksum, is deleted, and the failure is
     not resumable. This is host-independent but gets worse on any host where links
     expire or connections are cut.
4. **One header builder for two hosts.** `digit_installer.dart:111` (manifest) and
   `:159` (download) use the same `config.headersBuilder`; Kotlin sends those headers
   on HEAD and GET (`BackgroundDownloadService.kt:649`, `:687`). If the manifest needs
   a DIGIT token and the APK is a presigned S3 URL, the token goes to S3: a leak to
   AWS access logs, and S3 refuses a request that carries both an `Authorization`
   header and a query signature (UNVERIFIED; documented S3 behaviour as I know it). A
   manifest that points `downloadUrl` at another host also receives every header.
   Headers must be per host.

## A. Solution options

Common to every option (call it the **base layout**):
- Separate buckets for UAT and PROD (UAT and PROD share a package name; a UAT
  publisher credential must not be able to write PROD). Inside each, one prefix per
  state: `<state>/manifest.json`, `<state>/apk/<versionCode>-<sha256>.apk`,
  `<state>/releases/index.json`.
- APK keys are **write-once** (content-addressed, never overwritten, never deleted by
  the publisher role). Only `manifest.json` and `index.json` change.
- Bucket versioning on, Block Public Access on (except option A1), server-side
  encryption, CloudTrail data events for PutObject/DeleteObject on the bucket.
- Publishing from CI (GitHub Actions with OIDC into an IAM role limited to one prefix)
  rather than a laptop key. Question Q4.

### A1. Public bucket, unguessable path
- **Manifest/APK:** plain GET of `https://<bucket>.s3.af-south-1.amazonaws.com/<random-256-bit>/<state>/manifest.json`;
  the random part lives in `.env` (replacing `UPDATE_RELEASE_REPO`).
- **Changes:** app: a URL instead of `owner/repo` in `installer_config.dart:6-28`;
  releases page rewritten or removed. Packages: none. Script: S3 upload instead of
  GitHub API. Infra: a bucket with a public-read policy on that prefix, no ListBucket.
- **Strongest objection:** the link is the whole secret. It is in every APK and in
  every saved update (`app_update_saved`), it is shared the moment one worker pastes
  it, and it cannot be rotated without moving objects and shipping a new build. No
  rate limiting, no logs worth reading. eGov's account probably has account-level
  Block Public Access on (UNVERIFIED), which forbids this.
- **Failure modes:** a missing key answers 403 to an anonymous caller (no ListBucket),
  so a deleted manifest no longer ends the Home lock (section B, row 3).
- **Cost:** S3 egress only (see A3 cost line; roughly 10-40% more than through
  CloudFront, UNVERIFIED prices).

### A2. Private bucket, bucket policy on a static header (Referer / User-Agent)
- **How:** S3 bucket policies can test `aws:Referer` / `aws:UserAgent`. The app sends
  `Referer: <secret>` through `headersBuilder`. HEAD and Range work (s3:GetObject
  covers HEAD).
- **Changes:** as A1 plus one header in `app_update_controller.dart:517-519`.
- **Strongest objection:** AWS counts a `Principal: *` policy conditioned on Referer as
  **public**, so Block Public Access blocks it (UNVERIFIED for this account; this is
  how I understand BPA's "non-public condition keys" list). AWS documents the Referer
  pattern as not a security control. Missing key = 403 again.
- **Cost:** as A1.

### A3. CloudFront + Origin Access Control + WAF rule on a static header (recommended for P1)
- **How:** bucket fully private; only the CloudFront distribution (OAC) may read it.
  A WAF web ACL on the distribution allows a request only when header
  `X-Hcm-Update-Key` (not `x-amz-*`) equals one of the current keys; everything else
  gets 403. A custom domain (`updates.<something>.digit.org`) with an ACM certificate.
  Cache policy: `manifest.json` and `index.json` TTL 0-30 s and error caching TTL 0;
  `apk/*` immutable, cached for a year.
- **Manifest/APK:** GET manifest with the header; HEAD + ranged GETs of the APK with
  the same header. The download engines already send `spec.headers` on HEAD and GET
  (`BackgroundDownloadService.kt:649`, `:687`; `chunk_worker.dart:58-60`;
  `digit_downloader.dart:134-135`), so **no package change is needed for it to work**.
- **Changes:** app: manifest URL from `.env`, header value from `.env`, a host check
  that `downloadUrl` is on the same host before sending the header, releases page
  rewritten to read `index.json` (or removed). Packages: none required (the E1-E3
  fixes are still advised). Script: `s3_publish.sh` (section D). Infra: bucket,
  distribution, OAC (**with s3:ListBucket**, so a missing key answers 404, not 403),
  WAF ACL, ACM cert, DNS.
- **Key rotation:** WAF accepts a set of keys; new builds carry the new key; the old
  key stays accepted until no build in the field uses it.
- **Strongest objection:** the key is in the APK (P1 only, not P2). Second: a WAF
  rate-based rule per IP is dangerous on Nigerian mobile networks, where many phones
  share one public IP behind carrier-grade NAT (UNVERIFIED for these carriers), so it
  must start in "count" mode, and geo-blocking must too (carrier IPs can geolocate
  outside Nigeria, UNVERIFIED).
- **Failure modes:** WAF misconfiguration = 403 for every phone (= "unreachable",
  updates silently stop, lock stays). CloudFront serving a stale manifest after a
  publish (bounded by the TTL plus invalidation). A behaviour/origin-path mistake by
  DevOps = 404 for every phone = every Home lock ends and every saved update is
  forgotten (fail open by design P4, `app_update_controller.dart:1099-1103`).
- **Cost (UNVERIFIED prices):** egress per state per release about 335 GB x
  ~US$0.11/GB (CloudFront Africa) = ~US$37, against ~US$52 straight from S3
  af-south-1 (~US$0.154/GB). 18 states: ~US$650-950 per full release wave, more with
  re-downloads. Checks: at most 6 per phone per hour (`tickCheckInterval`,
  `app_update_controller.dart:124`), about 300k requests per state per day: under
  US$1/day. WAF: ~US$5/month per ACL + US$1/rule + ~US$0.60 per million requests.
  Storage: a few GB, under US$1/month. Engineering: about 1-2 days app + script,
  DevOps setup time unknown.
- **Side benefit:** Nigerian phones reach a nearby edge (Lagos edge location,
  UNVERIFIED) instead of Cape Town.

### A4. Private bucket + presigned GET URLs issued by a DIGIT backend endpoint (P2)
- **How:** a new DIGIT service (or a route in an existing one) `GET/POST
  <BASE_URL>app-release/v1/_latest` checks the login, reads the manifest from S3 and
  returns it with `downloadUrl` replaced by a presigned GET URL.
- **Changes:** app: the manifest call must carry the DIGIT token (today
  `fetchLatest` is a header-only GET, `digit_installer.dart:109-117`); headers must be
  split per host (finding 4). Packages: E1 and E2 become **must-fix**: refresh the
  `downloadUrl` from every fresh manifest and before every resume; replace HEAD (a
  GET-signed URL refuses HEAD with 403, UNVERIFIED, AWS signs the method) by
  `GET Range: bytes=0-0` and read `Content-Range` for the size; treat "link expired"
  403 as "fetch a new link and resume", not permanent (`update_decisions.dart:159-167`).
  Backend: new service, Helm chart, IAM role for the pod, gateway route, and an
  ACCESSCONTROL action mapped to **every role on every tenant** (18 env files).
  Infra: private bucket, no CDN needed.
- **Strongest objection:** the most moving parts for the least-used feature, on the
  same gateway that sync uses, owned by a backend team that is not Amit. A link
  signed by a pod's temporary role credentials dies when those credentials expire,
  whatever expiry was asked for (UNVERIFIED for this cluster's role setup; with
  default ~1 h sessions a link can live only minutes if signed just before the SDK
  refreshes). A 67 MB download at 20-50 KB/s on EDGE/3G takes 25-55 minutes, so
  mid-download expiry is a normal case, not an edge case.
- **Failure modes:** role without the action = 403 = "unreachable", the update never
  shows for that role (this repo has seen it: a role that got only
  `/error-handler/handle-error`, CLAUDE.local.md 2026-12-10). Expired login = 401 =
  unreachable. Backend down = no updates (often exactly when a fix is needed).
- **Cost:** egress as A1 (S3 direct, ~US$52/state/release). Pod cost negligible.
  Engineering: 1-2 weeks across app, packages, backend, DevOps, plus testing on a
  release build.

### A5. CloudFront signed URLs (or signed cookies) issued by a DIGIT backend endpoint (P2)
- **How:** as A4, but the backend signs CloudFront URLs with a CloudFront key pair.
  The signature is not tied to the HTTP method, so HEAD works, Range works, and the
  expiry is chosen freely (not bound to a pod session). Cookies are awkward for
  `HttpURLConnection` and the Dart client; use signed URLs.
- **Changes:** as A4 minus the HEAD rewrite; E1 is still a must-fix (expiry exists).
  Infra: A3's distribution plus a key group; the private key lives in the backend.
- **Strongest objection:** the backend cost of A4 plus the infra cost of A3.
- **Cost:** A3 egress + A4 engineering.

### A6. DIGIT egov-filestore holds the APK
- **How:** upload the APK through filestore; the manifest carries the fileStoreId;
  the phone asks `filestore/v1/files/url` for a presigned link or streams through
  `files/id`.
- **Strongest objection:** facts.md section 4: no `apk` in the format allowlist,
  5 MB default upload cap, ONE fixed bucket shared with every tenant's files (images,
  signatures, documents), and `files/id` streams 67 MB through a Java pod 5,000 times.
  Plus finding 2: the read endpoint seems to need no login, so it is A1 with extra
  steps. Presigned links from filestore are GET-signed (HEAD problem of A4) with a
  24 h default expiry.
- **Verdict:** reject.

### A7. Proxy the APK through the DIGIT gateway
- **How:** a service streams S3 to the phone behind the login.
- **Strongest objection:** 335 GB per state per release through the gateway pods,
  ingress and NAT gateway (NAT processing is billed per GB, UNVERIFIED rate) at the
  same 08:00 peak as sync; Range support and long timeouts must be right in nginx,
  the gateway and the service; the backend's worst day becomes the updater's worst
  day.
- **Verdict:** reject.

### A8. Manifest from MDMS (login), APK from A3 (build-back option for P2-lite)
- **How:** the manifest becomes an MDMS v2 record per tenant (e.g. a new master
  `HCM.APP_RELEASE`), fetched with the user's login through the app's existing MDMS
  client; it carries the CloudFront header key. The APK comes from A3. The key is then
  delivered only to logged-in phones and rotates with an MDMS edit, not a new build.
- **Why it is interesting:** no new service; MDMS already has role mappings for every
  role; MDMS v2 records are audited and are deactivated rather than deleted, which
  fits "never delete a lock-on release".
- **Strongest objection:** publishing needs a DIGIT admin login in the publish
  pipeline; MDMS returns 200 with an empty list for "no record", so the app must map
  that to `notFound` itself; the installer's GET-only `fetchLatest` must take a
  pluggable source. Old builds cannot read it (migration as for every option). Whether
  any MDMS layer caches responses on these deployments is UNVERIFIED.
- **Cost:** A3 infra + about 3-5 days app/package work + an MDMS schema in 18 envs.

### A9. Other routes, considered and set aside
- **Managed Google Play private app:** needs Android Enterprise enrolment of every
  phone (MDM). Fleet MDM status is unknown (facts.md section 1). The right long-term
  answer if MDM ever arrives; not now.
- **Firebase App Distribution:** tester-oriented, needs a Google sign-in per tester;
  not built for 5,000 field phones.
- **Keep GitHub, private repo:** a token in the APK reads every release of every
  environment, and all phones share one 5,000/hour API limit (facts.md section 3).

## B. Edge cases

Columns: what the code does today, then under A3 (CloudFront + static header), A4
(presigned S3 via backend; A5 noted where it differs), and the fix or rule. "Lock" =
Home lock (`isHomeLocked`, `update_decisions.dart:249-254`).

| # | Edge case | Code today (file:line) | A3 | A4 / A5 | Fix / rule |
|---|---|---|---|---|---|
| 1 | HEAD on a GET-presigned URL | HEAD status never read: Kotlin `BackgroundDownloadService.kt:415-421`, Dart `digit_downloader.dart:135-138`. Missing Content-Length gives `totalBytes = -1` (Kotlin) / `0` (Dart). | Not an issue: CloudFront answers HEAD with the static header. | A4: 403 (UNVERIFIED, method is signed). Kotlin then plans one open-ended range (`DownloadModels.kt:31`, `BackgroundDownloadService.kt:647` `bytes=0-`), so a good network still finishes, BUT: no parallel chunks, the free-space rule is skipped (`StorageCheck.kt:19` returns 0 for `totalBytes <= 0`), and resume can never match (`file.length() == -1` is false, `:440`), so every interruption restarts from byte 0. Dart engine: `totalBytes 0` gives range (0,-1), `chunk_worker.dart:44` loop never runs, empty file, checksum mismatch, not resumable. A5: no issue. | Downloader: check the HEAD status before touching the snapshot; for presigned hosts replace HEAD with `GET Range: bytes=0-0` and read `Content-Range: bytes 0-0/<total>` plus ETag. Also use manifest `size` as a cross-check. Probe V1 first. |
| 2 | Link expires mid-download, or during an offline resume | 403 is permanent: `resumesByItself` (`update_decisions.dart:159-167`) retries only no-status, 5xx, 408, 429. Auto-resume reuses the old manifest (`app_update_controller.dart:1004-1023`). A tap re-checks but `_apply` keeps the old manifest on `same` (`:1081-1082`, finding E1). Kotlin redelivers the old start Intent after a process kill (`BackgroundDownloadService.kt:83`). A failed HEAD deletes the partial file (`:443`, finding E2). | No expiry (static key). Key rotation is the only "expiry": keep old keys accepted for months. | A4: expected on slow links (25-55 min downloads vs pod-credential lifetimes, UNVERIFIED). Today it ends as "file missing / denied", the partial file is lost, and every "Try again" fails the same way until the process restarts. A5: same, but the expiry is chosen freely (set hours). | E1: adopt the fresh manifest's `downloadUrl` on every `same` answer (taskId is versionCode+sha256, `digit_installer.dart:64`, so `adopt` at `:74-80` keeps the verified file). Re-fetch the manifest before every auto-resume. Map an expired-link 403 to "refresh link, then resume". E2: never discard a snapshot on a non-2xx HEAD. |
| 3 | Missing manifest: 404 vs 403, effect on the lock | 404 = `notFound` (`update_decisions.dart:54-55`) = card hidden, `UpdateIdle`, saved update forgotten, lock ends (`app_update_controller.dart:1099-1103`). 403 = `unreachable` = nothing changes (`:1079-1080`). | S3 answers 403 for a missing key unless the caller may list the bucket (UNVERIFIED for OAC; give the OAC role s3:ListBucket so it is 404). WAF refusal is also 403: correct, it must not unlock. | A4: the backend chooses: it must return 404 only for "no release", and 5xx/503 for "S3 unreachable". A5 as A3. | Rule: a 404 is an instruction ("nothing offered"), so only the publisher may cause it. Better: withdraw with an explicit manifest (e.g. `versionCode: 0` = up to date) and question whether 404 should keep ending the lock now that infra mistakes (wrong origin path) also produce 404 (Q8). |
| 4 | CDN serves a stale manifest after a publish or rollback | GitHub `/latest` lagged ~20 s; `check_live_is_newest` guards publishes (`tools/github_publish.sh:199-208`), "older" is ignored while a confirmed card shows (`app_update_controller.dart:1092-1094`). | Bounded by the manifest TTL (0-30 s) plus invalidation. Error caching must be 0 for the manifest, or a brief 404 at first publish is cached (default error TTL ~10 s, UNVERIFIED). | A4: none if the backend reads S3 each call (strong read-after-write, facts.md section 5, UNVERIFIED). | Manifest `Cache-Control: no-cache, max-age=0`; invalidate `/<state>/manifest.json` after each write; publish script polls through CloudFront with the header until the live sha256 matches (as `check_live_after`, `github_publish.sh:449-460`). |
| 5 | Publish order, overwriting the fixed manifest key, partial upload | GitHub: draft, APK, manifest, then make public (`github_publish.sh:421-447`). | S3 PUT is atomic: a partial upload is never visible (multipart objects appear only on completion). Order: APK (write-once key) -> HEAD it through CloudFront with the header and compare size -> manifest. A crash between the two leaves an orphan APK, which is harmless. Concurrent publishers can overwrite each other's manifest. | Same S3 rules. | Manifest write is a conditional PUT `If-Match: <ETag read during check_against_live>` (S3 conditional writes, UNVERIFIED in af-south-1), so the "compared with live" check is still true at write time and two publishers cannot race. CI concurrency group per state+env. |
| 6 | Rollback to an older release | App: `fetchLatest` says "up to date" when versionCode <= installed (`digit_installer.dart:127`); "older" is ignored while a confirmed card is shown (`app_update_controller.dart:1092`); Android refuses a downgrade (UNVERIFIED for this installer path; standard PackageInstaller behaviour). Script refuses a lower or equal versionCode (`github_publish.sh:178`). | Same: rollback is a roll FORWARD (rebuild the old code with a higher versionCode). Rewriting the manifest to the older APK reaches only phones still below it, and not phones showing a confirmed card. | Same. | Write it in the runbook: "rollback = new versionCode". Keep the script's lower/equal refusal. |
| 7 | Same versionCode republished | `manifestKey` = versionCode:sha256 (`update_decisions.dart:7-8`); same code with another sha = `replaced` (`:50-51`), card shows the new file. | Write-once keys include the sha, so the old file stays and the new key is new; no ETag change under a running download. | Same. | Keep the script refusal of equal versionCode; the app path stays for safety. |
| 8 | ETag changes mid-download | Snapshot keyed on size+ETag (`BackgroundDownloadService.kt:435-440`, `digit_downloader.dart:157-162`) is checked only at start. Ranged GETs send no `If-Range`/`If-Match` (`:646-649`, `chunk_worker.dart:58-60`), so a swap mid-run mixes two files; the checksum then fails and the file is deleted (`:547-564`), not resumable. | Cannot happen with write-once keys. | Same. | Write-once keys + IAM deny of PutObject on existing `apk/*` keys (or S3 Object Lock). Optional: send `If-Match: <etag>` on chunk GETs. |
| 9 | Expired login when the signer needs it | Checks run only after login (`installer_card.dart:56`, tick). Any non-200 except 404 = unreachable (`update_decisions.dart:57`). | Not affected (no login needed). A logged-out phone never checks anyway. | A4/A5/A8: 401 = unreachable = card unchanged; a locked phone keeps its lock from the saved copy and cannot download until the user logs in again. Sync needs the login too, and a required update syncs first, so this matches what the worker must do anyway. | Show "Log in again to update" for 401 instead of "Couldn't reach the update server". |
| 10 | Phone offline for days with a saved update | Saved copy restored only for the same `repo` (`update_decisions.dart:92`), any age. The card shows offline; a tap needs internet and re-checks (`app_update_controller.dart:718-723`). A card restored from the saved copy DOES adopt the fresh manifest on `same` (`:1082-1085`). | Fine: URL and header still valid (unless the key was retired: keep keys long). | Saved `downloadUrl` is long expired; harmless because the tap re-checks and adopts (saved path), but only for the saved path (E1). | `repo` becomes the manifest URL; after the migration build the saved copy from GitHub is dropped (correct). |
| 11 | Captive portal | Manifest: 200 with HTML = parse failure = unreachable (`digit_installer.dart:119-124`), safe. Download: HEAD answered by the portal (often 200 + small Content-Length or a 302 to an HTTP page) gives a new size, `canResume` false, **partial file deleted** (`BackgroundDownloadService.kt:443`); the GET then writes HTML, checksum fails, file deleted, not resumable. | Same as today (host-independent). | Same. | E2 fix (check HEAD status and Content-Type / compare with manifest `size` before discarding a snapshot). |
| 12 | Shared phone, different user | Saved update in SharedPreferences outlives logout (facts.md section 2); a required run continues only for the user who tapped (`app_update_controller.dart:676-679`). | Same: one release per app, not per user. | Per-user links: the saved link signed for user A is used by user B (bearer link). Audit attributes B's download to A. | Accept; audit by device, not user. |
| 13 | UAT and PROD share a package name | Manifest `baseUrl`/`tenantId` must equal the app's `.env` (`digit_installer.dart:129-135`); the APK's own `.env` is checked before install (facts.md section 2). | Separate buckets/distributions per env; the app check stays the real guard. | Same; the backend in UAT signs only UAT prefixes. | Separate UAT/PROD buckets and publisher roles. |
| 14 | 5,000 phones checking every 10 min | At most one tick check per 10 min (`app_update_controller.dart:594-603`), plus one per Home opening; background checks skipped while a card shows unless locked (`:620-625`). One in-flight fetch shared (`:635-640`). | ~8 req/s per state, ~150 req/s for 18 states at the very worst. Nothing for CloudFront. | ~8 req/s per state into one signer on `bauchi-central-prd` serving most states (facts.md section 4): small, but it is gateway + auth + service per call. | Add jitter to the tick (random 0-10 min first offset) so 08:00 logins do not align. |
| 15 | All phones download at 08:00 (burst) | 4 parallel chunks (`installer_config.dart` model `chunkCount = 4`), 1 MB minimum chunk. | 5,000 x (1 HEAD + 4 GET) = 25k requests, tiny vs the ~5,500 GET/s per prefix (UNVERIFIED); bandwidth limited by phones, not CloudFront. 335 GB per state. | Same S3 numbers + 5,000 signer calls in minutes. | Staged rollout (section C) mostly to limit blast radius, not load. |
| 16 | S3 503 SlowDown / 429 | 5xx and 429 resumable (`update_decisions.dart:163`); fixed delays 5/15/30 s, 3 restarts (`app_update_controller.dart:128`, `:970-980`); chunk retries 300/600/900 ms (`BackgroundDownloadService.kt:628-630`). No `Retry-After` read anywhere (grep: none in the three packages). No jitter. | CloudFront absorbs most; unlikely. | Possible on the signer under burst. | Full jitter on both retry layers; honour `Retry-After` on 429/503. |
| 17 | Region outage (af-south-1) | Manifest timeout/5xx = unreachable, card unchanged (`update_decisions.dart:57`). | Manifest unreachable unless cached; APK served from edge cache if warm. Locked phones stay locked (saved copy) and cannot download; the DIGIT backend is in the same region, so sync is down too. | Fully down (signer + bucket). | Accept; no cross-region replication for this. |
| 18 | Clock skew on device | Tick limiter tolerates a clock set back (`app_update_controller.dart:597-598`); stale-file cleanup too (`update_decisions.dart:458`). | No device-time dependency; only TLS certificate validity (a far-off clock fails TLS everywhere, GitHub included: handshake error, no status, resumable, then gives up after 3). | Link expiry is judged by the server clock (good); same TLS caveat. | Never put device time in a signature request; show "check the phone's date" on handshake errors (nice to have). |
| 19 | Old APKs in the field still on GitHub | They read `github.com/<repo>/releases/latest/download/manifest.json` (`installer_config.dart:27-28`). Making the repo private or deleting it = 404 = lock ends, saved update forgotten, card hidden: those phones never update again by themselves. | Bridge: one last GitHub release whose APK's `.env` points to the new host; keep the GitHub repo until adoption is near 100%, then remove. Adoption measurable from GitHub asset `download_count` or the version the app reports to the backend (UNVERIFIED that it reports one). | Same. | First ask which field builds have `UPDATE_RELEASE_REPO` set at all (Q6); if none, there is nothing to migrate. |
| 20 | "All releases" screen | Unauthenticated `api.github.com` call (`releases_page.dart:55-66`); a non-200 shows the raw body (`:63-66`). On any S3 option it breaks. | Read `<state>/releases/index.json` with the header. | Backend endpoint, or remove. | Remove from field builds unless a supervisor needs it (Q9); keep `index.json` for audit anyway. |
| 21 | Release history / audit | GitHub keeps releases and tags. | Versioning on the bucket keeps every manifest; `index.json` appended per publish (version, sha, required, lock, who, when); CloudTrail data events; CloudFront/WAF logs give download counts. | Backend logs per user. | Required in the script. |
| 22 | Deleting a lock-on release | Rule: never delete (required-update.md section 6.9 and P5): phones that confirmed it stay locked and their downloads fail as "file missing". | Publisher role has no DeleteObject on `apk/*`; bucket lifecycle must never expire an APK that the live manifest or a still-saved manifest names (keep >= 180 days or last N). | Same. | IAM deny + lifecycle rule scoped to versions older than N. |
| 23 | A manifest names a `downloadUrl` on another host | The same headers go to the manifest and to `downloadUrl` (`digit_installer.dart:111`, `:159`). | The static key would be sent to that host. | A DIGIT token would be sent to S3 (finding 4). | Per-host headers; refuse a `downloadUrl` whose host is not the manifest's host (or an allowlist). |
| 24 | Chunk retry double-counts bytes (E3) | CODE-READ, `BackgroundDownloadService.kt:619-631` + `:670`, `chunk_worker.dart:41-53` + `:78-79`, saved at `:502-504`. | Host-independent; more cut connections = more often. | Worse with expiring links. | Count bytes per attempt and roll back on failure, or keep `position` from the last confirmed byte; add a unit test that cuts a chunk mid-stream. |

## C. Consistency, availability, rate limiting, throttling

### C1. What each option guarantees

| Property | A3 CloudFront + header | A4 presigned via backend | A5 CF signed via backend | A8 MDMS manifest + A3 APK |
|---|---|---|---|---|
| Manifest freshness after publish | S3 is strongly consistent (UNVERIFIED, facts.md section 5); CloudFront adds up to the TTL (0-30 s) unless invalidated. Bounded staleness. | Read-through each call: fresh. | As A3 for the APK; manifest fresh. | MDMS DB-backed: fresh unless a cache layer exists (UNVERIFIED). |
| Atomic release switch | One PUT of `manifest.json`; the APK is visible before it. A phone sees old or new, never half. | Same. | Same. | One MDMS update; APK uploaded first. |
| Publish race safety | Needs conditional PUT (`If-Match`) or a CI lock. | Same. | Same. | MDMS update carries the record's audit; concurrent updates last-writer-wins unless the script re-reads (UNVERIFIED for MDMS v2). |
| Availability dependencies | CloudFront + WAF + S3 (one region). No DIGIT dependency. | DIGIT gateway, auth, new service, IAM role, S3. Sync and updates fail together. | All of A4 + CloudFront. | DIGIT MDMS + CloudFront + S3. |
| Blast radius of a config mistake | WAF wrong = every phone "unreachable" (safe, silent). Origin path wrong = 404 = every lock ends (P4). | Missing role action = that role never sees updates (silent). | As A4. | Empty MDMS answer must not be read as 404 by accident. |
| Who can download | Anyone with one APK (P1). | Any logged-in user (P2). | P2. | P2 for the key; the key then works for anyone it is shared with until rotated. |

### C2. What the app must add (any option)

1. **Jitter.** First tick check at a random 0-10 min offset after login; full jitter
   on the auto-resume delays (`app_update_controller.dart:972-973` uses fixed 5/15/30 s)
   and on chunk retries (`BackgroundDownloadService.kt:630`, `chunk_worker.dart:52`,
   linear 300 ms steps). Without jitter, 5,000 phones that lost the same cell tower
   come back in step.
2. **Honour `Retry-After`** on 429 and 503 (manifest and download). Today no code
   reads it.
3. **Link refresh (only for expiring links, A4/A5):** E1 fix, re-fetch before every
   auto-resume, and a 403 that says "expired" becomes resumable after a refresh. Cap
   refreshes per run so a permanently denied phone does not loop.
4. **Do not lose bytes on a bad HEAD** (E2) and **fix the double count** (E3): these
   help every option and the current GitHub hosting too.
5. **Staged rollout (optional, needs Q5):** manifest field `rolloutPercent` (0-100);
   the phone shows a normal update only when `hash(ANDROID_ID + versionCode) % 100 <
   rolloutPercent`. Required releases ignore it (a requirement is a decision for
   everyone). Old builds ignore the field and see 100%: acceptable, they are few after
   migration. An ANDROID_ID reader exists on some branches (CLAUDE.local.md
   2026-11-03); whether this branch has it is UNVERIFIED.
6. **Per-host headers + host check** (finding 4, row 23).
7. **401 wording** for login-bound options (row 9).

### C3. Server-side rate limiting

- **A3:** a WAF rate-based rule per IP, in COUNT mode first. Carrier-grade NAT can put
  hundreds of phones behind one IP (UNVERIFIED for MTN/Airtel/Glo/9mobile), so a
  blocking limit could stop a whole LGA. A realistic blocking limit is high (thousands
  per 5 min) and targets scrapers, not phones. Geo match on Nigeria also COUNT first.
- **A4/A5:** per-user token bucket on the signer (e.g. 10 calls/min/user, 429 with
  `Retry-After`); cache the issued link per (user, release) server-side for its
  lifetime minus a margin so repeated calls return the same link. Global concurrency
  limit on the signer so a burst cannot starve the gateway that sync uses.
- **S3 itself:** no per-client limits; 503 SlowDown only above ~5,500 GET/HEAD per
  second per prefix (UNVERIFIED), far above this load. One prefix per state spreads it
  further.

## D. Ranked recommendation and verifications

### D1. Ranking

1. **A3 (CloudFront + OAC + WAF static header), if Amit accepts P1.** It meets "nobody
   in public can just download the APK" (no listing, a bare link fails, a stranger has
   nothing), needs no backend team, keeps HEAD/Range/resume working with today's
   downloader unchanged, keeps 404 semantics (OAC with ListBucket), gives logs, a
   Nigerian edge and a rotation story. Phase it: infra + script + app config first,
   E1-E3 fixes next (they help GitHub hosting too).
2. **A8 (MDMS-delivered manifest + key, APK via A3), if Amit needs P2-lite.** Build it
   on top of A3 later: the CloudFront side does not change; only where the manifest
   and the key come from changes. Gives login-bound manifests and key rotation without
   new builds and without a new service.
3. **A5 (CloudFront signed URLs from a backend), if P2 is a hard requirement** (per
   user, revocable). Prefer it to A4: no HEAD problem, expiry not bound to pod
   credentials.
4. **A4 (presigned S3 via backend).** Only with E1, E2 and the HEAD rewrite done first;
   otherwise slow-link phones will fail permanently and lose their partial files.
5. A1 / A2: only if DevOps cannot create CloudFront; both likely blocked by Block
   Public Access. 6. A6 filestore and A7 gateway proxy: reject.

Weak points of my own pick, stated plainly: the key in the APK makes A3 a deterrent,
not access control; a WAF mistake silently stops all updates; and every lock depends
on DevOps never producing a 404 on the manifest path.

### D2. Verifications before building (each one small)

| # | Verification | Why | How |
|---|---|---|---|
| V1 | HEAD on a GET-presigned S3 URL in af-south-1: status, Content-Length, ETag, Accept-Ranges | Decides whether A4 needs the HEAD rewrite and what Kotlin does with it (row 1) | `aws s3 presign` then `curl -sI` and `curl -s -r 0-0 -D -` in a scratch bucket |
| V2 | Missing key through CloudFront OAC with and without s3:ListBucket: 403 or 404 | The lock ends only on 404 (row 3) | Scratch distribution, request a missing key |
| V3 | Kotlin engine against the real host on a release build (moto e13), with the header: 4 chunks, resume after airplane mode, resume after process kill | Debug vs release differed before (CLAUDE.local.md Known Traps) | Test APK pointing at a UAT bucket |
| V4 | Unit tests that reproduce E1, E2, E3 on today's code (RED first) | They are CODE-READ only | Controller test with a fake installer whose second manifest has a new URL; downloader test with a HEAD that answers 403; chunk cut mid-stream |
| V5 | Does `filestore/v1/files/id` answer without a login on a Nigeria UAT tenant? | Finding 2: a possible exposure of every stored file, independent of this design | One `curl` with a known fileStoreId, no token. Report to DevOps/security, not in the open |
| V6 | DevOps: Block Public Access state, who creates CloudFront/WAF/ACM/DNS, existing distributions, CloudTrail data events, budget owner, IRSA session length | Gates A1/A2/A3/A4 | Questions to DevOps |
| V7 | Price check for af-south-1 S3 egress, CloudFront Africa, WAF | Cost lines here are UNVERIFIED | AWS pricing pages / calculator |
| V8 | S3 conditional writes (`If-Match` on PutObject) in af-south-1 | Publish race safety (row 5) | One scratch PUT with a stale ETag: expect 412 |
| V9 | Field network: carrier NAT (many phones per IP), MDM/firewall allowlists for a new domain | WAF rate rule and reachability | Ask field ops; log client IPs from a pilot through CloudFront logs |

### D3. Questions for Amit

- **Q1.** P1 or P2: is "someone holding any older APK can fetch the newest one"
  acceptable? (The APK is useless without a DIGIT login, and its `.env` holds server
  URLs that the app sends on every request anyway.)
- **Q2.** What exactly must outsiders not get: APK, server URLs, release notes, the
  version history?
- **Q3.** Must a phone whose login expired still get a required update? (Today checks
  run only after login, so it already cannot.)
- **Q4.** Who publishes PROD: a person or CI? May a laptop hold an AWS key?
- **Q5.** Staged rollout wanted, or always 100%?
- **Q6.** Which builds in the field today have `UPDATE_RELEASE_REPO` set? If none,
  migration (row 19) disappears.
- **Q7.** One bucket per env with a prefix per state, or one bucket per tenant? (I
  suggest per env: the security boundary that matters is UAT vs PROD.)
- **Q8.** Keep "404 ends the lock" (P4) on S3, where a DevOps path mistake also gives
  404? Or withdraw only through an explicit manifest and treat 404 like "unreachable"?
- **Q9.** Is the "All releases" screen needed in field builds?

### D4. Build-back summary (hard parts first)

1. Hard part: privacy without a per-user login is impossible (finding 1). So pick the
   privacy level first (Q1), then the option falls out: P1 -> A3, P2 -> A8 or A5.
2. Hard part: expiring links meet a downloader built for permanent links (E1, E2,
   row 2). Either avoid expiry (A3, A8) or fix the downloader first (A4, A5).
3. Hard part: the lock reads 404 as an order. On S3, 404 must come only from the
   publisher (OAC ListBucket, write-once APKs, no deletes, explicit withdrawal).
4. Hard part: old builds point at GitHub. One bridge release, then retire GitHub.
5. Put back together: A3 now (P1), with E1-E3 fixed for everyone, a write-once S3
   layout, a conditional-PUT publish script from CI, and a clean path to A8 if Amit
   later wants the manifest behind the login.
