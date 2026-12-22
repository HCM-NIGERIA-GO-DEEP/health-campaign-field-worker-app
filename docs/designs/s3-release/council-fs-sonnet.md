# Council (Sonnet): can DIGIT filestore host the update APK?

Reviewer: Sonnet 5.5, independent. Read: filestore-facts.md, s3-update-hosting.md, filestore source (local upstream), the downloader (Dart + Kotlin), the installer, and Nigeria-DevOps non-secret values. No secrets files opened. UNVERIFIED = I could not test it.

New facts found beyond filestore-facts.md (all from Nigeria-DevOps `bauchi-central-prd.yaml:219-249`, non-secret):
- Central filestore: 2 pods, HPA max 5, CPU limit 500m, memory 1Gi, heap 512m. The pods are small.
- `filestore-url-validity: 3600` -> chart maps it to `PRESIGNED_URL_EXPIRY_TIME_IN_SECS` (`egov-filestore/values.yaml:132-134`). So presigned links last 1 hour in central PROD, not 24 hours (mapping itself UNVERIFIED).
- The deployed image is `master-filestore-fix-5e0acbc`; the local source may differ (UNVERIFIED).

## A. What today's downloader does

Which engine runs: Android uses the Kotlin engine (`BackgroundDownloadMode.systemManaged` is the installer default, `installer_config.dart:22`). The Dart engine is the fallback. Both read the HEAD answer the same way: no status check, `Content-Length`, `ETag`, `Accept-Ranges: bytes` (`digit_downloader.dart:119-122`; `BackgroundDownloadService.kt:415-421`).

### A1. Against `/filestore/v1/files/id`
- **HEAD.** Spring MVC maps HEAD onto the GET handler (`StorageController.java:55`), so the handler runs and the pod copies the whole object from S3 to disk first (`MinioRepository.java:206`). Then Content-Length is set. UNVERIFIED: that Tomcat/gateway pass HEAD cleanly.
- **Headers.** Spring 5.2 sets `Accept-Ranges: bytes` for a `FileSystemResource` and answers a `Range` request with 206 plus `Content-Range`, if the response status is still 200 (my memory of `AbstractMessageConverterMethodProcessor`; UNVERIFIED for this build). Nothing in the controller sets an `ETag`; Spring adds none by default. So `ETag` is most likely absent.
  - Effect of no ETag: `snapshot.etag == etag` is null == null, so resume works on length alone (`digit_downloader.dart:147-151`; `.kt:437-442`). Fine here, because fileStoreIds never change.
- **4 parallel Range GETs.** If 206 comes back, each chunk is written at its offset. Correct.
- **If a 200 comes back for a Range** (a proxy strips `Range`, or Spring skips it): both engines accept 200 (`chunk_worker.dart:63`; `.kt:655`). Each chunk would write the whole file from its own offset, over its neighbours. The result is a corrupt file and a sha256 mismatch. This is design item E4. It must be probed before anything else.
- **Missing id.** `find` throws `CustomException NOT_FOUND` (`ArtifactRepository.java:104`, probably HTTP 400, UNVERIFIED). A `read` that returns null causes an NPE in the controller (`StorageController.java:62`), so HTTP 500. Neither is a 404.
- **Resume after offline.** The same URL works again because the id is permanent. Resume is fine, but every resumed chunk request makes the pod copy 67 MB again.
- **Temp-file race.** The copy goes to a local file named after the fileStoreId. Concurrent requests for the same id share that name. In minio 7.0.2, `getObject(bucket, object, file)` writes `<file>.<etag>.part.minio` and may append to a part file it finds (my memory; UNVERIFIED). Two or more parallel requests on one pod could then corrupt the file. A phone's own HEAD plus 4 chunks arrive at the same moment.

### A2. Against a presigned `/files/url` link
- **HEAD on a GET-signed link.** SigV4 signs the HTTP method, so S3 should answer HEAD with 403 (documented behaviour; not probed here).
  - **Dart engine:** HEAD gives no usable length, so `totalBytes = 0`. The plan is one range `(0,-1)`, and the worker loop `position <= range.end` is false (`chunk_worker.dart:44`). No GET is ever sent. The file is cut to 0 bytes, then fails as a **checksum mismatch** (`digit_downloader.dart:136`, `:178`, `:279`). The error is misleading.
  - **Kotlin engine:** `totalBytes = -1`, the same `(0,-1)` range, but its loop allows `endInclusive < 0` (`.kt:622`). It sends `bytes=0-` and streams the whole file as one chunk. It works, but with no parallel chunks and no resume: `canResume` needs `file.length() == totalBytes`, and `if (!canResume && file.exists()) file.delete()` (`.kt:443`) deletes the partial file.
  - **With the planned E2** ("non-2xx HEAD ends the download"), a presigned link would fail on both engines. The probe would have to change from HEAD to `GET Range: bytes=0-0` (read `Content-Range`).
- **Expiry mid-download.** S3 checks the signature when a request starts, so a stream already open continues. Any later request (a chunk retry, a resume) after 1 hour gets 403. Both engines throw `Unexpected status 403` (`chunk_worker.dart:64`; `.kt:657`), retry 3 times with 300 ms steps, then fail. The controller treats 403 as final.
- **Resume after a day offline.** Impossible with a link stored in a manifest. `manifest.downloadUrl` is fixed text (`update_manifest.dart:61`). The app would have to call `/files/url` again at every start or resume, which is new app logic, and the downloader's start-once model does not have it. After a Kotlin restart the file is deleted anyway (above).
- **S3 side, standard:** ETag, `Accept-Ranges`, `Content-Length`, 206 on Range. UNVERIFIED for this bucket, but ordinary S3.

## B. Load on a release morning (one state, 5,000 phones)

Assumptions (mine): 50% of phones start within the first hour, rural speed of 100-300 KB/s, the 3-retry downloader, no pacing. Central filestore serves several states at once.

- **Request count.** HEAD + 4 chunks = 5 requests per phone, so 25,000 requests per state. Retries and resumes might add 30-50%.
- **S3-to-pod amplification.** Each request copies 67 MB to disk. That is 5 x 67 MB = 335 MB read from S3 per phone, so about 1.7 TB per state per release, against 335 GB actually delivered. The extra 1.7 TB is free if the cluster is in the same region as the bucket and uses a VPC endpoint. If it goes through a NAT, it is charged per GB. UNVERIFIED for this cluster (O15-style question).
- **Thread starvation, the real limit.** Tomcat holds one worker thread per request until the last byte reaches the slow phone. Default is 200 threads per pod.
  - Concurrent phones: 2,500 per hour x about 5 minutes each is about 200 phones, about 800 open chunk streams.
  - Capacity at 2 pods: about 400 threads; at HPA max 5: about 1,000.
  - So the pool is full after about 100 phones at minimum scale. The pool takes 5 pods to survive, and HPA reacts to CPU 80% of 500m over minutes, and a Spring pod needs about a minute to start.
- **Latency loop.** Under load, the S3 copy takes 10+ s on a 500m CPU pod. The Kotlin read timeout is 30 s (`.kt:685`). A timeout means retry, which means another full copy, while the pod's first copy carries on. That is positive feedback.
- **Pod disk.** One file per id, overwritten, so about 67 MB per APK version per pod. Small. But nothing deletes temp files (`MinioRepository.java:196-220`), and failed copies can leave `.part.minio` files. Low risk; worth a `df` check.
- **Gateway.** Bytes flow client -> gateway -> filestore -> client. Roughly 750 Mbit/s for one state over one hour. This is Alternative E in the design, which was rejected for exactly this. The gateway is shared by all states (HPA 4-8).
- **Sync and images.** Image upload (`POST /files`) and signature download use the same filestore pods and the same Tomcat pools. When APK streams fill the threads, uploads queue and time out. The gateway also carries sync for every state. Verdict: a release in one state can hurt sync in other states.
- **Cost.** About the same per GB as S3 egress (EC2/ELB data-out rate), plus the possible NAT charge above. No cheaper.
- **Brake.** There is none. S3 has a bucket-policy brake (CUJ 8); filestore has none, except scaling pods down or blocking at the gateway, which also blocks sync.

By contrast, `/files/url` presigned links move the bytes directly from S3 to the phone. Pods and gateway then carry only a small JSON call per phone. That removes all of B, but brings back all of A2.

## C. Where would the manifest live?

Filestore gives a new random fileStoreId on every upload. There is no overwrite, no stable name, no delete (`StorageController.java:95-106`). Phones need a stable address that outlives the oldest APK. So the manifest cannot be "the file".

- **Option 1, manifest stays on S3 (stable key, overwritten), APK on filestore.** The manifest holds `fileStoreId` and `tenantId`; the app asks `/files/url` at download time.
  - Keeps every lock-safety rule (A2/A3 unchanged, writes by named people only).
  - Does not remove the public bucket and the O5 exception, so the main saving is lost. Only the manifest would be public.
  - APK must be uploaded to each deployment's own filestore (central, kebbi-azm, chad-prod): different ids.
- **Option 2, manifest in filestore, found by tag.** `/files/tag` returns every file with that tag, in no order, with no date (`ArtifactRepository.java:122`, `FileInfo.java`). The app would fetch all of them (each fetch = a 67 MB-style S3 copy for a tiny file) and pick one by a new sequence number inside it. A retire manifest has versionCode 0, so "highest wins" breaks retire.
  - Writers: `/files` upload is in the mixed-mode (login optional) list. If anonymous upload works (UNVERIFIED), anyone can add a higher-sequence manifest with the right public identity (baseUrl, tenant, package) and lock a whole state. That breaks goal 5. It would need a signed manifest (O25) first.
  - Missing/wrong manifest: empty tag list, 400 or 500 would all have to be coded as "freeze". Doable, but it is new code.
- **Option 3, pointer in MDMS or config.** Already rejected as D1 option; it also adds the 1 hour validity problem.
- **Only Option 1 keeps the lock rules with no new app logic.** Options 2 and 3 need new code plus signing.

## D. Verdict

1. **`/files/id` for APK bytes: no.** Five full S3 copies per phone, thread starvation on shared pods, gateway load, an unverified temp-file race, `apk` not in the allowlist (config change in 3 deployments), and a 500 or 400 where the app expects 404/403.
2. **`/files/url` presigned links for APK bytes: possible, but not simpler.** It moves the bytes off the pods and could use the existing private bucket, so no public-bucket exception. But it needs: a new "resolve link at start and at resume" step, a HEAD-to-ranged-GET probe change (E2 redone), handling of 1 h expiry (403 on any retry), one upload per deployment, an `apk` allowlist change, and a manifest host anyway (Option 1). The design's Alternative D already says this; I add the numbers (1 h, not 24 h).
3. **If O5 (public bucket) is refused, prefer Alternative C-lite** (private bucket behind CloudFront default name): no app change, stable address, bytes off the pods. Filestore presign changes more code than that.
4. **Keep the proposed design; update Alternative D** with the facts above, and mark A2/B as numbers from this review, not measured.

## Probes and questions that would settle it

1. `curl -I`, `-r 0-0`, `-r 100-199` on `/files/id` through the gateway, for a 67 MB `.zip` (already allowed, so no config change). Record status, Content-Length, Accept-Ranges, ETag, Content-Range, time to first byte.
2. 5 parallel Range GETs of the same id, 20 times, sha256 of the reassembled file each time (the temp-file race).
3. 50 simulated phones on staging while watching pod CPU, thread count, and the latency of one unrelated sync call and one 200 KB image upload.
4. HEAD and Range GET on a `/files/url` link; read `X-Amz-Expires` (3600?) and the host/region.
5. Privately, DevOps/security: can `POST /files` and `/files/tag` be called with no token on central PROD? Is the cluster in af-south-1, with a VPC S3 endpoint or NAT?
6. Which minio version and which `getObject` behaviour does `master-filestore-fix-5e0acbc` have? Is the gateway response time-out/size limit above 67 MB at slow speeds?
