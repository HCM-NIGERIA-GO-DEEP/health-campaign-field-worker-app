# Advisor review, round 3: the public S3 variant (public-s3-variant.md)

* Reviewer: Fable advisor (same as r1, r2), 2026-12-21. Read: public-s3-variant.md,
  concepts_brief.md (outline + questions), advisor-r2-fable.md.
* Code read today: `BackgroundDownloadService.kt:405-450, 640-695`, `digit_downloader.dart:128-140`,
  `chunk_worker.dart:57-66`, `digit_installer.dart:92-160`, `update_manifest.dart:61`,
  `installer_config.dart:28`, `tools/github_publish.sh:156, 324`.
* "code" = read today. UNVERIFIED = AWS, Android or library knowledge from memory; nobody has
  probed it for this account or on a phone. No test, no probe, no build was run.

## 1. Is the framing right?

Section 0 is right and is the most useful sentence in the draft: v2 is already "anyone with
the URL can read", so P-b and v2 give the **same secrecy**. The list of differences (listing,
address, throttle, cache, logs, org rules) is correct but flat. It misses what ranks them.

**What the draft missed, from first principles:**

1. **The question is "where is the control point", not "public or private".** CloudFront is
   not there for secrecy. It is the one place where eGov can later throttle, block, move the
   origin, change region or account, without touching a phone. Public S3 has no such place.
   Every later change needs a release that phones must take.
2. **The baked-in address is a bucket NAME, and bucket names are global.** If that bucket is
   ever deleted (clean-up, account closed, funder change), anyone can create the same name
   and serve a manifest to every phone that still carries it: lock or unlock a whole state.
   They cannot install code (sha256 + signing certificate + package checks stay). This is
   r2's "dangling DNS" row, but permanent and outside eGov's control (UNVERIFIED: AWS's
   newer name-reuse protection). The draft says only "moving needs a bridge release".
3. **Block Public Access is the seat belt for an unsigned manifest.** With it off, one wrong
   policy line (`s3:*` or `PutObject` to everyone) lets anyone write `manifest.json`. In v2
   the setting stays on and that mistake is refused by AWS. The draft treats the setting as
   an org-rule nuisance; it is the main integrity guard.
4. **"Interim" is measured in APKs, not in weeks.** Every build made during the interim
   carries the address for life. An interim on `amazonaws.com` for field phones makes a
   second population that needs a second bridge (GitHub, then S3, then CloudFront).
   The interim is only cheap for phones we can re-install by hand (QA, UAT).
5. **"DevOps cannot give CloudFront quickly" is a weak premise.** Public S3 also needs
   DevOps: a security exception to switch Block Public Access off, often at account level.
   That can take longer than a distribution. Two cheaper interims were not weighed:
   (a) stay on GitHub, which works today; (b) private bucket + CloudFront on its default
   `dxxxx.cloudfront.net` name: no certificate, no DNS, no us-east-1, no public bucket
   (UNVERIFIED setup time; the address is still not eGov's).
6. **The APK already carries one permanent eGov address: `BASE_URL`.** A phone is useless
   without it. This changes section 4 of the draft completely (see my section 4).
7. **The kill switch meets known bug E2.** A 403 on HEAD is never checked (code:
   `BackgroundDownloadService.kt:415-420`, `digit_downloader.dart:135-138`): wrong size,
   partial files deleted. Fix E2 before any plan names 403 as a brake.

## 2. The riskiest claims

| # | Claim in the draft | Verdict | Note |
|---|---|---|---|
| 1 | P-a (public list): missing key = 404 | TRUE by AWS docs, UNVERIFIED by probe | 404 needs the list right for the caller |
| 2 | P-b (no list): missing key = 403 | TRUE by AWS docs, UNVERIFIED by probe | Same answer as v2 behind CloudFront |
| 3 | P-c (website endpoint): missing key = 404 | **FALSE as written** | Without the list right the website endpoint also answers 403; 404 only with public list (UNVERIFIED by probe) |
| 4 | Website endpoint is HTTP only | TRUE (UNVERIFIED by probe) | Stronger reason to drop P-c: Android 9+ blocks plain HTTP by default and the app's manifest file has no cleartext setting (grep today, empty). A plain-HTTP manifest could also be changed on the way: lock or unlock a state |
| 5 | HTTPS works on S3 without CloudFront | TRUE for `<bucket>.s3.af-south-1.amazonaws.com` (UNVERIFIED by probe) | The bucket name must have no dots, or the AWS certificate does not match. Add a policy that denies non-HTTPS reads |
| 6 | No WAF on S3 | TRUE (UNVERIFIED by probe) | No per-IP limit and no 429 either |
| 7 | "Only brake: remove public access" | **FALSE** | A bucket-policy Deny on `aws:SourceIp` stops chosen addresses only (403). Blunt behind carrier NAT, but it is a brake. Removing public access is the last brake, not the only one |
| 8 | Cost runaway has no brake | PARTLY TRUE | No spend cap exists in AWS for either design; budgets only alert. v2's brake is the WAF rule. Public S3 needs S3 request metrics (off by default) for a bytes alarm within minutes. My figure: 1 Gbit/s for a day is about 10.8 TB, about 1,600 USD from af-south-1 (UNVERIFIED price) |
| 9 | S3 egress costs more than CloudFront | LIKELY TRUE, UNVERIFIED | Also ask DevOps about CloudFront's free tier and its newer flat-price plans with no overage (UNVERIFIED): they would make v2 the cheaper AND the capped option |
| 10 | Read-after-write with no cache; HEAD, Range, ETag unsigned; eGov-name HTTPS impossible on S3 alone; access logs delayed | TRUE (UNVERIFIED by probe) | Neither engine caches (code). Switch CloudTrail data events on for writes only: reads are about 130 million a month |
| 11 | Both engines follow redirects, incl. HEAD and Range | **Mostly TRUE, stronger than the draft says** | No code switches redirects off (grep today: no `followRedirects`, no `instanceFollowRedirects`); both libraries follow by default. The published `downloadUrl` is `github.com/.../releases/download/<tag>/<apk>` (code: `github_publish.sh:324`), which GitHub answers with a redirect to another host. So every finished GitHub download already did HEAD + ranged GET across a cross-host redirect, in whichever engine ran. UNVERIFIED: which engine the QA phones used; that the other engine keeps the Range header; `HttpURLConnection` does not follow https to http |

## 3. Where public S3 is the better choice, and its minimum guards

| Scenario | Verdict | Why |
|---|---|---|
| QA / dev phones | **Better.** Use it | Few phones, re-installed by hand, so the address is not permanent. No cache makes test runs exact |
| UAT | Acceptable | Same reason, if UAT phones never become PROD phones without a re-install |
| Interim for field phones | **Only behind an eGov address** (section 4). Never with `amazonaws.com` in the APK | Point 4 above: an interim address is permanent |
| Pilot in one state | Same as interim | A pilot's phones become the PROD fleet |
| PROD at full scale | No. v2 stays | No throttle, no seat belt, no control point. Unless section 4 holds AND DevOps refuses CloudFront; then P-b behind the redirect is a defensible PROD floor |

Minimum guards for any public bucket (all UNVERIFIED until probed):

1. P-b only: `s3:GetObject` for everyone on `<channel>/*`, nothing else. No list, no ACLs,
   deny non-HTTPS. A bucket of its own, holding only release files, with the exception
   written down; Block Public Access stays on everywhere else.
2. Policy in version control, second person on every change, and an automatic check that
   fails if anyone but the publisher role can write.
3. Write-once on `apk/*` as a bucket rule, versioning on, no delete right (r2, C5). The
   bucket is never deleted while any APK names it.
4. S3 request metrics on; alarms on bytes per day and 4xx share; r2's outside probe; a
   billing alarm with an owner. Loop runbook: Deny by address first, remove public read last.
5. App rules from v2 unchanged: strict 404/403 on the new URL key, retire manifest, a new
   channel starts with a retire manifest, random channel path, E2 fixed.

## 4. The "eGov address that redirects to the bucket" middle path

**Sound, and better than the draft thinks, on three conditions. It is a trap without them.**

Why it is sound:

- **Only the manifest needs the eGov address.** `downloadUrl` is a full address inside the
  manifest and the app has no same-host rule (code: `update_manifest.dart:61`,
  `digit_installer.dart:157`). So the redirect serves one tiny GET per check; APK bytes
  never touch the ingress; the bucket can change with any release. The draft's worry
  "HEAD + Range across a redirect" does not apply: the manifest fetch is a plain GET through
  `package:http` (code: `digit_installer.dart:112`), and GitHub's `latest/download` already
  proves that path over two redirects.
- **It adds no new permanent address if it is the `BASE_URL` host.** That name is already in
  every APK and already has TLS and an owner. No certificate, no new DNS, no us-east-1.
- **It adds no new outage that matters.** Ingress down means sync is down too; phones
  freeze, as r2's "fail frozen" rule wants.
- **It makes every later step free.** Moving to CloudFront, another region or another
  account is one ingress edit, no bridge release. It also removes the bucket-name takeover
  risk for the manifest (old saved manifests still name the old bucket for the APK; harmless,
  the hash and certificate checks hold).

The three conditions:

1. **Strict 404 first.** A redeploy that drops the ingress rule answers 404. With today's
   rule a 404 ends the lock for a whole state (code: r2 C2). The redirect must not ship
   before "404 on `UPDATE_MANIFEST_URL` = unreachable".
2. **The path is outside login and outside per-IP limits.** Thousands of phones share a few
   carrier addresses; an ingress rate limit would answer 429/503 to honest checks
   (about 50 checks per phone per working day, r2 2.5). UNVERIFIED how eGov's ingress is set.
3. **The rule is owned and tested.** In the same repo as the ingress config, a 302 (not a
   301), target HTTPS, and covered by the outside probe (probe follows the redirect and
   checks the JSON).

Open point that decides it: is `BASE_URL` one eGov domain, or one domain per state owned by
the state? If per state, "eGov can repoint" is only true where eGov runs the ingress.

Trap to name: once the redirect works, nobody will build CloudFront. Decide now whether
"P-b behind the redirect" is the interim or the end state, and write the trigger for v2
(first abuse bill, first need to throttle, or the security team's no).

## 5. Questions for Amit, in plain words

1. **Who would install the first builds that point at this bucket: only our QA and UAT
   phones, or field workers' phones too?** (If only ours, public S3 is fine and simple. If
   field phones, the address must be one eGov can repoint.)
2. **What made you ask: did DevOps say CloudFront is slow or not allowed, is it cost, or
   were you checking the simpler option?** (Each reason has a different best answer; for
   cost, CloudFront may be the cheaper one.)
3. **Is the server address in the app (`BASE_URL`) one eGov domain for all states, or one per
   state, and who can add a small rule to it?** (If eGov can, the app can ask that address
   "where is the manifest", and the storage behind it can change at any time.)
4. **Will eGov's security team allow one bucket that anyone on the internet can read, with a
   written exception?** (If no, the question is closed. Ask before any design work.)
5. **If someone downloads the app in a loop and the bill climbs, who is told, and may that
   person block downloads for everyone for a few hours?** (With public S3 that is the last
   brake; there is no gentle one.)

## 6. Edits the draft needs

Fix the P-c row; replace "only brake" by the two-step brake; add bucket-name takeover and
the Block Public Access seat belt to section 3; rewrite section 4 as "redirect the manifest
only, on the `BASE_URL` host, after strict 404"; add the two missing interims; make
recommendation line 3 a rule: **no field APK ever carries an `amazonaws.com` manifest address.**

Not verified by me: every AWS row (no probe run), prices, the redirect behaviour on a phone,
which engine QA phones used, how eGov's ingress handles limits and login, who owns each
state's domain, the app's targetSdk for the cleartext rule.
