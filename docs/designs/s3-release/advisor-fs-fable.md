# Advisor (Fable): can filestore host the in-app update? (2026-12-22)

Inputs: `filestore-facts.md`, `s3-update-hosting.md`, local filestore source (upstream master; Nigeria
runs image `master-filestore-fix-5e0acbc`, so every code claim is UNVERIFIED for the deployed build).
Checked in source: `StorageController.java:55-70, 87-106, 118-136`, `MinioRepository.read`,
`application.properties:38, 45, 71`, app `lib/utils/download_image.dart:29-33`. The fact pack holds.
SENSITIVE: part C2 is for DevOps/security only. Do not copy it into the shareable design.

## A. First principles

**One idea decides most of this.** The update has two parts with different trust needs:
- The **manifest** is the control. Whoever can write it can lock, unlock or retire a state. It must have
  a stable address, narrow named writers, and it must answer when everything else is broken.
- The **APK** is only bytes. The phone checks sha256, signing key, package, server and tenant. So the APK
  host does not need to be trusted. It needs range requests, capacity and no login.
Filestore is a poor fit for the first part and an acceptable fit for the second, by one route only.

**What "already there" really buys**
- No Block Public Access exception (O5), which is the one item that "may take weeks". This is the big gain.
- No bucket name that must live for ever (O4, O8, O26) and no bucket-keeping protections.
- No 18+ buckets, publisher IAM roles or scanner findings to manage.
- The host is `baseUrl`, which every APK already depends on for life. DevOps can change what is behind it.
- The gateway can rate-limit and answer 429, which S3 cannot (CUJ 8 gets a softer brake).

**What it costs**
- **No stable name.** Each upload gets a new random `fileStoreId`; nothing can be overwritten or deleted.
  A manifest needs "the same address, new content". Filestore cannot do that. The only lookups are by
  id (a new id per release, so the APK cannot carry it) or by tag (all files, no order, grows for ever).
- **Write access becomes wide.** In S3 the writer is one named role per state. In filestore, upload is
  mixed-mode: every logged-in user, and possibly anyone. With a tag lookup, any of them can add a
  "manifest" and lock or retire a state. Goal 3 is lost unless the manifest is signed (O25) and carries a
  sequence number so an old signed manifest cannot be replayed.
- **It works without login only because of a security gap.** The no-login reads exist because `/files/url`
  is open and `/files/id` is mixed-mode. Security should tighten those (C2). If we build on them, the
  update channel breaks on the day they do, or we become the reason they never do.
- **The update channel depends on the system it may have to repair.** A release that fixes a sync storm,
  a gateway fault or a bad backend deploy must travel through that same gateway, filestore and Postgres.
  S3 fails independently of the cluster; filestore fails together with it.
- **`/files/id` cannot carry the APK.** Each request (HEAD and every ranged chunk) copies the whole 67 MB
  object from S3 to the pod's disk under one shared file name, then streams it through the gateway. With
  4,000-5,000 phones per state and several states on the central deployment, that is the load the design
  already rejected as Alternative E, plus a disk race. Max 5 filestore pods.
- **The presigned route needs downloader changes.** A link signed for GET refuses HEAD; links expire
  (24 h by default, earlier with pod-role credentials); today the downloader treats 403 as final.
- Lost with the bucket: `If-Match` (two publishers), write-once enforcement, versioning (restore the
  previous manifest), `Cache-Control`, per-folder S3 metrics and logs, the manifest-write chat event.
- It breaks the design's own non-goal "no changes to DIGIT backend services": `apk` must be added to the
  allowed formats in every deployment, and whitelist entries become part of the product.

**Hard problems it dissolves:** O5; the permanent bucket name; bucket deletion and name takeover;
`movedTo` and spare folders (mostly, because the address is `baseUrl`); cost-loop abuse (if rate-limited).
**Hard problems it makes worse:** goal 3 (narrow writes), goal 5 (no single mistake unlocks a state),
goal 4 (no half-published release: no atomic replace), goals 12-13 (load, availability), goal 9
(monitoring), and the "no login" rule, which now rests on a whitelist entry instead of a bucket policy.
**Unchanged:** all app lock rules (A2, A3), downloader fixes E2-E4, retire, runbooks, the device matrix.
P-7 also stays for the presigned route, because the bytes still come from `amazonaws.com`.

## B. Three shapes, without ranking

**1. Approved design: public-read S3 bucket per state**
- Mechanism: phone reads `manifest.json` and the APK straight from S3 by exact address.
- Gains: fewest moving parts at run time; independent of the DIGIT cluster; stable name; narrow IAM
  writers; conditional writes; versioning; scales without tuning; lock can be lifted while backend is down.
- Fails when: security refuses or later re-closes public buckets (O5); operators block `amazonaws.com`
  (P-7); the bucket name is lost; a download loop runs up cost (403 brake is final for phones).

**2. Filestore for everything**
- Mechanism: publisher uploads APK and manifest through `POST /filestore/v1/files`. The phone finds the
  manifest by tag (`/files/tag`), or by a pointer kept somewhere else (MDMS, which D1 already rejected),
  then gets the APK by `/files/url` (presigned) or `/files/id` (through the pods).
- Gains: no new AWS resources, no O5, no permanent bucket name, one host, DIGIT tooling the team knows.
- Fails when: anyone who can upload adds a tagged manifest (state locked or retired); security closes
  the open endpoints (updates stop for expired sessions); the backend is down or slow (no retire, no lock
  lift); release-day load hits filestore and Postgres shared with sync; `/files/id` is used for the APK.
  It also needs: signed manifest with a sequence number, "pick the right one" logic over an unordered and
  ever-growing tag list, and the presigned downloader changes. More app work than shape 1, not less.

**3. Hybrid: manifest as in the approved design, APK bytes in filestore by presigned link**
- Mechanism: the small S3 bucket holds only `manifest.json` (about 1 KB, public by exact link). The
  manifest carries the APK's `fileStoreId` and sha256. Before a download the phone asks `/files/url` for
  a fresh link and downloads straight from S3 with range requests. Bytes never pass through the gateway.
- Gains: the control stays stable, narrow-write and independent of the backend, so retire and lock lift
  work when the backend is down. The public bucket can no longer cost money (CUJ 8 and the bytes alarm
  shrink). APKs sit in a private bucket. Anonymous uploads cannot hurt, because the manifest names the id
  and the hash. O5 is asked for a 1 KB JSON only, which is an easier request.
- Fails when: O5 is refused outright (it still needs the exception); the backend or `/files/url` is down
  or closed (required updates cannot download, although locks can still be lifted); links expire mid-
  download and the re-ask logic is wrong; presigned HEAD is refused and the "size by ranged GET" change
  is missing in either engine. Two systems to run, two sets of runbooks, and the endpoint dependency of
  shape 2 for the bytes.
- Variant that keeps everything off public S3: manifest on a fixed DIGIT route (Alternative H). It
  removes O5 fully but puts the control back on the cluster. If O5 is refused, compare it with
  Alternative C-lite (private bucket + CloudFront), which gives a private bucket with no backend dependency.

## C. What DevOps/security must answer or probe

**C1. To decide (can be asked in the open review)**
1. O5 first: is a public-read bucket allowed, and how long does approval take? If "yes, soon", filestore
   buys almost nothing. If "no", is CloudFront on a private bucket allowed?
2. Would security accept a public bucket that holds only a 1 KB JSON per state (shape 3)?
3. Are the filestore gateway rules (which endpoints need a login) planned to change? Would DevOps commit
   to keeping `/files/url` reachable without a login for the life of the oldest APK?
4. Which credentials does filestore sign links with: static keys or a pod role? What is the real maximum
   link life in Nigeria (`presigned.url.expiry.time.in.secs`), on central, kebbi-azm and chad-prod?
5. Probe on UAT with a 67 MB file: does a presigned link answer HEAD (expected 403), a ranged GET with
   206, a stable ETag and `Content-Length`? What does an expired link answer?
6. Probe: does a 67 MB multipart upload pass the ingress and gateway body-size and time limits? (Chart
   says 150 MB for filestore; the ingress and gateway limits are not checked.)
7. Probe `/files/id` on UAT: 206 for ranges or 200? Time and pod disk per request for 67 MB? Are the
   local files ever deleted? What do 50 parallel requests for one id do?
8. Does the deployed image match upstream source for `StorageController` and `MinioRepository`?
9. What can the gateway rate-limit per route, and what would 30-100 `/files/url` or `/files/tag` calls
   per second do to filestore and its database on the shared central deployment on a release morning?
10. Will DevOps add `apk` to `allowed-file-formats-map` in each deployment, and what MIME does Tika report?
11. Can files in filestore be removed or expired at all (no delete endpoint)? Who cleans up old APKs?
12. Does DevOps prefer to own one bucket policy per state, or a permanent whitelist entry in the gateway?

**C2. SENSITIVE: send privately, whatever is decided about updates**
1. `/filestore/v1/files/url` is in the open whitelist: anyone with a tenantId and a fileStoreId gets a
   signed link to that object, with no login. The bucket also holds campaign files and signatures.
2. `POST /filestore/v1/files` is mixed-mode: anonymous upload may be possible (probe from outside, with
   no token). Risks: storage cost, and arbitrary files served from an eGov domain.
3. `/files/tag` is mixed-mode: it lists every file for a tenant and tag without a login. Tags are
   guessable, so this may be a listing of stored files (probe).
4. `/files/id` (and check `/files/metadata`) without a login copies the whole object to pod disk on each
   request, with no cleanup in the method: a cheap way to load the pods.
5. The chart default puts all four endpoints in the open list, so kebbi-azm, chad-prod and any new
   deployment may be more open than central. Check each.
6. The app's signature download uses `/files/id` with no token (`download_image.dart:29-33`), so closing
   these endpoints needs a coordinated app change. That is not a reason to leave them open.

## D. Verdict for the owner

1. Filestore for everything: no. It removes DevOps setup, but it gives the manifest no stable name and
   wide write access, and it makes updates depend on the backend and on endpoints that should be closed.
2. It does not reduce complexity. It moves it from AWS setup (done once, by DevOps) into app code and
   backend config (kept for ever, by us), and it adds work: signing, tag selection, link refresh.
3. The only real gain is skipping the public-bucket exception (O5). So get the O5 answer before anything.
4. If O5 is granted: keep the approved design. Filestore by presigned link stays a possible later home
   for the APK bytes only (shape 3). If O5 is refused: compare C-lite (CloudFront) with shape 3's
   DIGIT-route variant; do not fall back to filestore for the manifest.
5. Send C2 to DevOps/security privately this week. It matters more than the hosting choice.

**The one question for Amit:** "What do you want filestore to remove: the wait for DevOps and security
to approve public buckets, or the amount of work on our side?" It can remove only the first.
