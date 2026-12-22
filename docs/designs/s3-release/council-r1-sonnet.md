# Council round 1 - Sonnet reviewer: private hosting of the in-app update

Date: 2026-12-19. Scope: manifest + ~67 MB APK, 4,000-5,000 phones per state, AWS af-south-1.
Rule used: a claim is "VERIFIED" only if I read the code line; anything about AWS, GitHub or the DIGIT
backend that I did not read in a document or probe is marked UNVERIFIED.

## 0. New code facts (read in this session; facts.md did not have them)

These change the ranking, so they come first. File:line are on branch smc-mc-base-push-apk-updates.

| # | Fact | Where | Why it matters for S3 |
|---|---|---|---|
| F1 | The downloader sends `HEAD url` first and **never looks at the HEAD status code**. It reads Content-Length, ETag, Accept-Ranges from whatever came back. | Dart `digit_downloader.dart:135-138`; Kotlin `BackgroundDownloadService.kt:415-421` | A presigned URL signed for GET answers HEAD with 403 (UNVERIFIED, see section D probe 1). The two engines then behave differently: Dart plans `ByteRange(0,-1)` (`chunk_planner.dart:17-19`) and its worker loop `while (position <= range.end)` (`chunk_worker.dart:44`) never runs, so an empty file is "completed" and fails as ChecksumMismatch (`digit_downloader.dart:270-286`). Kotlin loops with `|| range.endInclusive < 0` (`BackgroundDownloadService.kt:622`) and sends an open-ended `Range: bytes=0-`, so it may work by accident, with the free-space check and progress bar blind (UNVERIFIED: `StorageCheck.neededBytes` not read). Android uses Kotlin when `systemManaged` (the app default, `installer_config.dart:22`, `digit_downloader.dart:64`). Same code, two behaviours: must be fixed, not relied on. |
| F2 | A confirmed card **does not adopt a fresh manifest** when the server answer is "same release". Only a card restored from the saved copy (`_fromSaved`) adopts it. | `app_update_controller.dart:1081-1090` (`if (!_fromSaved) return;`) | If the manifest carries a presigned `downloadUrl`, the URL on a long-lived card keeps ageing. Every later tap re-fetches, sees `same`, and still downloads the OLD url. `_autoResume` and `_download` also use the installer's old manifest (`:1004-1024`, `digit_installer.dart:142-167`). |
| F3 | 403 and 404 on a ranged GET are permanent: no auto-resume. Only no-status, 5xx, 408, 429 resume. The status is read back from the error TEXT. | `update_decisions.dart:159-174`; thrown at `chunk_worker.dart:63-67` and `BackgroundDownloadService.kt:654-657` | An expired signed URL (403) kills a required update and the user can only tap again, which will use the same old URL (F2). |
| F4 | No `If-Match`/`If-Range` on chunk GETs. The ETag is compared only at HEAD time (resume check). | `digit_downloader.dart:157-162`; `BackgroundDownloadService.kt:434-440`; GET at `chunk_worker.dart:57-67` | If the object behind a URL is replaced while 4 chunks run or between resume attempts, chunks come from two files; the end-of-download sha256 check fails and that failure is permanent (not in `resumesByItself`). |
| F5 | The Dart chunk worker accepts a 200 to a ranged request and writes the **whole body** from its own offset; it never stops at `range.end`. | `chunk_worker.dart:63-100` | Any hop that ignores `Range` (an API gateway proxy, some captive portals) corrupts the file instead of failing. Kills the "proxy through the gateway" option unless Range is proven. |
| F6 | A release's identity is `versionCode:sha256`. Flags (`requiredBelowVersionCode`, `lockHome`, notes) are NOT in the key. | `update_decisions.dart:7-8`, `:42-52` | With GitHub, editing a manifest in place is awkward. With S3 it is one `aws s3 cp`. An in-place flag change is `same` and is ignored by running apps until restart (F2). Rule needed: a flag change is a new release, or the key must include a manifest revision. |
| F7 | The whole feature, the menu item and the saved update are keyed on a GitHub `owner/repo` string. `githubToken` is a compile-time const `''`. | `installer_config.dart:6-28`; `update_decisions.dart:92`; `app_update_controller.dart:508-516,1146`; `authenticated.dart:653`; `releases_page.dart:22-28` | Moving host = a new config key (not `UPDATE_RELEASE_REPO`), a new "source id" in the saved copy, and a decision for the "All releases" screen. Any secret must come from `.env` (bundled in the APK) - there is no other place today. |
| F8 | Decision mapping: only HTTP 404 on the manifest is `notFound` (hides card, ends Home lock, forgets saved copy). 403, 5xx, timeout, parse error = `unreachable` (state kept). | `update_decisions.dart:54-57`; `app_update_controller.dart:1099-1103` | S3 answers a missing key with 403 unless the caller may list the bucket (UNVERIFIED). A missing/deleted manifest would then NOT lift a lock. Must be designed on purpose (section B row 3). |
| F9 | One `headersBuilder` feeds the manifest GET, the HEAD and every chunk GET, in both engines. It is rebuilt per request. | `digit_installer.dart:111,159`; `installer_config.dart:45-47`; `chunk_worker.dart:58`; `BackgroundDownloadService.kt:649,687` | A static or token header needs ZERO downloader changes. But the same `Authorization` header sent to a presigned S3 URL is rejected by S3 ("only one auth mechanism", UNVERIFIED) and some redirect paths may forward it. |
| F10 | Retry policy is short and has no jitter or Retry-After: chunk retries 300 ms x attempt, 3 times (`installer_config.dart:20`, `chunk_worker.dart:52`, `BackgroundDownloadService.kt:630`); whole-download restarts 5/15/30 s, 3 without progress (`app_update_controller.dart:124-135`). Response headers are discarded by both engines. | as listed | A 2-minute S3/CDN problem exhausts every phone's retries in about 1.5 minutes; then each user must tap by hand: a herd. |
| F11 | Checks: Home open, auto-sync tick at most once per 10 min, "Check for updates" always asks; a confirmed card suppresses background checks. `_lastTickCheck` is set BEFORE the request, so failures are throttled to 10 min too. | `app_update_controller.dart:124,594-604,620-626` | Load is small: 5,000 phones / 600 s = about 8 requests per second per state worst case. |
| F12 | Order of work is already APK first, manifest last, and the live manifest is compared before publishing. | `tools/github_publish.sh:154-194,435-437` | Keep the order. GitHub's draft->public flip is atomic and has no S3 equivalent; S3 needs its own guards (section B rows 8-10). |

One question that may remove the whole migration problem: **has any APK that contains the updater reached a
field phone, or only the test repo?** `a449df882`, `76d7b33f4`, `c3f18f0e1`, `76ca7f635` are committed but not pushed
(memory index; facts.md section 2). If no PROD phone has an updater yet, there is no "old APK pointing at GitHub"
problem at all. UNVERIFIED - ask Amit.

---

## A. Solution options

Common ground. Two failure domains exist and should not be mixed:
**control plane** = `manifest.json` (tiny, read every 10 min, also the only lever that lifts a lock), and
**data plane** = the 67 MB APK. "Private" (Amit's words: nobody in public can just download the APK) is about the
data plane. The manifest holds version numbers, the file's sha256, the signing-cert fingerprint, baseUrl/tenantId and
release notes. baseUrl is a public domain already (`<state>-hcm.digit.org`, facts.md section 4). I propose, subject to
Amit's answer to "what must outsiders not get", that the manifest may be readable by anyone and only the APK is gated.
Every option below is judged with and without that split.

Also common to all options (they fix F1-F4, F6, F10 and are cheap): immutable content-addressed APK keys
`<env>/<state>/apk/<versionCode>-<sha256>.apk` (never overwritten, never deleted), manifest key
`<env>/<state>/manifest.json` (the only mutable object), and a downloader that probes with
`GET Range: bytes=0-0` (reads `Content-Range` total + ETag) instead of HEAD, plus `If-Match: <etag>` on chunk GETs.

### A1. Public bucket, unguessable path

- Phone: manifest at `https://<bucket>.s3.af-south-1.amazonaws.com/<random-prefix>/manifest.json`; `downloadUrl` in it points into the same prefix. No headers.
- Changes: app: new env key for the base URL (F7); script: `aws s3 cp` instead of the GitHub calls; infra: bucket with public-read on the prefix only (Block Public Access must be relaxed - an AWS Organizations SCP may forbid it, UNVERIFIED), no listing.
- Strongest objection: the prefix is a bearer secret inside every APK's `.env`. Anyone who unzips one APK (or sniffs one phone) can read all releases of that state forever, and rotating it means shipping an APK to everyone. It is "privacy by obscurity", and it fails the first time a build is shared on WhatsApp. It also fails in an audit: "public bucket" is a finding by itself.
- Failure modes: leaked prefix = permanent exposure; accidental ListBucket grant exposes everything; S3 404/403 behaviour is controllable (public read + list off gives 403 for missing keys: F8 problem).
- Cost: S3 egress from af-south-1, about 335 GB per state-release at a rate in the range of 0.15 USD/GB (UNVERIFIED) = roughly 50 USD per state-release.

### A2. Private bucket + presigned URLs issued by a DIGIT-side signer (new endpoint)

- Phone: asks the signer (with the user's DIGIT token) for a short-lived GET URL for `<versionCode>-<sha>.apk`; manifest either also public (control plane) or signed.
- Changes: backend: a new service/Lambda that validates the DIGIT token (`user/_details`), checks the role, signs with its IAM role and returns the URL; MDMS role-action entries so every role may call it (see the 2026-12-10 lesson: role CDD-08DEC had exactly one action and `project/check/bandwidth` answered 401; a new endpoint is invisible to any role not whitelisted), also in the 18 environments; app: download needs a "resolve URL" step before every download start AND every automatic restart (F2, F3), HEAD must go (F1), 401/403 from the signer must be distinguished from 403 from S3; infra: IAM role, KMS if SSE-KMS, rate limits.
- Strongest objection: it puts a new always-on dependency (and a new auth surface) on the one path a *required* update needs. Token expired or role not whitelisted = no update = Home stays locked. A required-update system whose gate needs a valid login contradicts "a logged-out or expired phone still gets the update" (open question in facts.md section 1).
- Failure modes: expiry mid-download (F3); URL signed with temporary role credentials dies when the session ends whatever `Expires` says (facts.md section 5, UNVERIFIED); URL signed for the wrong host form (global vs regional `s3.af-south-1`) fails with SignatureDoesNotMatch; clock skew is NOT a device problem here (the server checks, the phone only forwards) - but skew between signer pod and S3 is; presigned URL appears in logs (ApiLogger prints bodies of Dio calls, `lessons 2026-10-07`) and in the saved copy `app_update_saved` if the URL is part of the manifest (F2).
- Cost: S3 egress as A1; signer: pennies; engineering: the largest of all options.

### A3. egov-filestore holds the APK

- Phone: `GET filestore/v1/files/url?fileStoreIds=..` or `files/id` with the user token (the app already calls `files/id` for a signature image, `lib/utils/download_image.dart:33`).
- Changes: DevOps: allowlist `apk`/`application/vnd.android.package-archive` (not in the list today), raise `max-file-size` far above the 5 MB upstream default and the ingress body limit (global effect on all uploads, 18 environments), one tenant+module per file; publish: upload through the gateway with a user token and a role; the manifest still needs a discoverable place: a new `fileStoreId` per release means the manifest cannot be at a fixed address, so something (MDMS record?) must point at the latest id.
- Strongest objection: wrong tool. `files/id` streams the bytes through a Java service pod and the gateway (67 MB x thousands: memory, timeouts, and F5: Range support unproven); `files/url` gives a 24 h presigned URL (F3 again) from the shared bucket that also holds citizens' files. Raising upload limits and adding `apk` weakens a shared service for every module.
- Failure modes: pod OOM under burst; filestore outage = no update (and it is the same service the whole app uses, so it is not an independent lever); tenant/role checks on download UNVERIFIED (filestore may only check the id).
- Cost: S3 egress as A1 plus pod CPU/memory; engineering: medium, but the DevOps change is risky and shared.

### A4. CloudFront + signed URLs (or signed cookies) in front of a private bucket

- Phone: a signer (as A2) returns a CloudFront signed URL (custom policy, not bound to HTTP method, not bound to a host form); manifest may be public via the same distribution.
- Changes: infra: distribution, OAC to bucket, key group (private key held by the signer), cache behaviours; app/backend: as A2 minus the HEAD problem (CloudFront signed URLs are not method-bound, facts.md section 5, UNVERIFIED for HEAD+Range together); signed COOKIES are browser-shaped and add nothing for a native HTTP client - rule them out.
- Strongest objection: still needs the signer and its dependence on a login (A2), plus a key pair to rotate. It buys caching and a stable edge, not privacy beyond A2.
- Failure modes: signer key leak = forge URLs for any path until the key group is rotated; stale cached manifest (B row 4); Africa edge coverage for Nigeria UNVERIFIED (DevOps / CloudFront location list).
- Cost: CloudFront egress to Africa is lower than S3 egress from af-south-1 (UNVERIFIED), WAF optional, plus A2's engineering.

### A5. CloudFront + OAC + a shared secret header checked at the edge (CloudFront Function or WAF), manifest open or gated

- Phone: sends header `X-Update-Key: <value>` from `headersBuilder` (F9: both engines already send it on HEAD and on every GET). The distribution checks it at the viewer-request (CloudFront Function, ~free) or with a WAF byte-match rule; bucket is private, reachable only by the distribution through OAC.
- Changes: app: base URL + key from `.env` (F7) - no downloader change for privacy itself; script: S3 upload + invalidation; infra: bucket, distribution, one function. Dual-key rotation: the check accepts a CURRENT and a PREVIOUS value.
- Strongest objection: same weakness as A1 in a different place - the key sits in the APK `.env` (readable with `unzip`), and one shared secret per environment. It stops a casual public downloader and any crawler; it does not stop someone who holds an APK. It is gating, not authentication, and cannot say WHO downloaded.
- Failure modes: a misconfigured rule (wrong header name, a rotation done in the wrong order) makes every phone answer 403: if the manifest is behind the same rule, the fleet cannot even read the "lock off" release. Therefore keep the manifest outside the gate (control plane / data plane split). WAF rate rules keyed on IP are dangerous here: Nigerian mobile networks put thousands of phones behind shared addresses (UNVERIFIED but widely true); use a high DoS-only threshold.
- Cost: CloudFront egress + a few USD per month for WAF if used (UNVERIFIED rates); the Function is nearly free.

### A6. Static header check on the S3 bucket policy itself (no CloudFront)

- Bucket policy `Condition: StringEquals aws:Referer` or a request-header trick. `aws:Referer` is spoofable by definition and is documented as not a real control. Reject; listed for completeness. Same as A5 without caching, with S3 egress prices and no function layer.

### A7. Proxy through the DIGIT gateway (Zuul / ingress) to S3

- Phone: `GET <BASE_URL>/update/apk` with its token; the gateway authenticates and streams from S3.
- Strongest objection: 335 GB per state-release through pods that were sized for JSON (timeouts, memory, ingress buffering), and F5: a hop that does not forward `Range` makes the Dart worker write the full body four times. A burst at 08:00 would degrade the whole HCM backend for field work, which is a worse failure than a slow download.
- Reject unless a probe proves Range, streaming and timeouts end to end, and even then the blast radius (the backend that field work depends on) is wrong.

### A8. Phone signs its own S3 requests with temporary AWS credentials (STS/Cognito identity)

- Needs SigV4 on the phone (new Dart + Kotlin code in the downloader), temporary credentials issued by something, and has hard dependence on the phone clock (RequestTimeTooSkewed beyond about 15 minutes - field clocks are known to be wrong, `CLAUDE.local.md` 2026-10-02 stock card case). Reject.

### A9. Variations worth keeping in the council's mind

- **A5 now, A2/A4 later** behind the same URL layout (content-addressed keys): the phone code that is needed for A2 (resolve URL before download, no HEAD, If-Match) is also good for A5. The first release can ship the header and leave the resolve step as a no-op.
- **Manifest in MDMS** (a new master, effective-dated, audited) with the APK on S3/CloudFront: gives release history and an audit trail for free and replaces the "All releases" GitHub call (F7), but couples the lock lever to MDMS availability and to login (the app reads MDMS after login; facts section 2: "checks run only AFTER login" already). Worth a separate thread, not in the first build.
- **Keep GitHub as manifest host, S3 only for the APK** (downloadUrl is already an absolute URL, so this needs no app change): the manifest stays public on GitHub and still exposes the APK URL: only useful with a gated APK URL (A5). It keeps the proven publish and lock lever, and is the lowest-risk first step. Strongest objection: GitHub's repo stays public (history of every release visible) and GitHub remains in the update's critical path.

---

## B. Edge cases: what the current code does, and what each option changes

Option short names: **A1** public unguessable path, **A2** private + signer presigned, **A3** filestore, **A4** CloudFront signed URL,
**A5** CloudFront + OAC + header gate, **A7** gateway proxy. "Now" = the code as it is on this branch.

| # | Case | What the code does now (file:line) | Effect per option | What must be added |
|---|---|---|---|---|
| 1 | HEAD on a GET-presigned URL | HEAD status ignored; engines differ (F1). Dart: empty or short file, then ChecksumMismatch, permanent (`digit_downloader.dart:135-138,270-286`). Kotlin: open-ended GET may work, free-space check and progress degrade (`BackgroundDownloadService.kt:415-421,622`). | A2, A3 (presigned) break or degrade. A1, A4 (not method-bound), A5, A7 fine. | Replace HEAD by `GET Range: bytes=0-0`, read `Content-Range` total and ETag, in BOTH engines (one change, same rule for every option). Add: a non-2xx probe is a failure with its status in the text. |
| 2 | Link expires mid-download / during an offline resume | 403 is permanent (`update_decisions.dart:159-174`). Chunk GETs reuse the URL fixed at start (`digit_installer.dart:156-167`, `chunk_worker.dart:60`). A request already accepted by S3 keeps streaming past expiry (S3 checks signature time at request start; UNVERIFIED), but every chunk retry and every resume after expiry gets 403. | A2, A3, A4 break; A1, A5 have no expiry; A7 depends on token expiry. | A "resolve URL" hook run before each download start and each auto-resume; one automatic re-resolve + retry on 403 before calling it permanent; expiry at least 24 h, never shorter than the longest realistic download (67 MB over a poor link). Never compute expiry from the device clock. |
| 3 | Missing manifest: 404 vs 403, and the Home lock | Only 404 = `notFound` = hides card, forgets saved copy, ends the lock; 403 = `unreachable` = keeps everything, lock stays (`update_decisions.dart:54-57`; `app_update_controller.dart:1099-1103`). | S3 returns 403 for a missing key if the caller cannot list (UNVERIFIED). Behind A5 with OAC: the same unless the OAC role gets `s3:ListBucket` (then 404). A1/A2/A4/A5 all inherit this. | Decide on purpose. Recommended: manifest present always; "lift the lock" = publish a newer manifest (F6), NEVER delete the manifest. Grant ListBucket to the reader so missing = 404 (so a bad key path is distinguishable), and set a CloudFront custom error response so 403/404 are not swapped by accident. Add a script check: after publish, `GET manifest` through the public path must be 200 and match. |
| 4 | CDN caches a stale manifest after publish or rollback | GitHub's own "latest" lagged about 20 s (script `check_live_is_newest`, `github_publish.sh:196-207`); a stale answer can drop a requirement (required-update.md row "Both of GitHub's answers are stale"). The app treats "older while card shown" as lag (`app_update_controller.dart:1092-1094`). | S3 alone is strongly consistent for overwrite (UNVERIFIED for af-south-1: AWS announced 2020, global). CloudFront is the staleness source: default TTL is 24 h. A1 (no CDN) has none; A4/A5 have it. | Manifest object `Cache-Control: no-cache` (or max-age 30-60 s), CloudFront behaviour with min TTL 0 for `manifest.json`, invalidation `/…/manifest.json` after each publish, and a post-publish poll through the public host until sha matches (copy `check_live_after`, `github_publish.sh:449-460`). Error-caching TTL low (default is 10 s). APK keys are immutable so they can have a 1-year TTL. |
| 5 | Publish order, overwriting a fixed manifest key, partial upload | GitHub: draft, APK, manifest, flip (`github_publish.sh:421-445`); a failure deletes the draft: phones never see half a release. | S3 has no draft. Single PUT is atomic per object (S3 commits an object only when complete). Two-object release is NOT atomic. A5/A4 add an invalidation lag. Two publishers can race (read live, then write). | Order: (1) PUT APK with `If-None-Match: *` and `--checksum-algorithm SHA256`, (2) GET it back through the PUBLIC path with the key and compare sha256 and `apksigner` identity, (3) only then PUT the manifest with `If-Match: <previous ETag>` (conditional writes: UNVERIFIED in af-south-1 and with the CLI used), (4) poll, (5) invalidate. Bucket versioning ON (one-click recover), lifecycle `AbortIncompleteMultipartUpload`. |
| 6 | Rollback to an older release | Lower versionCode that is still above the installed build: with a confirmed card shown the answer is `older` and is ignored (`app_update_controller.dart:1092-1094`); after a restart the saved copy is replaced (`:1098`). Below the installed build: `upToDate`, card and lock vanish. Android never installs a lower versionCode (install refused: `digit_installer.dart:507`). | All options: manifest rollback does not recall a card already shown in a running app, and cannot downgrade installed phones. | Rule: rollback = roll FORWARD with a new, higher versionCode built from the old code. Keep the bad release's APK in the bucket (phones may hold it saved). Optionally add `manifestRevision` to the key (F6) so an in-place re-issue is seen. |
| 7 | Same versionCode republished | Different sha256 = `replaced`, shown again (`update_decisions.dart:48-52`, message at `:362`). Task id includes sha so no file mix (`digit_installer.dart:64`). | Content-addressed keys make this safe: the second file has a different key. Fixed key per versionCode (`app-<code>.apk`) would be overwritten in place: F4 (mixed chunks) plus CDN stale. | Forbid fixed per-version keys. Script already stops on equal versionCode (`github_publish.sh:178`); keep it. |
| 8 | ETag changes mid-download | ETag only read at HEAD/resume (F4). Replaced object under the same URL: chunks mix, end sha check fails, permanent. | A1/A2/A5 with immutable keys: cannot happen. Mutable key (or CRR/failover to a replica that returns another ETag, UNVERIFIED): restart from zero, or mixed chunks. | `If-Match: <etag>` on chunk GETs: S3 and CloudFront answer 412, which should mean "restart cleanly", not "permanent". Never overwrite an APK key. |
| 9 | Signer needs a login token that has expired | Checks run only after login (`facts.md` section 2). Token is not available to `DigitInstallerConfig` today (`headersBuilder` null unless `githubToken`, `app_update_controller.dart:517-519`). | A2/A3/A4/A7: a phone whose session expired, or a phone that cannot log in because its (old) app is rejected by a newer server, can never fetch the fix. A1/A5: no login needed. | If a login-gated option is chosen: keep manifest outside the gate; allow the APK step with a still-valid refresh path; document that required updates on a phone that cannot log in are impossible. |
| 10 | Phone offline for days with a saved update | Saved copy restored offline, lock applies before any network (`app_update_controller.dart:546-572`). A tap needs a connection (`:718-722`). Saved manifest holds the URL (`update_decisions.dart:75`). | A1/A5: fine. A2/A3/A4: the saved URL is dead; first tap re-fetches the manifest, and only because the card is `_fromSaved` does it adopt the fresh one (`:1081-1090`). A confirmed in-session card keeps the dead URL (F2). | Resolve the URL at download time, never store a signed URL in the saved copy; change `_apply` `same` branch to always adopt the fresh manifest (tiny change, helps every option). |
| 11 | Captive portal | Manifest: 200 HTML = parse failure = `unreachable` (`digit_installer.dart:119-124`). APK: HEAD/GET both answered 200 HTML: Dart worker accepts 200 (F5), small file, sha mismatch, permanent. | Same for all options; HTTPS to a CDN host makes a portal's TLS interception fail instead (a connection error, resumable). A1 over plain HTTP would be worse: do not allow http. | Content-Type/size sanity before write: reject a probe whose `Content-Range` total is not the manifest `size` (manifest already has `size?`). |
| 12 | Shared phone, different user | Saved update and refusal are global in SharedPreferences; a required run is tied to the starting user (`app_update_controller.dart:661-679`). | A2/A3/A7: user B's role may be missing from MDMS role-actions: 401 on B, fine on A. A1/A4/A5: user-independent. | If signer: per-user rate limit and role whitelist on EVERY role (lesson 2026-12-10). |
| 13 | UAT and PROD share a package name | Identity checks: manifest baseUrl/tenantId vs `.env` (`digit_installer.dart:129-135`) and the APK's own `.env` after download (`:581-593`). | S3 adds a second guard if each environment has its own prefix AND its own credential: a UAT build then cannot even read the PROD manifest. One shared header key across envs removes that guard. | Prefix per env (`prod/`, `uat/`), key per env, and the script keeps its identity comparison against the LIVE manifest. Publisher IAM limited to its env prefix. |
| 14 | 5,000 phones check every 10 min (steady load) | About 8 requests per second per state (F11); skipped while a confirmed card is shown. 15 s timeout (`installer_config.dart:25`). | All options: trivial for S3 (about 5,500 GET per second per prefix, UNVERIFIED) and CloudFront. A2/A7: the signer sees this only if the manifest is gated. WAF per-IP limit would hit NAT'd phones. | Keep manifest outside any per-user limiter. `Cache-Control: max-age=30` absorbs bursts. No change to the 10-min tick needed. |
| 15 | All phones download at 08:00 (burst) | 4 parallel chunks per phone (`installer_config.dart:18`); 20,000 connections; retries 3 x short (F10). | S3 direct: about 335 GB over hours is about 1 Gbit/s - not a bandwidth problem; the real limit is the phones' mobile links. CloudFront: handles it. A7 (gateway) and A2/A3 (signer): the tier in front breaks first. | Staged rollout (section C), jitter, raise retry depth for 503, never stage a required release by IP. |
| 16 | S3 503 SlowDown / 500 / 429 | 5xx, 408, 429 resume (`update_decisions.dart:163`) but only 3 restarts without progress, 5/15/30 s; chunk retries 3 x 0.3 s; Retry-After never read (F10). | S3 SlowDown is per prefix per second and will not occur at this volume (UNVERIFIED); a CDN or WAF 429/503 might. After about 1.5 min every phone gives up. A required update then has no automatic way back. | Exponential backoff with full jitter (cap minutes, not 30 s), honour Retry-After (needs headers surfaced by both engines), keep waiting for connectivity (already done, `:985-991`), and let a required-update phone retry for hours not seconds. |
| 17 | Region outage (af-south-1) | No fallback in code. A required release + lock: the fleet is locked and cannot download (nothing in code lifts a lock when the APK is unreachable but the manifest answers). | S3 is single-region unless replicated. CloudFront origin failover (GET/HEAD, 5xx and 403/404 codes configurable) to an eu-west-1 replica covers reads. Replica lag means the failover origin can serve an OLDER manifest (consistency traded for availability): in the app that is `older`, or, for a phone with no card, `newer` than installed = it would offer the older release. The ETag of a replicated object may differ (UNVERIFIED) = resume from zero on the workers' data. | Decide whether a regional outage is in scope. If yes: replica + origin group, manifest is the last object replicated and verified by the script, and a lock-on release is only issued when both origins serve it. Add an escape: after N hours of failed download of a required release, allow Home (design decision needed; today there is none). |
| 18 | Clock skew on the device | Not used for expiry or security in the updater; `_now` only throttles ticks and handles a clock set back (`app_update_controller.dart:597-600`). TLS validation already depends on the device clock. | A8 (phone-signed SigV4) fails beyond about 15 min of skew. Server-signed URLs (A2/A4) are checked against the SERVER's clock, so the phone can only mis-judge expiry if the app compares times: it must not. | Do not add device-time expiry logic. |
| 19 | Old APKs in the field still point at GitHub | `UPDATE_RELEASE_REPO` is baked into each APK's `.env` (`installer_config.dart:6-18`). Old APKs can only read GitHub's manifest and have no header support (token const `''`). `usableSavedUpdate` drops a saved copy whose repo differs (`update_decisions.dart:92`). | A phone can be moved to S3 ONLY by an APK delivered through the GitHub path (a "bridge" release): its `downloadUrl` may point anywhere (absolute URL) but must be fetchable WITHOUT headers by the old code. So the bridge APK is effectively public (A1-style URL or a long-lived presigned URL, which cannot outlive 7 days on IAM-user keys, UNVERIFIED). GitHub must stay up until the fleet moved; making the repo private strands every unmigrated phone as 404 = `notFound` (card hidden, no error). | If no PROD phone has an updater yet (open question above): no migration at all. Else: bridge release on GitHub with the APK hosted openly but unlisted, track adoption (Firebase app version, UNVERIFIED), keep GitHub 90 days after the last old phone, then remove. |
| 20 | "All releases" screen | Calls `api.github.com/repos/<repo>/releases` unauthenticated, 60/hour/IP, error shown as raw text (`releases_page.dart:22-33`); shown only when the GitHub repo is configured (`authenticated.dart:653`). | Not available on S3: no listing for the phone. Field workers behind shared IPs hit the 60/hour limit today (UNVERIFIED but plausible). | Drop the screen on S3, or serve a small `history.json` written by the script (read-modify-write: another race, row 5). Recommend drop: it is a developer view, not a field one; keep Releases list for the publisher in the script. |
| 21 | Release history / audit | GitHub keeps every release, who published, when, with the asset. | S3: bucket versioning keeps manifest history; CloudTrail data events (paid) for who; APK keys immutable. No built-in "who approved". | Script writes a `releases/<versionCode>.json` audit object (who, when, git sha, flags) with `If-None-Match: *`; CloudTrail for the bucket; deny `s3:DeleteObject` and `s3:PutObject` overwrite on `apk/*` in the publisher role; object lock (governance) optional. |
| 22 | Deleting a lock-on release | GitHub: phones that confirmed it stay locked, and their next download fails as file missing (`required-update.md`, section on deleting). A 404 manifest lifts the lock (`update_decisions.dart:54-57`). | S3: deleting the MANIFEST gives 403 or 404 depending on ListBucket (row 3); deleting the APK key makes every saved/confirmed phone fail the download as permanent 403/404 while the lock stays. | Deny delete on `apk/*` in the publisher's policy; the lever to lift a lock is a newer manifest with `lockHome` false or a build number above the requirement (F6). |
| 23 | Shared header key leaked | N/A today (no key). | A1: prefix leaked. A5: key leaked. Impact: anyone can download every release of that env. | Two-slot key check at the edge (CURRENT and PREVIOUS), rotate per release or per quarter by shipping the next key inside the next APK; plan an emergency rotation (new APK needed for all phones, so the bridge delay row 19 applies again). |
| 24 | Wrong bucket host form | Not applicable today. | Global `bucket.s3.amazonaws.com` answers 307 for a bucket outside us-east-1 for some time after creation, and a dotted bucket name breaks the wildcard TLS certificate; presigned URLs must be signed for the regional host (UNVERIFIED, standard S3 behaviour). | Bucket name with no dots, always the regional endpoint or a custom CloudFront domain; test with the real engines on a release build (CLAUDE.local.md: debug and release differ on network code). |
| 25 | Free-space check when probe fails | Uses `Content-Length` from HEAD (`BackgroundDownloadService.kt:445`); with total unknown the check is skipped or wrong (UNVERIFIED: `StorageCheck.neededBytes` not read). | Any option where the probe misbehaves. | Probe failure = failure; do not continue with unknown size. |

---

## C. Consistency, availability, rate limiting, throttling

### C1. Consistency: what each layer promises, and what the app must tolerate

| Layer | Promise | Where it breaks | What the app/script must do |
|---|---|---|---|
| S3 single object | Strong read-after-write for new objects and overwrites, atomic per object (facts.md section 5; UNVERIFIED in af-south-1 but AWS says it applies to all regions) | A release is TWO objects; there is no transaction across them | APK first, verify through the public path, manifest last (row 5). The phone must treat "manifest reachable, APK not yet" as impossible by order, not by hope. |
| CloudFront | Serves cached copies until TTL or invalidation; 10 s default cache of error answers | Stale manifest after a publish (row 4) | `no-cache` on the manifest, invalidate, poll, immutable APK keys with long TTL. |
| Replica bucket (only if failover is chosen) | Asynchronous, minutes of lag; ETag may differ (UNVERIFIED) | Failover can serve an older manifest, or a manifest whose APK has not arrived | Script waits until the replica holds both objects before it flips the manifest; app already ignores `older` while a card is shown (`app_update_controller.dart:1092-1094`) but NOT when no card is shown (decision `newer`, `update_decisions.dart:44-46`): an older release is offered. Accept it, or add "never offer lower than the highest versionCode this phone has seen" (small, safe: store the max). |
| Two publishers | None | Read-live then write is a race | Conditional PUT on the manifest (`If-Match`, UNVERIFIED), or a lock object; script already stops on equal/lower live versionCode (`github_publish.sh:178`), keep. |
| The phone | Monotonic only by luck | Manifest regressions (rollback, stale CDN), same-key flag edits (F6) | Add `manifestRevision` to the release key, or declare "flags never change without a new versionCode". Track the highest seen versionCode. |

### C2. Availability: the dependency chain of a REQUIRED update with Home lock

The required update is the one place where an availability problem becomes a work stoppage for 5,000 field
workers: lock on + download impossible = Home greyed out, no escape in code (row 17). So rank options by how many
independent things must be up for the phone to get out of the lock:

| Option | Must be up to leave the lock | Independent of login/backend? |
|---|---|---|
| A1 | S3 (bucket or CDN) | yes |
| A5 (manifest open, APK behind header) | CloudFront, S3, the edge function and its key; manifest path is NOT behind the function | yes |
| A5 with manifest also gated | the same plus a correct key on every phone: a misconfigured rotation locks the fleet and removes the lever to unlock it | yes, but single point of failure |
| A2, A4 | signer + DIGIT gateway + a valid session + MDMS role-action for the role + CloudFront/S3 | NO |
| A3 | filestore pod + gateway + session + shared bucket | NO |
| A7 | gateway pods under a 335 GB burst | NO |

Design rules that follow:
1. Never put the manifest behind anything that can fail separately from the object store.
2. A lock-on release is issued only after the script proved the APK downloads end to end through the public path with the phone's real headers (a "smoke download" with sha256 and `apksigner`), and after a canary phone installed it.
3. A retry story for hours, not seconds, when the release is required (row 16), plus a documented operator lever: publish a higher versionCode with `lockHome` false.
4. Decide whether a bounded "grace" is acceptable: after X hours of failed download, unlock Home. Product decision for Amit (it weakens the lock). Today there is none.
5. Region outage: say explicitly if it is in or out of scope. af-south-1 is the only region the DIGIT stack uses today (facts.md section 4), so the field app already stops during an af-south-1 outage; a replica for an update bucket protects almost nothing because the backend the updated app talks to is in the same region. This argues AGAINST paying for CRR + failover in round 1 (UNVERIFIED: whether DIGIT has any cross-region DR).

### C3. Rate limiting and throttling: where each limit sits

| Layer | Limit | Notes |
|---|---|---|
| S3 | about 3,500 PUT and 5,500 GET/HEAD per second per prefix; 503 SlowDown above (UNVERIFIED) | 20,000 chunk requests per 5,000-phone release is far below. Not the binding limit. |
| CloudFront | quotas per distribution (requests/second, bandwidth) are large by default (UNVERIFIED); `ErrorCachingMinTTL` damps an origin storm | Use it for the 5,000-phone burst. |
| WAF | rate-based rule, aggregate by IP or custom key | Per-IP is wrong for mobile carriers that share addresses (UNVERIFIED). Use a DoS-only high threshold, or aggregate on a custom header (a device id header): weak (spoofable) but stops a retry loop. |
| Signer (A2/A4) | token bucket per user id, for example 5 sign requests per minute, burst 10; per device id as the second key; 429 with `Retry-After` | The signer must never be on the manifest path. Do not rate-limit by IP. |
| App: manifest check | tick at most once per 10 min (`app_update_controller.dart:124`) | Add failure backoff: after a failed check, double up to 1 h with +/-20 % jitter. Today a failed check is retried at the next tick (F11). |
| App: download restarts | 5/15/30 s, 3 times (`:131-135`) | Replace by exponential with full jitter, longer tail for a required release (for example up to 15 min, for hours), reset on progress. Honour `Retry-After`: surface response headers from both engines (they discard them today, F10). |
| App: first-byte herd at a publish | all phones check within 10 min of a publish; only phones that open Home trigger | Add `rolloutPercent` (0-100, default 100) to the manifest and a stable per-device bucket: `sha256(deviceId + versionCode) mod 100 < percent`. Required releases are ramped by the publisher over hours (1, 10, 50, 100). The publisher can pause a ramp by lowering the percent (phones that already saw the offer keep it). Device id source: the app already reads ANDROID_ID (`DeviceIdService`, lesson 2026-11-27). UNVERIFIED that it is readable from the installer layer. |
| Mobile data of the worker | A restart from zero costs 67 MB | Resume on ETag-stable immutable keys; add `If-Match` so a changed object is a clean restart, not a corrupt file. Do not use a replica that returns another ETag for the same bytes. |

Throttling honestly stated: S3 and CloudFront will not be the bottleneck; the bottleneck is the field network and the
phone's patience. What the app needs is jitter, a longer retry tail for required releases, and a ramp.

---

## D. Ranked recommendation and minimum verification before building

### D1. Ranking

1. **Two-plane design on CloudFront + OAC over a private bucket (A5), with the manifest outside the gate.**
   - Manifest: `manifest.json`, short cache, open (or at most behind a trivial check that cannot fail the fleet).
   - APK: immutable `apk/<versionCode>-<sha256>.apk`, header gate at the edge, bucket private through OAC.
   - Why first: it is the only option where every field fact holds: HEAD, Range, ETag, no expiry, no login, no new backend, and the existing `headersBuilder` already sends the header on every request in both engines (F9). It keeps the lock lever alive when the gate breaks.
   - What it does NOT do: authenticate a person. The key lives in the APK, so anyone holding an APK can fetch releases. If Amit's rule is only "the public cannot just download", this is enough; if it is "a leaked APK must not expose future releases" it is not (then option 3).
   - App work that is required whatever the option (small, testable, and it also hardens GitHub): probe by `GET Range 0-0` in both engines; `If-Match` on chunk GETs with 412 = clean restart; the `same` branch adopts the fresh manifest; a "resolve URL" seam before each download start and restart (a no-op here); a new `UPDATE_*` source key and saved-copy source id (F7); backoff with jitter and a longer tail for required releases; drop or replace the "All releases" screen; forbid `http`.
   - Script work: replace the GitHub calls; order APK, verify through the public path, manifest last, poll, invalidate (rows 4-5); conditional writes; audit object; scoped IAM role through SSO or CI OIDC, never a long-lived key in `tools/secrets.env`.
2. **Interim, nearly free: keep the manifest on GitHub, host only the APK on CloudFront with the header gate.** `downloadUrl` is an absolute URL (F9, F12), so this needs one header from `.env` and a new APK; GitHub stays the proven publish and lock lever. Weakness: GitHub still lists every release, and phones depend on both hosts. Use as step one if Amit wants something shipped fast; it is also the bridge for old APKs (row 19) only if the bridge APK can be fetched without the header, which it cannot, so the bridge APK itself stays on GitHub.
3. **Add identity later (A4: CloudFront signed URL minted by a small signer) only if the threat model demands per-user control or revocation.** Cost: login dependency on the update path (row 9), MDMS role-actions for every role in every env (lesson 2026-12-10), a rate-limited service, an expiry design (rows 1-2, 10). Build it behind the "resolve URL" seam from item 1 so nothing is thrown away.
4. A1 (public bucket, unguessable path) is A5 minus the edge function; cheaper by an afternoon, and no stronger. Prefer A5 because the bucket stays genuinely private (no public-bucket finding), rotation does not change URLs, and the edge can log and rate-limit. Accept A1 only if DevOps cannot create CloudFront.
5. Reject: A3 (shared service, size/format changes, streams through pods), A6 (`aws:Referer` is not a control), A7 (gateway proxy, F5), A8 (phone-signed SigV4 vs unreliable clocks).

### D2. Questions that change the answer (ask Amit)

1. Is the target "the public cannot download" (header gate is enough) or "a leaked APK must not expose later releases" (needs identity, option 3)?
2. Must a logged-out or expired-login phone receive a required update? (decides login-gated vs not)
3. Has any APK containing the updater been installed on a real PROD phone? (decides whether the bridge/migration problem exists at all)
4. May the manifest be public (version, sha, cert fingerprint, notes, baseUrl, tenant)? Are release notes sensitive?
5. Who publishes PROD, a person on a laptop or CI? (decides the credential model: SSO/OIDC role, not a stored key)
6. Staged rollout wanted for required releases?
7. Is a bounded "grace" unlock acceptable after hours of failed download of a required release?
8. Is the "All releases" screen used by field staff or only by the team?
9. One bucket per tenant, or one per environment with a prefix per state? Recommendation: one bucket per environment (PROD, non-PROD), prefix per state, publisher role limited to its prefix. Per tenant adds IAM and distributions and buys little unless a state demands data separation.

### D3. DevOps questions

1. May we create a bucket, a CloudFront distribution (with OAC, one function) and an IAM role in the PROD account? Is there an Organizations SCP against public buckets or against CloudFront? Who owns the IaC repo (Nigeria-DevOps)?
2. Is af-south-1 the only region in use, any existing cross-region replication or DR policy?
3. Does CloudFront have an edge in Lagos or only Johannesburg/Cape Town, and what is the egress price to Nigeria vs S3 af-south-1 egress?
4. Can the role that CloudFront uses (OAC) be granted `s3:ListBucket` so a missing key is 404 and not 403?
5. Is there an existing WAF web ACL we can attach to, and what does it cost?
6. CloudTrail data events for this bucket: allowed and who reads them?
7. Do the field phones' operators or an MDM block unknown hosts such as `*.cloudfront.net` (Amit: "not sure")? Use a custom domain under `digit.org` if allowed.
8. Can the DIGIT team host a signer (only needed for option 3) and add a role-action for every role?

### D4. Minimum verifications before building (each is a short probe or a document read)

Probes, on a throwaway bucket + distribution in af-south-1, using the real engines on a RELEASE build of a test APK:

1. **HEAD on a GET-presigned URL**: `curl -I` the URL; record status and Content-Length; then run the Dart engine and the Kotlin engine against it and record the outcome (F1: UNVERIFIED claim that they diverge).
2. **Missing key**: status and body for a missing `manifest.json` (a) through CloudFront with OAC without ListBucket, (b) with ListBucket, (c) direct S3 anonymous. Confirms row 3.
3. **Range and ETag through CloudFront**: `Range: bytes=0-0` and `bytes=a-b` give 206 with a stable `ETag` and correct `Content-Range` from two edges and after a cache miss; `If-Match` with a wrong ETag returns 412.
4. **Header gate**: CloudFront Function accepting CURRENT and PREVIOUS key, answering 403 otherwise; confirm it is not applied to `manifest.json`; measure added latency.
5. **Authorization + presigned**: whether an `Authorization` header on a presigned S3 URL is rejected (only matters if option 3 or a redirecting signer is ever built); and whether the Kotlin `HttpURLConnection` or Dart client forwards custom headers across a 302 to another host.
6. **Cache behaviour of the manifest**: publish v1, v2, then roll back; time to see each from a phone-like client; effect of `Cache-Control: no-cache` and of an invalidation; error caching TTL after a 404 becomes 200.
7. **Conditional writes** (`If-None-Match: *` for new objects, `If-Match` for the manifest) with the CLI/SDK the script will use, in af-south-1.
8. **Engine behaviour on failure statuses**: a 403, a 404, a 503 with `Retry-After`, a 412 and a mid-stream cut, in both engines: record which become permanent and how long they take to give up (F3, F10).
9. **Throughput and cost estimate**: one phone, mobile data, 67 MB through CloudFront from Nigeria: time and bytes (including one resume); extrapolate 5,000 phones; get the actual egress price lines for af-south-1 and CloudFront (the 0.15 USD/GB figure above is UNVERIFIED).
10. **Free-space check with an unknown total** (`StorageCheck.neededBytes`, not read in this round): confirm what it does when the probe returns no length.

Document reads: S3 conditional writes and consistency model pages; CloudFront OAC and custom error responses; CloudFront origin failover (only if C2 rule 5 is overturned); WAF rate-based rule aggregation keys; af-south-1 pricing and CloudFront Africa pricing; egov-filestore config (only to close option A3).

Repo probes (no AWS needed): `StorageCheck.neededBytes` for total <= 0; whether any shipped APK includes `digit_installer` (git log on the PROD branches, `git log --all -S"UPDATE_RELEASE_REPO"`); where the DIGIT gateway whitelists endpoints per role (only for option 3).

### D5. What I could not verify in this round

All AWS facts (pricing, quotas, 404/403 behaviour, conditional writes, CloudFront edge locations), GitHub's access-policy specifics beyond facts.md, the DIGIT gateway and filestore internals, and whether the Kotlin engine's free-space check handles an unknown length. They are marked UNVERIFIED where used.
