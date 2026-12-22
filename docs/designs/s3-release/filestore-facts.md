# Fact pack: using DIGIT filestore for in-app update releases (2026-12-22)

Question from Amit: "Can we use filestore, which is already there? Will it solve issues and
reduce complexity?" Context: the proposed design is `s3-update-hosting.md` in this folder
(public-read S3 bucket per state, manifest address in `.env`, `movedTo`, D1-D3 decided).
Filestore was rejected earlier as Alternative D with partly wrong reasons; re-check it here.

SENSITIVE: section 3 describes possible security gaps in a live deployment. Do not copy it
into the shareable design document; it goes to DevOps/security privately.

## 1. Filestore code (local upstream source, DIGIT-Dev-master core-services/egov-filestore)

Caveat: Nigeria runs image `egovio/egov-filestore:master-filestore-fix-5e0acbc`; the local
source may differ from what is deployed (UNVERIFIED).

- `GET /filestore/v1/files/id?tenantId=&fileStoreId=` (`StorageController.java:55-70`):
  `storageService.retrieve` -> `MinioRepository.read` (`:195-220`) calls
  `minioClient.getObject(bucket, fileName, f.getName())`, i.e. it DOWNLOADS THE WHOLE OBJECT
  from S3 to the pod's local disk under a file named after the fileStoreId, then returns a
  `FileSystemResource`. Response: 200 with Content-Disposition and Content-Type.
  Spring Boot 2.2.13 / Spring 5.2: a `ResponseEntity<Resource>` that is not an
  InputStreamResource normally gets Range (206) and HEAD support from Spring MVC
  (UNVERIFIED for this service). Every request (each HEAD and each ranged chunk) repeats the
  full S3 copy to disk. Two requests for the same id write the same local file name
  (possible race; UNVERIFIED). Temp files are not deleted in this method.
- `GET /filestore/v1/files/url?tenantId=&fileStoreIds=` (`:118-136`): returns presigned S3
  GET links (`MinioRepository.getSignedUrl`); expiry `presigned.url.expiry.time.in.secs`
  default 86400 s (Nigeria value not checked). Presigned GET links are method-bound (HEAD
  likely 403, UNVERIFIED) and expire; with pod role credentials they may expire earlier.
- `POST /filestore/v1/files` (`:95-106`): multipart upload with tenantId, module, optional
  tag; a new random fileStoreId per upload; no overwrite, no stable name. Validation in
  `StorageValidator.java` against `allowed-file-formats-map` (extension + Tika MIME).
- `GET /filestore/v1/files/tag?tenantId=&tag=` (`:87-93`): returns ALL files stored with that
  tag for the tenant (`findByTagAndTenantId`), no ordering guarantee in the query.
- No delete endpoint in the controller.

## 2. Nigeria deployment config (Nigeria-DevOps commit 7e191a995, non-secret values only)

- One fixed S3 bucket for all files of a deployment (`is-bucket-fixed: true`), minio
  disabled, region af-south-1. Central PROD deployment serves most states; kebbi-azm and
  chad-prod standalone.
- `SPRING_SERVLET_MULTIPART_MAX_FILE_SIZE: 150MB` (chart values) -> a 67 MB APK fits.
- `allowed-file-formats-map` (bauchi-central-prd.yaml): jpg, png, pdf, docx, xlsx, csv,
  zip, geojson... NO apk. Adding apk is a config change per deployment (DevOps).
- Filestore HPA maxReplicas 5 (chart).
- Gateway in use: `gateway` (spring cloud, HPA 4-8 replicas); `zuul` replicas 0 in
  bauchi-central-prd.

## 3. Access rules in the active gateway (bauchi-central-prd.yaml lines ~980-981, ~1003-1004)

- `/filestore/v1/files/url` is in `egov-open-endpoints-whitelist` (no login at all).
- `/filestore/v1/files/id`, `/filestore/v1/files` (UPLOAD) and `/filestore/v1/files/tag...`
  are in `egov-mixed-mode-endpoints-whitelist` (login optional).
- The chart default puts all four in the open list.
- So: anyone who knows tenantId + fileStoreId can download or get a signed link without a
  login, and anonymous UPLOAD may be possible (UNVERIFIED; needs a probe by DevOps/security,
  privately). The app's signature download (`lib/utils/download_image.dart:12`) already
  relies on `/files/id` without a token.

## 4. What the app needs from any host (from s3-update-hosting.md)

- A stable manifest address that outlives the oldest APK, read before the APK.
- Resumable download: HEAD + parallel `Range` GETs; status checks (E2-E4 planned).
- Lock safety: a missing/wrong manifest must freeze, never unlock (A2, A3).
- No login dependency (expired sessions must still take a required update).
- Load: 4,000-5,000 phones per state, ~67 MB, ~335 GB per state per release, ~30 manifest
  reads/s peak; several states share the central deployment.
- Named, narrow, logged write access; write-once APKs; retire; register.

## 5. Corrections after council review (2026-12-22, checked)

- Signed-link expiry on central PROD is 3600 s (1 hour): `filestore-url-validity: 3600`
  (bauchi-central-prd.yaml:243), not the 24 h upstream default.
- Central filestore: 2 replicas, HPA max 5, CPU limit 500m, memory 1Gi
  (bauchi-central-prd.yaml:228-249).
- The active gateway lists `/filestore/v1/files/tagso` (a typo), not `/files/tag`, so the tag
  lookup probably needs a login (UNVERIFIED; Opus).
- `zip` is allowed with `application/zip` (bauchi-central-prd.yaml:241), so an APK uploaded
  as `.zip` might pass the format check (UNVERIFIED; Opus).
- Upload records no uploader (`createdBy` commented out, `ArtifactRepository.java:64-67`), and
  `/files/url` signs a link for any fileStoreId with no owner check (Opus).
- Council files: council-fs-opus.md, council-fs-sonnet.md, advisor-fs-fable.md. Verdict of all
  three: filestore does not reduce complexity; it cannot hold the manifest (no stable name);
  `/files/id` cannot carry 67 MB to thousands of phones; `/files/url` is workable for the APK
  only, with downloader changes and 1-hour links.
