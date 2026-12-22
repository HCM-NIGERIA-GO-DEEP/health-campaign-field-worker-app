# Council round 3 (Opus): review of public-s3-variant.md

Date 2026-12-21. Independent, adversarial. "code" = read in this repo or in the local Dart SDK
(`~/dev/flutter/bin/cache/dart-sdk`, version 3.4.3). UNVERIFIED = AWS behaviour I did not probe.

## 1. Claim check

| # | Claim (section) | Verdict | Reason |
|---|---|---|---|
| 1 | v2 is already "readable by anyone with the URL" (0) | TRUE | Phones send no key (`app_update_controller.dart:515-528`: `headersBuilder` only for a GitHub token, which is ''). |
| 2 | P-a missing key -> 404 | TRUE (UNVERIFIED probe) | S3 REST: 404 when the caller has `s3:ListBucket`. Anonymous list granted = 404. |
| 3 | P-b missing key -> 403 | PARTLY | 403 AccessDenied for a key that never existed, without `s3:ListBucket`. **Open risk: a versioned bucket whose current version is a delete marker** may answer 404 + `x-amz-delete-marker` even without list right (UNVERIFIED; affects v2 too). A lifecycle rule can create delete markers by itself. Probe before any lock-on release. |
| 4 | P-c website endpoint missing key -> 404 | PARTLY | Website endpoint also answers 403 unless the policy grants `s3:ListBucket` (UNVERIFIED). An `ErrorDocument` adds an HTML body. More important: P-c is **HTTP only**, and the app manifest has no `usesCleartextTraffic` and no `networkSecurityConfig` (`AndroidManifest.xml`, `build.gradle:56` targetSdk = Flutter default) -> Android refuses cleartext in `HttpURLConnection`. P-c does not work on these phones, and plain HTTP lets anyone on the path serve a manifest (lock/unlock). |
| 5 | HTTPS on an eGov name is not possible with S3 alone (1) | TRUE | A CNAME to S3 works for HTTP only. The S3 certificate is `*.s3.<region>.amazonaws.com` and does not match a custom name. A TLS terminator (CloudFront, ALB, ingress) is needed. |
| 6 | No WAF on S3 directly (1) | TRUE | WAF attaches to CloudFront, ALB, API Gateway, AppSync, Cognito, App Runner, Verified Access. Not S3. |
| 7 | "Only brake = remove public access -> every phone 403" (1, 3.3) | FALSE as written | The bucket policy can `Deny` one IP (`aws:SourceIp`) or one key/prefix. These answer 403 (not 429), so a blocked phone's download fails for good. Per-IP deny is crude: Nigerian mobile networks use carrier NAT, so one IP can be many workers (UNVERIFIED). A leaked **APK** URL has a clean brake: copy the APK to a new key and republish the manifest with the new `downloadUrl` (the manifest is re-read, the old key can be denied). A leaked **manifest** URL has no brake without a bridge release. |
| 8 | No per-IP limit, no 429 (1) | TRUE | S3 has no per-client limit; it answers 503 SlowDown above ~5,500 GET/HEAD per second per prefix. The downloader retries 5xx (facts.md). Far above what 5,000 phones produce. |
| 9 | S3 adds no caching; every phone sees the new manifest at once (1, 2.3) | TRUE with caveats | S3 is strongly consistent and has no edge cache. Over HTTPS, carriers cannot cache. Neither engine installs a response cache. Still set `Cache-Control: no-cache` on the manifest. "At once" is still limited by when phones ask (10 min tick; Home open and menu ask every time). |
| 10 | Cost: S3 egress likely higher than CloudFront (1) | PARTLY / UNVERIFIED | Direction is probably right per GB (origin->CloudFront transfer is free), but per request S3 is cheaper than CloudFront HTTPS + WAF at ~130 M checks/month. Rough size: 18 states x 335 GB = 6 TB per fleet release; a few cents per GB difference is hundreds of dollars, not a deciding factor. Cost is not the strong argument; security rules and the brake are. |
| 11 | Latency: every request to Cape Town (1) | TRUE / UNVERIFIED size | Nigeria->Cape Town traffic often routes through Europe. Parallel ranged chunks hide most of it. Lagos CloudFront edge: UNVERIFIED. |
| 12 | S3 access logs best effort and delayed; CloudTrail data events (1) | TRUE | Logs arrive in hours, not guaranteed complete. CloudTrail data events at fleet volume cost money (~$0.10 per 100k events, UNVERIFIED) - read events on the manifest only, or use S3 request metrics (1 min, opt-in). |
| 13 | Downloader unchanged: HEAD, Range, ETag, Accept-Ranges work without signing (1) | TRUE | Anonymous GET/HEAD on the REST endpoint return these. Note both engines never check the HEAD status (`digit_downloader.dart:135-138`, `BackgroundDownloadService.kt:415-421`), so a 403 HEAD gives size 0 / wrong size; the ranged GET then fails 403, which is permanent. Same as v2. |
| 14 | BPA must be off for the bucket, maybe account (1) | TRUE | Account-level BPA overrides bucket level; both must allow a public policy. An Organizations SCP or Security Hub control may forbid it (Q for DevOps). Turning account BPA off raises the risk for every other bucket in that account -> use a dedicated account. |
| 15 | No us-east-1 dependency (1) | TRUE | Only CloudFront certificates / CloudFront WAF need us-east-1. |
| 16 | Setup = bucket + policy + logs (1) | PARTLY | Plus: BPA exception approval, deny-HTTP policy (`aws:SecureTransport`), cost alarm with an owner, the same channel check, retire manifest, break-glass and alarms. Saving is real but smaller than shown. |
| 17 | P-b less exposed than GitHub today (2.1) | TRUE | A random path is not searchable; a GitHub repo is. A copied APK still reveals it (`.env` in assets), same as v2. |
| 18 | P-a = same exposure as public GitHub (3.1) | PARTLY - worse | With ONE bucket for all states, a public list shows every channel of every state and makes the random path useless. |
| 19 | Lock safety: P-a/P-c bring 404 back (1) | TRUE today, PARTLY by design | `update_decisions.dart:54-55` maps 404 -> notFound (ends lock). If v2's P5 pick 1 ships (404 = unreachable on the new host), the 403/404 difference stops mattering. The draft should say the lock risk depends on that app change, not only on the variant. |
| 20 | QA updates prove "both engines follow at least that redirect" (4) | PARTLY | See section 2. Only the Kotlin engine was exercised for the APK. |

## 2. Redirects in the two engines (code)

- **Which engine ran in QA.** `DigitInstallerConfig.backgroundDownloadMode` defaults to `systemManaged` (`installer_config.dart:22`), and `digit_downloader.dart:64` uses the native engine when it is available. On Android the APK came through **Kotlin `HttpURLConnection`**. The Dart engine is the fallback and was NOT exercised.
- **Kotlin.** `openConnection` (`BackgroundDownloadService.kt:681-692`) never sets `instanceFollowRedirects`, so the default (follow) applies. Android does not follow a redirect between http and https. The QA APK URL `github.com/.../releases/download/<tag>/<asset>` (`github_publish.sh:324`) redirects to another host. QA succeeded with ranged chunks, and a chunk that lost its `Range` header would get 200 and be written at the chunk offset (200 is accepted, `:655`) -> checksum failure. So HEAD and Range across a cross-host redirect worked on the GitHub path (inferred from success, not a targeted test).
- **Dart engine.** `dart:io` follows 301/302/303/307/308 for GET and HEAD (`http_impl.dart:639-650`), max 5 (`:1413-1415`), and on a cross-host redirect copies every header except `authorization`, `www-authenticate`, `cookie`, `cookie2` (`:2813-2826`, `:2841-2846`). So `Range` and HEAD survive. `package:http` `IOClient` passes `followRedirects`/`maxRedirects` from the request (defaults true/5, UNVERIFIED in the pub cache). Code-read only.
- **Manifest fetch** is Dart `http.get` (`digit_installer.dart:112`), and today's manifest URL `releases/latest/download/manifest.json` is itself a GitHub redirect -> manifest redirects are field-proven.
- **Trap:** certificate pins are host-keyed (`DownloadSecurity.kt:87` reads the first host; the Dart pinner fails closed for an unpinned host). Pins are off today (app passes none), but adding pins later breaks any redirect whose target is not pinned too.

## 3. Missing scenarios

1. **The middle path is simpler than drafted.** Only the MANIFEST URL is baked into the APK; `downloadUrl` lives in the manifest and changes per release. So only the manifest needs an eGov name; the APK can point straight at the bucket (later at CloudFront) with no redirect in the downloader at all. The HEAD/Range-across-redirect question disappears.
2. **Existing eGov HTTPS name.** Each state already has `<state>-hcm.digit.org` with TLS, and its name is already in the APK (`BASE_URL`). A path there (ingress proxy or 302 to S3) gives a repointable address with no new DNS or certificate. The update then depends on the DIGIT cluster, but a required update already syncs to that cluster first, so little new coupling.
3. **Ingress default 404.** An ingress with a missing rule answers 404 from its default backend (UNVERIFIED for this setup) -> `notFound` -> every lock in the state ends. Any redirect/proxy path makes P5 pick 1 (404 = unreachable on the new host) a hard precondition.
4. **"Interim" is permanent for its phones.** Every phone installed with an `amazonaws.com` manifest URL needs the bucket public until a bridge release moves it. Closing BPA earlier gives 403 -> those phones freeze, keep any lock, and get no more updates. Interim is real only with a repointable address.
5. **Bucket name squatting.** S3 names are global. A deleted bucket's name can be taken by anyone, who then serves manifests to old APKs (lock/unlock; cannot install code, signing check). Rule: never delete an update bucket; same class as v2's dangling DNS.
6. **Cost runaway with no automatic brake.** Billing alarms lag hours. AWS Budgets actions apply IAM/SCP policies, which do not stop anonymous reads (UNVERIFIED). An automatic brake needs a CloudWatch request-metric alarm + a Lambda that edits the bucket policy, and any brake gives 403 (freeze), not 429.
7. **Network allowlists.** Managed phones or carrier/APN rules may allow `*.digit.org` and block `*.amazonaws.com` (Amit: MDM "not sure"). A digit.org name avoids this.
8. **UAT public, PROD CloudFront** means UAT never tests the PROD host behaviour (403/404, WAF 429, cache, redirect). Accept that or keep both on the same shape.
9. **All releases screen.** Under P-b there is no listing; the screen (`releases_page.dart`, GitHub API) needs a published index file. P-a's list would feed it, but an index JSON is safer. Guessable register keys (`releases/<versionCode>.json`) expose history to anyone with the channel path - same as v2.
10. **Required update / logged-out phones:** no change; checks run only after login in both variants.

## 4. Is the draft recommendation right?

Mostly yes: P-b only, never P-a, never P-c (P-c is also broken by cleartext rules). Changes I would make:
- Make "the APK carries an eGov address we can repoint" a **hard precondition**, not a question. Without it, "interim" means the bucket stays public for the life of those APKs.
- Use the manifest-only indirection (3.1/3.2): eGov HTTPS name for the manifest, direct S3 `downloadUrl`. This keeps the later move to CloudFront a manifest edit plus an ingress change, with no bridge release.
- Ship P5 pick 1 and identity-before-version before the first lock-on release on ANY new host; then the 403/404 variant question is mostly moot.
- Rest the "PROD stays v2" case on org security rules, the 429 brake and the custom name, not on egress cost.
- Probe delete-marker status (claim 3) before relying on "403 freeze".

## 5. Questions for Amit (better or extra)

1. Can a manifest path be served on the state's existing `<state>-hcm.digit.org` (proxy or redirect to S3)? This decides whether "interim" is really interim.
2. Will security/DevOps allow Block Public Access OFF for a dedicated bucket in a dedicated account? Who signs it?
3. Do field phones (MDM, carrier) reach `*.amazonaws.com`? Can one test phone per carrier check this?
4. What monthly spend should trigger cutting access, knowing a cut freezes every phone of that channel?
5. One bucket for all states or one per state? (Matters if anyone ever turns on list.)
6. Is it OK that UAT on public S3 does not test the PROD host behaviour?
7. Keep the draft's Q1-Q3; replace Q4 with: "Is a GitHub bridge release acceptable to move phones later, or must the first S3 APK already carry the final address?"
