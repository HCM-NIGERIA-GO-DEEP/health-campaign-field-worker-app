# Council (Opus, adversarial): can DIGIT filestore host in-app update releases? (2026-12-22)

Sources read: filestore-facts.md, s3-update-hosting.md, upstream filestore source (FS = `core-services/egov-filestore/src/main/java/org/egov/filestore/`), Nigeria-DevOps 7e191a995 (`bauchi-central-prd.yaml` = BCP, filestore chart `values.yaml`), app/downloader code. Deployed image `master-filestore-fix-5e0acbc` was not read: every code claim is about upstream source (UNVERIFIED for the live pods).

**Corrections to the fact pack (checked):**
- Signed-link life on central is **3600 s**, not 86400 (BCP:243 `filestore-url-validity: 3600`).
- The active gateways (`gateway` BCP:981, `gateway-2` BCP:1004) list `/filestore/v1/files/tagso` (typo), not `/files/tag`. Only `zuul` (BCP:960, replicas 0, BCP:946) lists `/files/tag`. So the tag lookup probably needs a login on central (UNVERIFIED).
- `zip` is allowed with `application/zip` and `application/octet-stream` (BCP:241). An APK is a zip, so "no apk in the allowlist" may not stop an APK uploaded as `.zip` (UNVERIFIED: depends on what Tika reports, `StorageValidator.java:43-59`).
- Upload reads the whole file into a String (`StorageService.java:103`) and keeps it on the artifact; heap is 512 MB (BCP:245). A 67 MB upload is heavy; two at once may run out of memory (UNVERIFIED).
- No uploader is recorded: `createdBy`/`lastModifiedBy` are commented out (`ArtifactRepository.java:64-67`).
- Gateway rate limiting is off (`spring-data-redis-ratelimit-enabled: "false"`, BCP:979 and :1002).

## A. Ways to use filestore

**F1. APK through `BASE_URL/filestore/v1/files/id`.**
- Mechanism: publisher uploads the APK; manifest `downloadUrl` = `<BASE_URL>filestore/v1/files/id?tenantId=..&fileStoreId=..`. Every HEAD and ranged GET goes ingress -> gateway -> filestore pod, which copies the object from S3 to its own disk (`MinioRepository.java:196-221`) and serves it.
- Solves: no new bucket, no public bucket, no new hostname (BASE_URL is already permanent in each APK).
- Breaks: this is Alternative E (stream through the gateway), already rejected because it puts sync at risk. Filestore pods have 0.5 CPU each, max 5 (BCP:229-234, 248), and no Tomcat thread override in the chart, so Spring Boot's default of 200 threads per pod applies (UNVERIFIED): about 1,000 open downloads for ALL central states, against ~20,000 open connections per state at peak (design section 9). Range/HEAD/ETag support through the gateway is UNVERIFIED (Spring 5.2 normally gives 206 and HEAD for a `Resource` body, but no ETag).
- Worst failure: on a required-release morning, filestore and gateway threads fill; signature/image calls and sync slow for every central state. Cold pods copying the same file name at the same time (file named after the fileStoreId, `MinioRepository.java:199,206`) may serve mixed bytes (UNVERIFIED race); phones then fail sha256 and download 67 MB again, which adds load.

**F2. APK through a signed link from the open `/files/url`.**
- Mechanism: manifest carries `fileStoreId` (+ tenant); the phone calls `GET <BASE_URL>filestore/v1/files/url?...` (open endpoint, BCP:980), gets a signed S3 link to the private bucket `ng-central-filestore` (BCP:244), and downloads straight from S3.
- Solves: bytes do not cross the gateway (load as in the S3 design); the bucket stays private, so no "Block Public Access" exception for APKs (O5) is needed.
- Breaks: (1) the downloader's first request is HEAD; a link signed for GET is method-bound, so HEAD is likely 403 (UNVERIFIED) -> downloader change (ranged GET `bytes=0-0` instead). (2) Links die after 1 hour; a 67 MB download on 2G, or a download resumed the next day, needs a fresh link and a resume on 403 -> new app logic. (3) The update channel now depends on an endpoint that is open by accident of gateway config; if security closes it (our own fact pack asks them to look), every central phone loses updates, including locked ones. (4) No per-state bucket: all central states share one bucket, split only by tenant.
- Worst failure: security tightens `/files/url` (a reasonable fix) while a state is Home-locked: the manifest still says "lock", the APK cannot be fetched, the state stays locked until a hand-passed APK (O19).

**F3. Where the manifest lives if filestore holds the APK.**
- **(a) Stays in the public S3 bucket.** Works; every S3 rule (permanent bucket name, policy, delete protection, `movedTo`, register) stays. Only gain: the public bucket holds 1 KB JSON, not 67 MB APKs, so a leaked folder costs nothing. The O5 public-bucket approval is still needed. Worst failure: as today's design.
- **(b) MDMS.** Rejected before as Alternative I (cache refreshed only when empty, per-campaign config, anyone with config rights moves phones, updater depends on what it may repair). Filestore changes none of that. Worst failure: a config editor locks or unlocks a state by mistake.
- **(c) Filestore tag lookup.** `/files/tag` returns every file with that tag, in no set order (`StorageController.java:87-93`, `ArtifactRepository.java:122-125`), and on central probably needs a login (typo above). If upload is anonymous (BCP:981 mixed mode), anyone could add a file with the trusted tag. Worst failure: an injected retire manifest with public identity values (server and tenant are in every APK) ends every lock in a state; the phone cannot tell it apart. Reject.
- **(d) Fixed fileStoreId in `.env`.** Each upload gets a new random UUID (`StorageService.java:96-100`, `IdGeneratorService`) and there is no overwrite or delete, so a fixed id can never point at a newer manifest. Only a hand edit of the filestore DB row could change it, and pods keep a local copy named after the id, so they may serve the old or a mixed file (minio-java 7.0.2 file download behaviour, UNVERIFIED). Reject.

## B. Problem by problem: filestore (best case = F2 for the APK, manifest in public S3) vs the S3 design

| Problem | Verdict | Evidence / reason |
|---|---|---|
| Permanent manifest address | Same | Filestore has no fixed, overwritable name (new UUID per upload, `StorageService.java:96-100`; no overwrite or delete in `StorageController.java`). The manifest must still live in S3 (or MDMS), with the bucket name, D3 hostname and `movedTo` as designed. |
| Permanent APK address | Simpler | `BASE_URL` + tenant + fileStoreId: BASE_URL is already in every APK for sync. |
| Lock safety (A2, A3) | Same, one addition | Filestore answers other codes than S3: an unknown id throws `NOT_FOUND` (`ArtifactRepository.java:104-105`, status UNVERIFIED, likely 400), a read error gives a null resource and a 500 (`StorageController.java:59-66`). A2 must say "any non-200 changes nothing", not a list of codes. |
| No login | Same today, fragile | `/files/url` is open (BCP:980), `/files/id` and upload are mixed mode (BCP:981). These look like gaps security may close; then updates stop. S3 public-read is a deliberate, written exception instead. |
| Resumable download | Worse | F2: HEAD likely 403 on a GET-signed link, link life 1 h (BCP:243), new "fetch a fresh link and resume" logic. F1: Range/HEAD through the gateway UNVERIFIED, no ETag. |
| Load, 4,000-5,000 phones x several states | F2 same, F1 much worse | F2 bytes come straight from S3; one small `/files/url` call per download start crosses the gateway. F1: ~1,000 thread cap for all central states (A, F1), on the sync path. Gateway rate limiting is off (BCP:979, :1002), so nothing sheds load. |
| Write-once APKs | Same | Filestore never overwrites or deletes; S3 gets the same with `If-None-Match` + no delete right. Filestore also cannot retire a leaked APK id: anyone can mint links for it forever. |
| Retire / register | Same | Both are manifest/register features; filestore has nothing for them. Register stays in S3. |
| Named, narrow, logged write access | Worse | Upload is login-optional (BCP:981); no uploader is stored (`ArtifactRepository.java:64-67`); with a login, any role mapped to `/filestore/v1/files` (field users, UNVERIFIED) can upload. S3 design: one named role per state, no delete. |
| Cost and cost brake | Same cost, worse brake | Same af-south-1 egress. The brake becomes a deny on the shared central bucket `ng-central-filestore`, next to every citizen and app file: a riskier change. Byte metrics need a prefix filter on `<tenant>/<module>/` (path from `StorageService.java:171-173`). |
| One bucket per state (Amit) | Lost | All central states share one bucket (BCP:244); kebbi-azm and chad-prod have their own filestore, so publishing differs per deployment. |
| DevOps / security approvals | Mixed | Saves the public-bucket exception only if NO public bucket is needed, which F3 does not allow (the manifest stays in S3). Adds: `apk` in `allowed-file-formats-map` on every deployment (BCP:241) and a written promise that `/files/url` stays open for the life of the oldest APK. |

## C. Security of the open and mixed-mode endpoints for an update channel (PRIVATE: DevOps/security only)

1. **Can anyone upload?** `POST /filestore/v1/files` is mixed mode on both active gateways (BCP:981, :1004), so a request with no token may pass as anonymous (UNVERIFIED). Upload limit 150 MB (chart `values.yaml` env). If true, anyone can put files into the central bucket, at eGov's cost.
2. **Could an upload be trusted by phones?** Only if phones look files up by tag (F3c) or by anything other than an exact fileStoreId taken from a trusted manifest. With F2 + manifest in S3, an uploaded file is never trusted: the id and sha256 come from the manifest, and Android refuses an APK signed with another key. So: never use tags; keep sha256 mandatory.
3. **Can anyone fetch APKs?** Yes, with tenantId (in every APK) + fileStoreId (in the manifest), through `/files/url` (open, BCP:980) or `/files/id` (mixed). This equals the S3 design's "exact link" exposure, but the link cannot be revoked: there is no delete endpoint, and a fresh link can be minted at any time.
4. **Wider issue (not ours, report it):** `/files/url` signs links for any fileStoreId of the tenant, with no module or owner check (`StorageController.java:118-136`). Anyone holding a leaked id of a signature or ID document gets it without a login. Signed links also show the access key id (X-Amz-Credential) of the static key from the `egov-filestore` secret (chart env `AWS_KEY`); the secret itself is not exposed.
5. **Spoofing:** a manifest whose host or fileStoreId an attacker can choose would let them lock, unlock or retire a state (server and tenant are public), never install code. The design's own rules still hold only if the manifest location stays under named, narrow write access.
6. **Our dependence on the gap:** F1/F2 make the update channel depend on endpoints that items 1 and 4 ask security to close. That is the strongest reason against filestore.

## D. Verdict

**Filestore does not reduce complexity or issues overall.** Filestore cannot hold the one thing that must change, the manifest (no stable name, no overwrite). So the S3 bucket, its permanent name, policy, delete protection, `movedTo`, register and publish script all stay. Filestore then only replaces the APK host. F1 brings back the rejected Alternative E (gateway and sync at risk). F2 is workable, but it adds:
- a downloader change (no HEAD);
- logic to refresh links that expire after 1 h;
- a per-deployment allowlist change;
- anonymous, unaudited upload;
- a lifelong dependency on an open endpoint that security should close.

**Hybrid "manifest in S3, APK in filestore via F2":** the only gain is that the public bucket holds only small JSON files, so a leaked folder cannot run up a data bill. The same bill can still be run up through `/files/url`. Worth proposing only if security refuses public APKs but accepts public JSON (O5). Even then, Alternative C-lite (private bucket + CloudFront default name) is cleaner: one host, no expiring links, a narrow write role.

**Fix the design doc either way:** rewrite Alternative D's filestore reasons. The 5 MB limit is wrong for Nigeria (150 MB), "no apk" may be bypassed as `.zip`, and the link life is 3600 s. The real reasons are: no mutable name for the manifest, open-endpoint dependency, shared bucket, no uploader record, and F1 = Alternative E. Keep the security findings out of the shared doc.

**Probes (DevOps/security, on UAT, privately):**
- P-FS1: anonymous `POST /filestore/v1/files` with a small `.txt`: 201 or 401?
- P-FS2: anonymous `GET /filestore/v1/files/tag`: 401/403? (Confirms the `tagso` typo effect.)
- P-FS3: upload a test APK renamed `.zip` with `Content-Type: application/zip`: accepted?
- P-FS4: `/files/url` for a 67 MB file: link host and region (bucket in af-south-1, client set to `s3.amazonaws.com`), HEAD status, `Range` -> 206 + stable ETag, expiry 3600 s.
- P-FS5: `/files/id` through the gateway: HEAD, Range -> 206, ETag, Accept-Ranges; and 50 parallel ranged GETs on a cold pod: same sha256 every time?
- P-FS6: diff the deployed image `master-filestore-fix-5e0acbc` against upstream source.

**Questions for DevOps:**
- Will the open/mixed filestore endpoints stay as they are for the life of the oldest APK (years)? If they might close, filestore is out.
- Does `ng-central-filestore` have any lifecycle or expiry rule that could delete an APK?
- Which roles may call `/filestore/v1/files` with a login? Can uploads be limited to a named publisher?
- Would adding `apk` to `allowed-file-formats-map` be accepted on central, kebbi-azm and chad-prod?
- Is the filestore Tomcat thread count or ingress timeout tuned anywhere outside the chart?
