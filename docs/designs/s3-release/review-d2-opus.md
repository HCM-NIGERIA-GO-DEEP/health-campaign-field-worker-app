# Review d2 (Opus, adversarial): CUJs + Technical Plan of design_draft.md

Checked against `smc-mc-base-push-apk-updates` @ 76ca7f635. Verdict: 3 Blocker, 10 Major, 10 Minor.

## 1. Code facts
Checked and correct: `digit_installer.dart:127` (version check before `:129` targetMismatch), `app_update_controller.dart:508`
(`if (!isGithubReleaseHostConfigured) return`), `authenticated.dart:653`, `update_decisions.dart:75-92` (repo key), test `:2734`,
`digit_downloader.dart:135-138` (HEAD status never read), `chunk_worker.dart:40-79` and `BackgroundDownloadService.kt:615-631`
(a retry restarts at the chunk's first `position` after `onBytes` has already counted the bytes), `github_publish.sh:332`
(`publishedCertSha256`). Nothing imports `releases_page.dart`. Small corrections:
- **Minor. `:754`** is inside `openInstallConfirmation` (starts at :751). Also, it ignores the server only for a required update while
  the block is on. *Fix:* cite :751-758.
- **Minor. E2 understates the Dart side.** When the content-length is wrong, `canResume` is false, and the code then opens the file with
  `FileMode.write` and truncates it to the error page's length (`digit_downloader.dart:~176`). The partial file is always destroyed, not
  "can be". `chunk_worker.dart:63` also accepts **200** for a ranged GET. A proxy that drops `Range` then writes the whole body at the
  chunk's offset, the checksum fails and the full 67 MB is downloaded again. *Fix:* add to E2/E3: on a ranged request, accept only 206,
  except for a single chunk that starts at byte 0.
- **Minor. A1 leaves out `lib/utils/environment_config.dart`** (new `.env` keys: the address and the allowlist), and does not say which key
  wins when an APK has both. *Fix:* if `UPDATE_MANIFEST_URL` is set, it wins and the GitHub key is ignored. Have the script refuse an APK
  that has both.

## 2. App changes vs today's behaviour
- **Blocker. A4 "rebuilds its DigitInstaller" breaks running work.** `_installer` holds `_lastManifest`, `_lastFilePath`, the `updates`
  subscription, and the Android install session that `openInstallConfirmation` and `cancelInstall` act on (:751-764). If a background check
  follows `movedTo` during a download, a required run or an open confirm screen, it orphans all of that. *Fix:* never replace the
  installer. Make `DigitInstallerConfig.manifestUrl` a `Uri Function()`, or pass `fetchLatest(url:)`. Write the saved address only when
  `!_working && !blocked && !_installCalled`. Add a test: a move during a required run keeps the run.
- **Blocker. The lock table (sect. 8) leaves out "refused after download ends the lock"** (`isHomeLocked(refused:)`,
  update_decisions.dart:249-254; test :2746). A hand-uploaded manifest with the correct baseUrl and tenant but an APK signed with another
  key, or built for UAT, is downloaded, refused, and then **unlocks the state**. That breaks Goal 5. *Fix:* decide it and add the row.
  Either a refusal keeps the lock (the phone stays locked until a new publish, which is consistent with A2), or state that this exception
  is accepted. Also make the script re-check the uploaded APK's identity after read-back (sect. 5 step 3).
- **Major. A3 compares only baseUrl and tenant.** Several programmes (SMC, AZM, ITN) may run on one state server and tenant, with
  different packages (UNVERIFIED; ask). In that case another programme's lower-version manifest is still "up to date". *Fix:* the
  phone also compares `manifest.packageName` (the script already writes it) with `PackageInfo.packageName`. Folders are per
  package+env, not per state+env. Add to O6.
- **Major. The cert pin rename (sect. 4) is a latent refusal on old builds.** Today `actual == null` → SignatureMismatch
  (`digit_installer.dart:229-233`). A GitHub bridge manifest that carries `signingCertSha256` turns this on for every field build.
  `apkMismatch` already compares the APK's certificate with the installed app's (:576-579). *Fix:* drop the manifest pin, or write it
  only in S3 manifests after making null tolerant (a new A-item with a test). Never put it in the GitHub bridge manifest.
- **Major. CUJ 4 / Goal 6 "install step asks again and stops"** holds only while the phone is online. Every action re-check needs
  `online` and `same` (:715-729), so `unreachable` is "no install", not "install anyway". That is safe, but CUJ 9 then cannot use a file that
  is already verified. *Question for Amit:* under a lock with S3 down for longer than O19, may a verified file of the required release
  install offline? It would end the lock without passing the APK by hand, but a retire could no longer stop it.
- **Minor. A2 "refused = nothing changes" removes the only signal** (side-menu reason, `_apply` refused branch :1104). *Fix:* keep
  the lock and the saved update, and still log the refusal and show it in the side menu.

## 3. movedTo edge cases
- **Blocker. A move conflicts with the script's address check.** Publish requires the APK's `UPDATE_MANIFEST_URL` to equal the folder,
  but Move step 1 "full publish" of the *current* APK (which still names F1) into F2 fails that check. Rebuilding for F2 needs a new
  versionCode, or gives the same versionCode with another sha256, which reads as `replaced` (a new 67 MB download for every phone).
  *Fix:* Move mode copies F1's live manifest, register and APK object into F2 byte for byte. The address check then accepts "APK
  address == F2, or the APK's address carries movedTo to F2".
- **Major. F1's copy goes stale.** CUJ 6 "a phone that refuses the move still sees the same release" holds only at the moment of the move.
  After a retire or N+2 in F2, F1 still offers N+1, perhaps with `lockHome`. Phones that refuse keep installing a retired build.
  *Fix:* the script keeps a list of folders that point here, and every publish or retire to F2 rewrites each pointer
  (copy + movedTo) afterwards. Runbook 4 says so.
- **Major. The allowlist must be known before the move.** CUJ 7 (an old APK after Clear storage) follows only targets listed in *that*
  APK. *Fix:* list whole bucket hosts (any folder; A3 plus the package check guard the rest), put a spare "next" bucket name per state
  on the list now, and say in CUJ 7 that targets added later need a release that carries them first.
- **Major. Undo and loops.** "Undone only by publishing another movedTo" at F2 → F1, while F1 still says → F2, ping-pongs one hop per
  check. *Fix:* undo means rewriting F1 without `movedTo` first, then F2 → F1. When a check meets an address already seen, that check
  is "unreachable". Moved phones whose saved F2 later answers 403 for good (bucket lost or policy broken) cannot be reached by any
  publish. *Question:* allow falling back to the `.env` address after N days of 403, following only its `movedTo` (identity checked)?
- **Minor. Specify the matching**: parse with `Uri`. Require https, an exact lower-case host, no port, user-info, query or fragment,
  and segment-wise prefix matching (entries end in `/`). Reject `.`, `..` and `%2e`/`%2f` segments. Follow only when F1's identity also
  matches. When following, ignore F1's body entirely: F2 unreachable → unreachable (never fall back to F1's copy). Put `downloadUrl` on
  the same list too: a mistyped host then fails before 67 MB is downloaded.
- **Minor. `same` ignores a changed `downloadUrl`.** Same key → no re-adopt unless `_fromSaved` (:1081-1090), so cards and saved updates
  keep F1's APK address. That is fine only while F1's APK is kept, which the plan already requires. State that F1's `apk/` is also never
  deleted.

## 4. AWS claims
- **Major. "Deletion protection" is not an S3 feature.** A bucket-policy Deny on `DeleteBucket` can be removed by the account root
  user. *Fix:* an Organizations SCP that denies `s3:DeleteBucket` and `s3:PutBucketPolicy` on these ARNs, plus an **Object Lock compliance
  sentinel object** (multi-year retention), so the bucket can never be emptied. Mark both UNVERIFIED and add a probe P-9.
- **Major. "Written once" depends on the script being honest.** The publisher can still `PutObject` over `apk/*` by hand. *Fix:* in
  the bucket policy, Deny `s3:PutObject` on `*/apk/*` and `*/releases/*` unless `s3:if-none-match` is `*`, and on `*/manifest.json`
  unless `s3:if-match` is present (UNVERIFIED, add to P-5; the first write of a manifest needs the none-match form).
- **Major. CUJ 8 "block abusing addresses" ignores CGNAT.** Nigerian mobile operators put thousands of phones behind shared IPs, so an
  `aws:SourceIp` deny can lock out a whole area. *Fix:* block only IPs outside mobile-operator ranges, and say so in runbook 7. The bytes
  alarm must be **S3 request metrics `BytesDownloaded`** (1-minute data, per-prefix filter). Billing alarms run only in us-east-1 and
  lag by hours, so on their own they cannot catch a 1 Gbit/s loop in time. "Block everyone" needs a `NotPrincipal`/condition that leaves
  out the publisher and probe roles.
- **Minor.** af-south-1 is an **opt-in region**: confirm it is enabled and that this is the region DevOps will use (O4/O15).
  "Proxies hold it at most one minute" (Goal 13, CUJ 5) is moot over HTTPS: only an intercepting proxy could cache it. Strong
  read-after-write is documented AWS behaviour and is fine to cite. P-2b is right to probe: delete markers versus 403 without
  `ListBucket` is unclear.

## 5. Script gaps
- **Major. The register is per folder.** After a move, F2's `releases/` is empty, so "above the highest" no longer protects. *Fix:*
  Move copies the register, or the register lives in one place per package+env.
- **Minor.** First release: anonymous S3 answers **403**, not 404, for a missing manifest, so `check_against_live`'s
  404/FIRST_RELEASE path never fires. Use the publisher's authenticated HEAD. Drop `check_live_is_newest` (GitHub lag).
  The retire manifest must never carry `requiredBelowVersionCode` or `lockHome`; assert this. A failed step 5 leaves a register entry
  for a release that never went live; document it as harmless. Upload the manifest with an explicit `charset=utf-8`: package:http
  decodes as latin1 without it, which garbles release notes uploaded by hand.

## 6. CUJs vs plan
- **Minor. CUJ 8 contradicts Goal 9.** Goal 9 says "retire first", CUJ 8 says "block first". A retire does nothing against a loop on a
  known APK address. *Fix:* use CUJ 8's order in Goal 9.
- **Minor. CUJ 6 step 2 and sect. 5 Move use different procedures** (copy vs full publish). Make them one, per section 3 above.
