# Goldfish brainstorm, round 1: moving update hosting from GitHub to private S3

Mode: BRAINSTORM. Date: 2026-12-19. Synthesizer: egm-synthesizer.
Context given to every reviewer: `docs/designs/s3-release/facts.md` and the repo root. Nothing else.
Code paths are relative to the repo root. `lib/...` means `apps/health_campaign_field_worker_app/lib/...`.
"kt" means `packages/digit_downloader/android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt`.
UNVERIFIED marks AWS or gateway behaviour that nobody has checked for this setup.

## Reviewer status

| Reviewer | Role title | Status |
| --- | --- | --- |
| `egm-design` | Skeptical Architect Brainstormer | completed |
| `egm-codebase-details` | Codebase Accuracy Brainstormer | completed |
| `egm-zoom-out` | Simplicity and Scope Brainstormer | completed |
| `egm-comprehension` | Naive Reader Brainstormer | completed |
| `egm-implementation-readiness` | Implementation Readiness Brainstormer | completed |
| `egm-structural` | Structural Brainstormer | completed |
| `egm-inventive-catalyst` | Inventive Catalyst Brainstormer | completed |

The synthesizer checked two claims in code: the `publishedCertSha256` field name (`tools/github_publish.sh:182, :332`) and the chunk retry loop (`packages/digit_downloader/lib/src/engine/chunk_worker.dart:40-79`). Both match what the reviewers said. Every other code claim comes from the reviewers. Where at least three lenses found the same thing on their own, the finding says so.

## 1. Bottom line

1. "Private" has no threat model yet. All 7 lenses flagged this. Anyone holding a field phone can pull the APK, and anything bundled in its `.env` with it. So "private" can only mean "no public, listable, permanent link". It cannot mean "secret". The threat decides the architecture.
2. The convergent design (6 of 7 lenses) has four parts:
   - a private S3 bucket behind CloudFront with Origin Access Control;
   - a manifest that is not cached (or cached for 60 s or less);
   - APKs at keys named by their content (sha256) that never change;
   - publishing as "upload the APK, check it, then one conditional overwrite of `manifest.json`".
   No S3 presigned links. No link expiry in v1.
3. Four facts in today's code decide what is safe. Each was found by three or more lenses:
   - Neither download engine checks the status of its HEAD request.
   - A refreshed `downloadUrl` is never used once a card is confirmed.
   - One `headersBuilder` goes to both the manifest host and the APK host.
   - On a private bucket a missing manifest answers 403, not 404, so "404 ends the Home lock" stops working.
4. Migration needs one public bridge release on GitHub. Making the repo private or deleting releases turns into 404 on old phones. That hides the card, ends any lock and strands those phones. So "private" is only reached after a measured sunset. First check whether any field build reads GitHub today. If none does, no bridge is needed.
5. Load is not the problem. About 8 manifest requests per second per state, against an S3 limit of about 5,500 per second per prefix (UNVERIFIED). The real costs are egress (about 335 GB per state per release) and abuse ("denial of wallet").

## 2. The harder sub-problems underneath the goal

The goal breaks into nine sub-problems. The first four decide the architecture. Several lenses showed that some of them disappear with a different framing.

| # | Sub-problem | Decides architecture? | Can a reframe avoid it? |
| --- | --- | --- | --- |
| P1 | Who counts as an outsider: a stranger browsing, someone sent a forwarded link, or an insider with a phone | Yes | No. It must be answered. "Insider" is out of reach for any design. |
| P2 | How long a credential lives, against a resumable download that can be paused offline for days | Yes | Yes. Make the APK address permanent and protect discovery (the manifest), not the transfer. |
| P3 | What 404 and 403 mean ("no release, end the lock" versus "unreachable") | Yes | Yes. Put "no release" inside the manifest (a retire or withdrawn manifest) instead of in HTTP status codes. |
| P4 | Moving phones that only know GitHub | Yes (rollout) | Only if no field build reads GitHub today. |
| P5 | Publishing safely without GitHub's draft and "latest" | No | S3 makes it simpler: one PUT of the manifest is the switch. |
| P6 | Egress cost and abuse | No | Lower it with CloudFront in front, budgets and alarms. |
| P7 | Availability tied to DIGIT PROD, if a DIGIT broker is used | Partly | Yes. Keep the manifest static and outside DIGIT. |
| P8 | Who holds PROD publish rights, and how far one mistake can reach | No | Use CI or SSO with a role that can write but not delete. |
| P9 | One bucket per tenant, or one prefix per state and environment | No | Use a prefix. The APK's identity checks already block installs across states. |

How to build back up (zoom-out, inventive-catalyst and design all agree):

- **v1, hosting only.** This meets "nobody in the public can just browse and download".
  - Private bucket, Block Public Access on, CloudFront with OAC, a custom `*.digit.org` domain, no listing.
  - Manifest at a fixed key per state and environment. APKs at content-addressed keys.
  - App: a new `UPDATE_MANIFEST_URL` key.
  - Script: swap the transport only, using a role that cannot delete.
  - A forwarded link still works.
- **v2, only if a forwarded link is the threat.**
  - Gate discovery or the transfer on the DIGIT login. CloudFront signed cookies, or signed URLs valid for days and re-signed on every check.
  - Separate headers for the manifest and the download.
- **Never:** anything aimed at insiders who hold a phone.

## 3. Options and critique (merged across lenses)

| Option | Privacy | Works with today's HEAD + Range download | Survives a download paused for days | Backend needed | Keeps "no release" meaning | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| A. Hard-to-guess path in a public bucket or behind CloudFront (manifest URL in `.env`) | Stops listing and casual discovery. Anyone with one APK finds every later one. | Yes | Yes (no expiry) | No | 403 for a missing key, so a retire manifest is needed | Good v1 step (zoom-out, inventive-catalyst 2A) |
| A2. CloudFront plus a static secret header checked by WAF or a CloudFront Function | Stops browsers and shared links. The secret can be pulled from the APK, and changing it needs a new build. | Yes | Yes | No | Same as A | Fallback if links must fail outside the app (design). Feature fit UNVERIFIED. |
| B. Private S3 plus presigned GET URLs minted by a DIGIT broker | Tied to the login | **No.** HEAD on a GET-signed URL gives 403, and the engines ignore that status. | **No.** The URL goes stale, and 403 is permanent. | Yes | Risk of a gateway 404 | Reject unless the downloader is changed (all lenses) |
| C. Private S3 behind CloudFront plus signed cookies or URLs minted by a broker | Tied to the login | Yes. Not bound to one HTTP method (UNVERIFIED). | Only if the lifetime covers the slowest download. Kotlin freezes headers. | Yes | Yes, if the manifest stays static | Best strong-privacy fit (design) |
| F. Public static manifest plus a gated APK (C's mechanism) | APK gated. Manifest shows version, sha256, notes and server URL. | Yes | Same as C | Yes, for the APK only | Yes. Lock decisions never depend on DIGIT. | Design's recommended target if v2 is needed |
| D. DIGIT filestore | No `apk` in the allowlist, 5 MB default upload, one shared fixed bucket, 24 h links that die with the pod role session | No (presigned GET) | No | Config changes in 18 environments | Not checked | Reject (all 7 lenses) |
| E. Private GitHub repo, token in the APK | Token can be extracted. Every release readable. | Yes | Yes | No | Yes | Reject. One shared 5,000/hour limit, and GitHub's AUP allows throttling (design, zoom-out). |
| U1. Content-addressed APK keys (`<sha256>-<salt>.apk`) | Unguessable address | Yes | Yes | No | Not applicable | Adopt with A, C or F (inventive-catalyst, structural, readiness) |
| U2. Phone-to-phone sharing within a ward | Trust already rests on sha256 plus cert and identity checks | Not applicable | Yes | No | Not applicable | Later pilot for poor-network areas, not v1 |
| U4. Manifest as a DIGIT MDMS master | Login-gated | Not applicable | Not applicable | No new service | How fresh it is depends on MDMS refresh (UNVERIFIED) | Interesting for v2. A lock or retire may arrive late. |
| U5. Delta (bsdiff) updates | Not applicable | Not applicable | Not applicable | Publish complexity | Not applicable | Later, once the move has settled |

## 4. Findings, by severity

### Blockers

**B1. "Private" has no threat model.** Lenses: all 7.
- Evidence:
  - Facts §1: what outsiders must not get is unanswered.
  - Facts §3: any token in the APK can be extracted.
  - `lib/.../environment_config.dart:59-146`: `.env` holds names, paths, tenant and campaign ids, with no credential (zoom-out).
  - Server domains follow the public `<state>-hcm.digit.org` pattern (facts §4).
- Recommendation: the plan opens with an assets × adversaries table.
  - Assets: APK, manifest, release history, server URLs.
  - Adversaries: stranger, forwarded link, ex-worker, insider.
  - Say what each option protects.
  - Write down as non-goals: hiding server URLs, and stopping an insider who shares the APK.

**B2. A missing manifest on private S3 is 403, not 404, so "404 ends the Home lock" stops working, and the reverse can unlock the whole fleet.** Lenses: all 7.
- Evidence:
  - `lib/installer/update_decisions.dart:54-57`: only 404 maps to `notFound`. 403 maps to `unreachable`.
  - `lib/installer/app_update_controller.dart:1099-1103`: `notFound` ends the lock and forgets the saved update.
  - `docs/designs/required-update.md:611, :730`: ruling P4, fail open on 404.
  - Facts §5: a missing key gives 403 without ListBucket (UNVERIFIED).
- The danger runs both ways:
  - Without ListBucket, deleting a manifest never ends a lock.
  - A CloudFront custom error response that maps 403 to 404 (a common single-page-app setting), a gateway route 404, or a wrong prefix turns every auth or config error into a fleet-wide unlock and `_forgetSaved`.
- Recommendation (convergent):
  - Put "no release" inside the manifest. A retire or withdrawn manifest with `versionCode: 0` already returns `UpToDate` before any identity check (`packages/digit_installer/lib/src/digit_installer.dart:127`) and ends the lock. No app change is needed.
  - Keep 403 as "unreachable". Never map 403 to `notFound` in the app.
  - Forbid CloudFront custom error responses on the manifest path. Keep error caching short.
  - Add a `retire` mode to the script. Today it refuses a lower versionCode (`tools/github_publish.sh:178`).
  - Update ruling P4 in `required-update.md` to say this.
- Alternative (readiness): grant `s3:ListBucket` on the manifest prefix only, so a missing manifest is a true 404. Most lenses prefer the in-band retire because it cannot fail open by accident.

**B3. A refreshed `downloadUrl` is never used once a card is confirmed.** Lenses: design, codebase-details, inventive-catalyst, readiness, structural, comprehension.
- Evidence:
  - `update_decisions.dart:7-8`: `manifestKey` = versionCode:sha256, with no URL.
  - `app_update_controller.dart:1081-1082`: on `same` from a fresh check, `_apply` returns without `adopt`.
  - `app_update_controller.dart:1004-1023`: auto-resume reuses `_lastManifest`.
  - kt:83: `START_REDELIVER_INTENT` replays the old URL after a process kill.
  - `update_decisions.dart:159-167`: 403 is permanent.
- Effect: an expired link gives a permanent "Try again" that fails until the app restarts, because only the saved-copy path adopts on `same` (`:1084`). Under a Home lock the worker is stuck.
- Good news: the task id (`digit_installer.dart:64`) and the release key leave out the URL, so a new URL can resume the same file.
- Recommendation:
  - v1: permanent APK addresses, so nothing expires.
  - If links ever expire, do all of these:
    - adopt on `same` when `downloadUrl` differs;
    - resolve a fresh URL before every start and auto-resume;
    - treat a 403 during a download as "refresh once, then resume";
    - set expiry on the server and in days, never by the phone's clock.
  - Structural's form: `downloadUrl` becomes a stable locator, resolved by a `ReleaseSource.resolveDownload` call.

**B4. Neither engine checks the HEAD status, so a GET-signed URL fails silently.** Lenses: design, codebase-details, inventive-catalyst, readiness, structural, zoom-out, comprehension.
- Evidence: `packages/digit_downloader/lib/src/digit_downloader.dart:134-138` and kt:415-421 read Content-Length, ETag and Accept-Ranges whatever the status. The "only 200/206" rule covers ranged GETs only (`chunk_worker.dart:63`, kt:655).
- What happens on Kotlin, the engine field phones use (codebase-details; `backgroundDownloadMode` defaults to systemManaged, `packages/digit_installer/lib/src/models/installer_config.dart:22`):
  - The size becomes -1 and `canResume` is false, so the existing file is deleted (kt:443). That includes a fully downloaded, verified APK, through `_skipDownloadIfAlreadyPresent` (`app_update_controller.dart:1266`).
  - One unranged `bytes=0-` stream follows.
  - There is no free-space check (`StorageCheck.kt:19`), no resume, and every retry starts from 0.
- On the Dart engine the size becomes 0, the file is empty, and the run ends with `ChecksumMismatch`.
- Recommendation:
  - Do not use S3 presigned URLs.
  - Separately, in both engines:
    - fail on a non-2xx HEAD with the same `Unexpected status NNN` text;
    - check the local file against `expectedSha256` before any network call;
    - never delete a file because HEAD failed.
  - Alternative: probe with `GET Range: bytes=0-0`, or take the size from `manifest.size`, which is parsed but unused.

**B5. Migration conflicts with "private".** Lenses: all 7.
- Evidence:
  - `lib/installer/installer_config.dart:6-28`: the URL is built from `UPDATE_RELEASE_REPO`. A value that is not `owner/repo` turns updates off silently (`:9-17`).
  - `update_decisions.dart:28-30`: a private or renamed repo answers 404.
  - `required-update.md` §13 item 8: no telemetry shows which phones are behind.
  - The script's regex (`github_publish.sh:133-134`) rejects an APK whose channel is not GitHub.
- Recommendation:
  - First list every shipped build with a non-empty `UPDATE_RELEASE_REPO` (readiness, zoom-out). If there is none, there is no bridge.
  - Otherwise publish one bridge release on the public repo. Its APK uses the new key and the same cert and server.
  - Accept that this APK is public for the window, or hand it out by MDM or sideload.
  - Keep the repo public until a measured sunset. Then retire it with a `versionCode: 0` manifest before closing it, never by deleting.
  - Add a cross-channel "bridge" mode to the script that carries N and the lock across (structural).
  - Saved updates move from `repo` to a channel id. They drop once, which is harmless.

**B6. Who may write the manifest can stop field work for a whole state.** Lenses: inventive-catalyst, readiness, design, comprehension.
- Evidence: `required-update.md:485, :731` (ruling P5): a lock-on release that cannot install keeps phones locked until a newer release arrives. Facts §1: who publishes PROD is unknown.
- Recommendation:
  - CI with OIDC, or SSO with short-lived credentials.
  - A role per environment and state prefix: PutObject plus invalidation only, Deny Delete.
  - CloudTrail data events on the bucket.
  - A human approves the "required" and "lock Home" answers.
- Option (inventive-catalyst): sign the manifest with an Ed25519 key pinned in the app. The cost is key management.

### Major

**M1. One `headersBuilder` goes to the manifest, the HEAD and every GET.** Lenses: design, codebase-details, zoom-out, readiness, structural.
- Evidence: `digit_installer.dart:111, :159`; `packages/digit_installer/lib/src/models/installer_config.dart:45-47`.
- Effects:
  - A DIGIT token would leak to the storage host and its logs.
  - Combined with a presigned query string, S3 is expected to answer 400 (UNVERIFIED), and 400 is permanent.
  - The token would also sit in the redelivered Intent (kt:325).
- Recommendation: split manifest headers from download headers. Keep downloads header-free in v1.

**M2. "Headers rebuilt on every request" is true only for the Dart engine.** Lenses: codebase-details, structural, design.
- Evidence:
  - Kotlin freezes headers in Intent extras (`native_background_bridge.dart:59-68`, kt:325, :340-341, :649, :687).
  - The Dart engine rebuilds them per chunk (`chunk_worker.dart:58`).
  - The package doc comments (`installer_config.dart:45-46`, `download_request.dart:35-36`) say otherwise.
- Recommendation: correct the doc comments and the fact pack. Any cookie or token must outlive the slowest native download.

**M3. Cache rules: CDN lag replaces GitHub's lag.** Lenses: all except comprehension, which raised it as a definition gap.
- Evidence: `github_publish.sh:199-207` (`check_live_is_newest`); `app_update_controller.dart:1092-1094` ("older" is ignored on a confirmed card).
- Recommendation:
  - Manifest: `no-cache`, or a TTL of 60 s or less, plus `Content-Type: application/json; charset=utf-8`.
  - APK: `public, max-age=31536000, immutable`, `application/vnd.android.package-archive`, compression off.
  - Short error caching.
  - Keep the "older is ignored" rule, with the comment reworded to "the release host can lag".
  - The script reads live from the S3 origin, then confirms through the edge.

**M4. Publishing on S3: no draft, no "latest", no tag lock.** Lenses: all except comprehension.
- Evidence:
  - `github_publish.sh:421-446`: draft, APK, manifest, public.
  - `:295-308`: tag check.
  - `:156, :452`: unauthenticated live read.
- Recommendation, in order:
  1. Read identity.
  2. Read the live manifest and its ETag.
  3. PUT the APK to an immutable key with `If-None-Match: *`.
  4. HEAD it and check size and sha256.
  5. Write a history copy.
  6. PUT `manifest.json` with `If-Match: <live ETag>`, so two publishers cannot race.
  7. Invalidate and confirm at the edge.
- Conditional writes in af-south-1 are UNVERIFIED.
- Keep every guard and the bash suite (fake `aws`).
- Lenses split on the script's shape. Zoom-out: swap the transport in place, since GitHub is being retired. Structural: a host-neutral core plus adapters, because the bridge window needs both. See Disagreements.

**M5. Immutable objects, retention and rollback.** Lenses: all.
- Evidence:
  - Resume is keyed on ETag plus size (kt:434-443).
  - Android refuses a lower versionCode (`digit_installer.dart:505-507`).
  - Never delete a lock-on release (`required-update.md:485`).
- Recommendation:
  - Content-addressed APK keys, never overwritten. `manifest.json` is the only object that changes.
  - Bucket versioning on.
  - No lifecycle expiry on `apk/`.
  - "Rollback" means roll forward: a higher versionCode built from the good code. Restore an old manifest version only for releases that never reached phones.

**M6. New config key and saved-update key.** Lenses: all except comprehension, which raised naming.
- Evidence: `installer_config.dart:3-33`; `environment_config.dart:143-149, :247-252`; `update_decisions.dart:71-75, :92`; `app_update_controller.dart:508-519, :1147`; `lib/pages/authenticated.dart:653`.
- Recommendation:
  - `UPDATE_MANIFEST_URL` (or `UPDATE_CHANNEL=s3:...`/`github:...`): https only, empty means off.
  - The script parses it with the same rules as the app, tested against one shared fixture list.
  - Rename `isGithubReleaseHostConfigured` to `isUpdateSourceConfigured`.
  - Saved-update `channel` replaces `repo`, read `repo` as a fallback. It must include state and environment, because UAT and PROD share a package name, and it must never be a signed URL.
- Structural adds a `ReleaseSource` seam with `channelId`, `manifestRequest()`, `resolveDownload()` and `classify(status, phase)`.

**M7. Rate limiting: a WAF block answers 403, which is never retried.** Lenses: readiness, inventive-catalyst, design, codebase-details.
- Evidence: `update_decisions.dart:159-167`: 429, 408 and 5xx retry; 403 does not. Carrier-grade NAT may put whole wards behind one IP (UNVERIFIED).
- Recommendation:
  - If WAF is used, set the block response to 429.
  - Rate-limit the manifest path only, with a high ceiling.
  - Protect the APK path with budget alarms, not per-IP limits.
  - Add jitter to per-chunk retries (300 ms × attempt today, no jitter, retries 4xx too).

**M8. Egress cost and monitoring.** Lenses: design, readiness, zoom-out, codebase-details, comprehension.
- Evidence: facts §5: 335 GB per state per release, af-south-1 egress costs more (UNVERIFIED prices). B4 and M10 multiply it through full restarts.
- Recommendation:
  - CloudFront in front (origin shield).
  - AWS Budgets per state tag.
  - Alarms on 4xx and 5xx rates (a 403 spike strands locked phones) and on bytes out.
  - CloudFront standard logs.
  - Get real prices from DevOps.

**M9. No fleet telemetry for updates.** Lenses: codebase-details, structural, comprehension.
- Evidence: the installer only calls `debugPrint`. `required-update.md` §13 item 8.
- Recommendation:
  - Send `X-App-Version` on the manifest GET so access logs give adoption per state. This is also the measure for the GitHub sunset.
  - Optionally add check, failure and install events through the existing offline analytics pipeline (`lib/utils/analytics_sync_service.dart`), subject to data rules.

**M10. A mid-chunk retry re-counts bytes, which can poison resume.** Lens: codebase-details only. This exists today; throttling or expiry would make it more frequent.
- Evidence, checked by the synthesizer:
  - `chunk_worker.dart:41-53`: the outer `position` is not advanced on error, so a retry starts again from the chunk start.
  - `:69-79`: `onBytes` counts the re-sent bytes again.
  - Same pattern in kt:619-631, :670.
- The effect on the persisted snapshot (kt:477-479, :502-504), meaning resume skips unwritten bytes and then `ChecksumMismatch`, is the reviewer's inference. It is not reproduced.
- Recommendation: a separate fix with a test, before the move.

**M11. Firewalls, MDM and the new hostname.** Lenses: design, zoom-out, readiness, inventive-catalyst, structural.
- Evidence: facts §1 ("not sure"). Any non-404 failure is a silent "unreachable".
- Recommendation:
  - A custom domain under `digit.org` (CNAME to CloudFront).
  - Test the manifest and a ranged APK download from 2-3 real field phones and SIMs on a release build before cutover.
  - Do not pin AWS certificates (`certificatePins` is unset, `installer_config.dart:49`).

**M12. Login-gated access (v2 only) and expired logins.** Lenses: comprehension, design, codebase-details, structural, inventive-catalyst.
- Evidence:
  - The DIGIT token travels only in POST bodies through `AuthTokenInterceptor` (`lib/data/repositories/api_interceptors.dart:24-40`).
  - `fetchLatest` is GET-only (`digit_installer.dart:112`).
  - A 401/403 means "unreachable", which is safe for the lock but blocks discovery.
- Recommendation:
  - If v2 is built, inject a token provider into the release source. Do not import AuthBloc into `lib/installer`.
  - Keep the manifest static so a DIGIT PROD outage cannot block the hotfix APK.
  - Give the APK credential a lifetime of days, cached on the phone.
  - Write down a break-glass path.

**M13. Terms the plan must define.** Lens: comprehension, with structural.
- Terms: private, release, latest, publish, retire or withdraw, rollback (meaning roll forward), required (N), lock, link and expiry, credential, tenant (tied to DIGIT `tenantId` only), bucket or prefix, CDN, channel, locator, bridge, sunset.
- Also a map from state × environment to prefix, manifest key and `.env` value.

**M14. Supervisor-facing errors.** Lens: comprehension.
- "Unexpected status NNN" does not let a supervisor tell apart an expired link, no permission, a deleted file and a network block.
- Recommendation: one table of host-side failure → what the worker sees → one supervisor action, plus a short runbook.

### Nits

- **N1. "All releases" page.** Lenses: all except inventive-catalyst. No route opens `releases_page.dart`. It calls the GitHub API with no auth and shows the raw error body. Delete it and `githubReleasesApiUrl`. Never grant ListBucket to rebuild it.
- **N2. S3 503 SlowDown is unlikely to matter.** Lenses: readiness, design, zoom-out. 5xx is already retried.
- **N3. Bucket layout.** Lenses: readiness, design, inventive-catalyst, zoom-out, structural.
  - Converging layout: one bucket per environment (or per account), Block Public Access, versioning, SSE-S3 (SSE-KMS adds key-policy work).
  - Keys: `<env>/<state>/manifest.json`, `<env>/<state>/apk/<versionCode>-<sha256>.apk`, `<env>/<state>/manifests/<versionCode>.json`.
  - A separate bucket only for standalone accounts (`kebbi-azm`, `chad-prod`).
- **N4. A locked phone's check frequency.** Readiness (`app_update_controller.dart:620-626`) says locked phones check on every tick with no 10-minute limit. Design (`:594-603`) says the 10-minute limit still applies. This conflict needs a code read. Either way the load is small. Add jitter.
- **N5. A GitHub adapter needs a removal criterion** (structural). Example: no phone below the bridge versionCode for N weeks.
- **N6. Manifest fetch has no pinning** (codebase-details). Leave it unpinned for AWS.

## 5. Corrections to the fact pack

| Fact pack claim | What the code shows | Lenses |
| --- | --- | --- |
| §4: the app calls filestore "with the user's login" (`download_image.dart:33`) | `download_image.dart:12` is a bare `http.get` with no headers. No Dart code sends the token as a header. Either the gateway leaves that path open, or the call fails today (UNVERIFIED). | 5 lenses |
| §2: "headers fixed at start of the download" | True for the Kotlin engine, which field phones use. The Dart engine rebuilds them per chunk. | codebase-details, structural |
| §2: "Only 200/206 accepted" | True for ranged GETs only. The HEAD status is never checked. | 6 lenses |
| §2: "sha256/cert ... checks" | The script writes `publishedCertSha256` (`github_publish.sh:332`, checked). `UpdateManifest` reads only `signingCertSha256` (`update_manifest.dart:63`), so the manifest cert pin never runs. Only the APK-versus-installed check runs (`digit_installer.dart:576-580`), plus Android's own refusal. | readiness, codebase-details |
| §2: free-space rule | Native only, and skipped when the size is unknown (`StorageCheck.kt:19`) | codebase-details |

## 6. Capacity sums (for the plan to restate as formulas)

- **Manifest:** 5,000 phones ÷ 600 s ≈ 8 requests per second per state; about 150 per second across about 18 states. Plus Home opens.
- **Download:** 1 HEAD plus 4 chunks per phone. 5,000 × 67 MB ≈ 335 GB per state per release. In one hour that is about 0.75 Gbps. Multiply by restart amplification (B4, M10).
- **S3 limit:** about 5,500 GET/HEAD per second per prefix (UNVERIFIED).
- **Conclusion:** capacity is not the bottleneck. Phone networks and egress cost are.

## 7. Proposed outline for the production plan (structural, with the others)

Reuse from `required-update.md`:
- the header;
- "How to read", with INFERRED and UNVERIFIED markers;
- Terms;
- owner decisions with acceptance checks;
- "What exists today" with file:line;
- the failure table;
- the per-test no-regression comparison;
- rulings;
- "Marked for later".

Add what an infrastructure move needs: options before the chosen design, a threat model, capacity, cost, operations, migration, rollout and metrics.

1. Problem
2. Terms
3. Owner decisions and acceptance checks
4. Goals and non-goals
5. Threat model
6. What exists today
7. Contract: manifest fields, the withdrawn form, and an HTTP status → decision table per host for the manifest and the download
8. Options and critique (the table in section 3 above)
9. Chosen design
10. Consistency and publish protocol
11. Failure modes table. Rows:
    - link expiry
    - 403 versus 404
    - stale CDN
    - CDN error mapping
    - captive portal
    - MDM block
    - 503
    - overwritten object
    - deleted manifest
    - two publishers
    - bad lock-on release
    - region outage
    - wrong channel
12. Capacity and cost, as formulas
13. Security
14. Operations and runbook. Covers:
    - publish
    - verify
    - emergency unlock
    - restore
    - revoke
    - alarms
    - owners
15. Migration (bridge, sunset measure, stranded phones)
16. Files changed
17. Test plan. Covers:
    - unit and mutation tests
    - a contract suite run against both adapters
    - script tests with a fake `aws`
    - a staging bucket
    - a load test
    - release-build phone checks
18. Rollout and timeline (pilot state, then the rest)
19. Risks and limits
20. Rulings and open questions
21. Marked for later

Proposed rollout order (readiness):
1. Decisions.
2. DevOps resources.
3. App changes: B4, B3 if needed, M6, N1.
4. Script and runbooks.
5. UAT for one state, with load and phone tests.
6. Bridge if needed: UAT, then one PROD pilot state, then all states.
7. Measured sunset, then archive the GitHub repo.

## 8. Where the lenses disagree

- **Script shape.**
  - Zoom-out: replace the transport in place, with no second backend (YAGNI).
  - Structural: a host-neutral core plus GitHub and S3 adapters, because the bridge release must be published on GitHub while pointing at S3, and the N and lock carry rules are safety rules that must not be copied.
  - Synthesizer note: if B5 finds no field builds on GitHub, zoom-out's form is enough.
- **Ending a lock by a missing manifest.**
  - Readiness offers ListBucket on the manifest prefix so a missing manifest is a true 404.
  - Design, inventive-catalyst, codebase-details and structural prefer a retire manifest and 403 always meaning "unreachable". Their reason: any 404 from any layer would unlock the fleet.
- **Should the manifest be public?**
  - Design's target F makes it public and static (version, sha256, notes, server URL visible).
  - Inventive-catalyst 2A and zoom-out v1 keep the manifest at an unguessable path.
  - This depends on Q1 and Q3.
- **Locked-phone check rate.** See N4. Needs one code read.

## 9. Open questions for Amit (merged and ranked)

Decide first. These choose the architecture:
1. Which threat matters: (a) a stranger browsing or listing, (b) a link forwarded outside the field, (c) an insider with a phone? Is (a) enough for v1, with (c) written down as out of scope?
2. Has any field build (any state, UAT or PROD) shipped with a non-empty `UPDATE_RELEASE_REPO`? How many phones? If none, there is no bridge.
3. Does "private" cover the manifest (version, notes, server URL, history) or only the APK file?
4. Must a phone whose login has expired, or a logged-out shared phone, still get a required update?
5. Should "no release / emergency unlock" become an explicit retire manifest (`versionCode: 0`) instead of a 404? This changes ruling P4.
6. May app and package code change before the move? That covers the HEAD status check, adopting on a changed URL, split headers, and the M10 byte-count bug as a separate fix. Or must S3 work with today's code? Today's code works only with options A, A2, or C with long-lived credentials.

Owners and operations:

7. Who publishes PROD: a person or CI? May a laptop hold AWS credentials, or only SSO or an assumed role?
8. Who in DevOps creates and owns the bucket, CloudFront, WAF, IAM and any key pair? Can we use a `*.digit.org` custom domain?
9. One bucket per environment with `<env>/<state>/` prefixes, or one per tenant?
10. Is there a cost ceiling per state per release for af-south-1 egress? Can DevOps give real per-GB prices?
11. Do field phones or SIMs run MDM or firewall rules on hostnames? Can 2-3 real phones test the new host before cutover?

Migration and rollout:

12. How long may the bridge APK stay public on GitHub? Is MDM or sideloading an option instead? What signal ends the window (access-log version counts)?
13. Is a staged rollout (some phones or districts first) wanted? The manifest has no field for it today.
14. Is rollback always "publish a higher versionCode"?
15. May `releases_page.dart` be deleted?

Side findings to confirm:

16. Is the Nigeria gateway's `filestore/v1/files/id` really open without a token, as `download_image.dart:12` implies? This matters for data privacy beyond this feature.
17. Should the script write `signingCertSha256` so the manifest cert pin actually runs?
18. Is update telemetry through the existing analytics pipeline acceptable under the data rules?
19. Can DevOps confirm, in af-south-1: S3 conditional writes (If-Match / If-None-Match), 403 for a missing key without ListBucket, HEAD on a GET-presigned URL, and whether CloudFront passes ETag through unchanged?
