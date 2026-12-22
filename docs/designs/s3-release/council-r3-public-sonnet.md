# Council round 3 (Sonnet): review of public-s3-variant.md

Marks: TRUE / FALSE / PARTLY / UNVERIFIED. "code" = read in this repo today. AWS statements are
general knowledge (my cutoff June 2026), not probed on eGov's account.

## 1. Claims checked

| # | Claim in the draft | Mark | Reason |
|---|---|---|---|
| 1 | P-a (public list) answers 404 for a missing key | TRUE | S3 gives 404 NoSuchKey only when the caller holds s3:ListBucket; anonymous + public list = 404 |
| 2 | P-b (public read, no list) answers 403 for a missing key | TRUE | No ListBucket for the caller = 403 AccessDenied, also for HEAD. Same rule as v2's CloudFront OAC (no list = 403) |
| 3 | P-c website endpoint answers 404 | PARTLY / UNVERIFIED | The website endpoint also applies the ListBucket rule as far as I know (403 when the policy grants GetObject only). The draft's "404" is probably true only if list is also public, so P-c is not a separate 404 class; it is P-a or P-b on a different (HTTP-only) door |
| 4 | P-c table cell "listing depends on policy" | PARTLY | The website endpoint has no listing page; listing is a property of the REST endpoint + policy, independent of whether the website endpoint is on. Rows P-a/P-b are about policy, P-c is about transport. Mixing them is confusing; drop P-c as a variant |
| 5 | HTTPS on an eGov name is not possible with S3 alone | TRUE | A CNAME to `<bucket>.s3...` needs a bucket named like the host and works only over HTTP (no cert for your name). HTTPS works only on the `*.amazonaws.com` name. Missing from the draft: an eGov-name HTTPS front that is not CloudFront (a reverse proxy / `proxy_pass` or redirect on the existing DIGIT ingress, ALB, API Gateway). See 2.5 |
| 6 | Cleartext website endpoint is a usable fallback | FALSE | The installer says https only (brief P2). Also `AndroidManifest.xml` has no `usesCleartextTraffic` / `networkSecurityConfig` (grep, code), so on Android 9+ plain HTTP is blocked by default. P-c cannot work without an app change, and it opens manifest tampering (captive portal / carrier proxy) |
| 7 | WAF cannot attach to S3 | TRUE | WAF attaches to CloudFront, ALB, API Gateway, AppSync, Cognito, App Runner, Verified Access, not to a bucket |
| 8 | "Only brake for a download loop: remove public access (freezes every phone)" | PARTLY | Other brakes exist: bucket-policy conditions (`aws:SourceIp`, `aws:Referer` is spoofable and useless here since phones send none), AWS Budgets + cost anomaly alarm, a Lambda that flips Block Public Access on an alarm. All are coarse (per bucket, not per IP) and billing data lags hours. No per-IP 429 is TRUE |
| 9 | S3 adds no caching; read-after-write is immediate | TRUE | Strong consistency since Dec 2020; S3 sends no CDN cache. Caveat: S3 sends no `Cache-Control` unless set at upload, so ISP/carrier proxies and any HTTP cache may apply heuristic freshness from Last-Modified. Set `Cache-Control: no-cache` (or max-age=60) on manifest.json at upload. Same for `Content-Type: application/json; charset=utf-8` (S3 default for an unset type is binary/octet-stream; whether package:http would then decode a non-ASCII releaseNotes as latin-1 is UNVERIFIED) |
| 10 | Throttle: S3 ~5,500 GET/HEAD per second per prefix, 503 SlowDown above | TRUE (docs figure) | Manifest check load is ~5,000 phones per 10 min = ~8/s; a release-day burst is far below it. Not a risk |
| 11 | S3 supports HEAD, Range, ETag, Accept-Ranges unsigned | TRUE | Standard for public GetObject/HeadObject. Multipart upload ETags look like `md5-N` but are stable per object; the resume snapshot only compares ETag equality, so fine |
| 12 | Server access logs are best-effort and delayed | TRUE | AWS documents delivery as best effort; "hours" is the usual lag |
| 13 | Egress price af-south-1 "likely higher than CDN" | UNVERIFIED | Do not state a direction; ask for the price sheet. Volume fact is solid: ~335 GB per state per release (facts.md) |
| 14 | Block Public Access must be turned off | TRUE | BPA must allow public policies at bucket and account level. An org SCP or AWS Config auto-remediation rule can forbid or revert it (draft only says "security scanners flag it"; see 2.1) |
| 15 | "Phones follow GitHub's redirect, so both engines follow redirects" | PARTLY (inferred, now code-backed) | See section 1b |
| 16 | HEAD + Range across a redirect in both engines is UNVERIFIED | PARTLY | Mechanism read in code; not run. See 1b |
| 17 | Address in APK is irreversible, bridge release needed | PARTLY | Only the MANIFEST URL is baked in. `downloadUrl` is absolute and per release (code: `UpdateManifest`), so APK bytes can move host with no app change as long as the old manifest location keeps serving. The irreversible part is "that manifest address must stay alive for the life of the phones". Both v2 and S3 share this; S3 adds a bucket-name takeover risk (2.4) |
| 18 | Lock safety: P-b keeps the 403 freeze | TRUE | 403 is `unreachable` in `update_decisions.dart` (code); only 404 ends a lock. P-a returns 404, which the CURRENT code treats as "notFound: hide card, end Home lock, forget saved update". The brief's P5 pick 1 (404 means nothing on a new host) is needed for ANY S3 variant, public or not; the draft implies it is only a P-a/P-c problem |
| 19 | Setup effort "Bucket + policy + logs" | PARTLY | Also needs the new env key / code (`UPDATE_RELEASE_REPO` is GitHub-only, `isGithubReleaseHostConfigured`, code), the publish script rewrite, the 404 rule change. The saving over v2 is infra only |

### 1b. Redirects in the two download engines (code)

- Which engine runs: `installer_config.dart:22` defaults `backgroundDownloadMode` to `systemManaged`, and
  `digit_downloader.dart:64` uses the Kotlin service when available; the Dart engine is the fallback
  (default mode for other callers is `appLifecycle`). So the Kotlin engine is the main path.
- Kotlin (`BackgroundDownloadService.kt:678-693`): `url.openConnection() as HttpURLConnection`, never calls
  `setInstanceFollowRedirects`, so the default (true) applies. Android's HttpURLConnection follows 301/302/303/307
  (308 on older Android: UNVERIFIED), also across hosts, but NOT across protocols (https to http is not followed).
  HEAD (line 415) and ranged GET (646) both use it. Headers are set before connect (`Range` line 648, custom
  headers 649/687); user headers are re-sent on a followed redirect, but whether `Authorization` is stripped
  cross-host is UNVERIFIED (irrelevant: no key is sent).
  The HEAD reads Content-Length/ETag/Accept-Ranges with no status check (line 417-420), so a redirect to a
  403 page gives a wrong size (brief already notes this).
- Dart (`digit_downloader.dart:135`, `chunk_worker.dart:60`): `http.Request` has `followRedirects = true`,
  `maxRedirects = 5` by default; IOClient passes them to dart:io, which follows GET/HEAD on 301/302/303/307/308
  and forwards user headers (Range). Cross-host Authorization/Cookie stripping UNVERIFIED, irrelevant.
  `fetchLatest` (`digit_installer.dart:106`) is a plain `_httpClient.get`, so it follows too.
- Evidence it works in practice: today's GitHub flow is manifest 302 (latest) and APK 302 (to a signed CDN URL
  on another host, https to https), and QA phones updated 2.2.117 to 2.2.120. That proves GET redirects, not
  HEAD+Range explicitly, and not which engine ran. Status: mechanism TRUE in code, end-to-end HEAD+Range
  across a redirect UNVERIFIED on a phone. Cheap test: point a test manifest's `downloadUrl` at a 302 on a
  throwaway host and run one download on each engine.
- Limits: 5 redirects (Dart) is plenty for one hop. A redirect to an `http://` target would break Kotlin.
- Hazard: the `ETag` seen on HEAD comes from the final host; a redirect target that changes between HEAD and
  chunks (load balanced origins with different ETags) restarts the download. S3 is stable here.

## 2. Missing scenarios

2.1 **Org auto-remediation (hurts, big).** Shared AWS accounts commonly run AWS Config rules / Security Hub /
Access Analyzer that auto-close public buckets (s3-bucket-public-read-prohibited with remediation). A public
bucket then works for weeks and flips to 403 on someone's Friday. Manifest checks freeze safely (403 =
unreachable) but every in-flight APK download fails for good (403 is permanent in `resumesByItself`), so a
required update stalls. Ask DevOps whether such rules exist before choosing public.

2.2 **Cost runaway (hurts).** No WAF, no per-IP limit; at 1 Gbps a scraper moves ~10 TB/day. Billing alarms lag.
Mitigation: CloudWatch S3 request metrics (BytesDownloaded) per prefix + alarm + Lambda that sets BPA on (auto
freeze). That trades a bill for an outage; state it as Amit's call. Free-tier and per-GB price UNVERIFIED.

2.3 **Carrier NAT (helps).** WAF/rate rules on v2 can block thousands of phones behind one carrier IP and
freeze a required update; public S3 has no such false-positive. The draft lists only the downside of "no WAF".

2.4 **Bucket-name takeover (hurts, irreversible).** Bucket names are global and reusable after deletion. If the
bucket in every APK is ever deleted, anyone can recreate it and serve a manifest. Android refuses an APK signed
with another key and our sha256/identity checks run, but a hostile manifest can still set `lockHome: true` +
`requiredBelowVersionCode` and hold every phone locked (DoS). Rule: never delete the bucket; or own the DNS name
(v2). Same for a deleted CloudFront distribution if the custom domain is dangling.

2.5 **eGov-owned HTTPS name without CloudFront.** Options the draft misses: (a) the existing DIGIT ingress
redirects (302) `/updates/<channel>/*` to the bucket (it is the draft's "middle path"; it keeps the address
changeable and bytes flow S3 to phone, not through the cluster; load is ~5 small redirect requests per phone per
download, ~25,000 per state per release); (b) ALB/API Gateway in front. Cost: the ingress becomes a dependency
(down = "unreachable", a safe freeze). Worth testing before calling it "objection".

2.6 **Interim becomes permanent (hurts).** An interim public-S3 address baked into PROD APKs means two
migrations (S3 to v2) and the old address must serve a manifest for as long as old phones exist (field phones
update slowly). Interim only makes sense for builds that are short-lived: UAT/QA.

2.7 **UAT vs PROD.** UAT and PROD share a package name; the manifest carries `baseUrl` + `tenantId` (code), so
a public listing (P-a) leaks every state's server URL and tenant. For UAT that is low harm. Use a separate
bucket per environment, so a policy mistake in UAT cannot touch PROD, and a public UAT bucket does not
set precedent for PROD policy. Secrets: a public bucket must never be the target of any other upload
(tools/secrets.env, backups): publisher role scoped to `<channel>/` only.

2.8 **Goal mismatch.** Amit's reason to move is "nobody in public can just download the APK". Public S3, even
P-b, gives the same exposure as v2 (exact URL = access) and no better than the GitHub public repo minus
listing. So public S3 does not serve the stated goal at all; it only serves speed/infra simplicity. Say this
first in the answer.

2.9 **Consistency (helps, modest).** No invalidation step, no stale-edge window, and the publish script's
"read back through CloudFront" becomes a direct read. A lock-off republish reaches phones at once, which
shortens the worst exposure (a wrongly locked fleet). Real but small compared with the 60 s cache.

2.10 **Logging gap.** S3 access logs do not carry a request-level rate view; CloudTrail data events cost money
per request and, with 5,000 phones x 5 requests, are noisy. v2's CloudFront logs are better for "downloads per
version" uptake. Minor.

## 3. Is the draft recommendation right?

Mostly. Adjust:
- Keep: P-b only; no P-a, no P-c; PROD target stays v2; random channel path.
- Change: drop P-c entirely (cleartext blocked by Android, MITM risk, not a real 404 class).
- Change: "interim for PROD" should be "UAT/QA now; PROD only with an address eGov can repoint (redirect on the
  ingress, or v2)". An `amazonaws.com` name in PROD APKs is the wrong interim (2.4, 2.6).
- Change: before recommending, ask DevOps two cheap questions: is CloudFront already in the account (often yes),
  and is there Config/SCP auto-remediation on public buckets. Either answer can decide the question for us.
- Add: the 404 rule must change in the app for every S3 variant (brief P5), not only P-a/P-c.
- Add: manifest upload headers (`Cache-Control`, `Content-Type` with charset).
- Honest verdict for Amit: public S3 is acceptable for UAT/QA; it does not improve privacy or lock safety over v2;
  its only real wins are infra simplicity, no invalidation lag, and no WAF false positives.

## 4. Questions for Amit (better or extra)

1. If everything downloaded is "readable by anyone with the link" in both designs, is the real worry (a) the
   public listing/history, (b) strangers finding the link, or (c) the personal-GitHub ownership? Public S3 only
   fixes (c).
2. Is this for UAT/QA only, so the amazonaws.com address can be thrown away? (decides everything)
3. Can you ask DevOps now: CloudFront exists in the account? Config/SCP rules on public buckets? af-south-1
   egress price? Who may flip Block Public Access?
4. Would you accept that a bucket name in a PROD APK must never be deleted, and that the manifest alone must stay
   up for the life of the oldest phone?
5. Cost stance: if a scraper loops the APK, do you prefer an automatic freeze of all phones (Lambda sets BPA)
   or a bill plus a page to a human?
6. Do you accept a redirect on the DIGIT ingress as the address phones use, so the host behind it can change
   (S3 now, CloudFront later) with no app release? Who owns that ingress rule?
7. May I run the one-phone redirect test (302 host -> test bucket, both engines) before we decide?
