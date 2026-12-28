# App updates through the DIGIT server

The app updates itself from the DIGIT server that it was built for. How to publish: [Publish an update](../release/PUBLISH.md).
Why Home can be locked, and what the app does step by step: [Required update](required-update.md).

```text
 PUBLISHER                      DIGIT SERVER                      PHONE
 filestore_publish.sh
   upload the APK ------------> file service --> storage
   change the record ---------> MDMS: the release record <------- 1 is there a release for me?
   read both as a phone does    file service <------------------- 2 a link for the file, please
                                storage ------------------------> 3 download
                                                                  4 check the file, install
```

- **Publisher:** `tools/release/filestore_publish.sh` starts the small Dart program in `tools/app_release`.
- **Phone:** the server is asked in `lib/installer/` of the app. The download and the install are in `packages/digit_installer`
  and `packages/digit_downloader`.

## The release record

One record for each app and tenant, in the MDMS schema `HCM-APP-RELEASE.LatestRelease`
([the file](../../tools/release/latest-release.schema.json)).

| Field | Meaning |
| --- | --- |
| `packageName` * | The Android package. The phone takes the record with its own package |
| `version` *, `versionCode` * | As in the APK. `retired` and `0` when the release was stopped |
| `highestVersionCode` | The highest number that was ever published. It never goes down. Only the publisher reads it |
| `downloadUrl` * | `filestore:<file id>`, or an `https://…` address |
| `sha256` *, `size` | Of the APK. The phone compares the checksum before it installs |
| `baseUrl` *, `tenantId` * | The server and the tenant of the APK. A phone follows only its own |
| `publishedCertSha256` | The signing key of the APK. Only the publisher reads it |
| `signingCertSha256` | Never written: the publisher takes it out. But phones follow it. If it is not the signing key of the APK, a phone refuses the downloaded APK, until the record is corrected |
| `releaseNotes` | The text on the card |
| `requiredBelowVersionCode` | Apps below this number must update |
| `lockHome` | Lock Home on those apps |
| `checkIntervalMinutes` | Minutes between two checks in the background: 10 (without it) to 120 |

\* The schema needs these fields. The publisher takes care of the others.

**Fields are only added.** None is renamed, removed, or gets another meaning, because old apps read them for years. Phones
ignore a field that they do not know. The schema allows more fields, and it cannot be changed after it was created.

## When the card and the Home lock change

| The phone reads | A release is on the card, or locks Home | Nothing is shown |
| --- | --- | --- |
| Another release above the installed app, newer or older than the shown one | Card and lock follow it | It is shown |
| The same release with another lock, requirement, address or notes | Card and lock follow it. A finished file stays | It is shown |
| A stopped release, or one that is not above the installed app | The card closes, the lock ends | Nothing |
| No record, or 404 | **Nothing changes** | Nothing |
| A record of another server or tenant | **Nothing changes** | Nothing |
| Any other error, no answer, an answer that is not readable, or two records | **Nothing changes** | Nothing |

- So a lock ends only through a readable record of the own server, or when the new version is installed. There is one more
  case: the phone refuses the downloaded APK. Then Home unlocks on that phone.
- A download or an install that runs is not interrupted. Its next step asks the server again.
- The code is `cardChangeFor` in `lib/installer/update_decisions.dart` of the app.

## What can never change

These are inside each APK, so phones in the field go on using them:

- the schema `HCM-APP-RELEASE.LatestRelease`, and `packageName` as the name of an app in it
- `filestore:` at the start of `downloadUrl`
- the two paths: `/mdms-v2/v1/_search` (or the `MDMS_API_PATH` of the APK) and `/filestore/v1/files/url`
- the server, the tenant and the signing key

Does a name, a path or an address have to change? Then the old one must go on working until every phone has an app with
the new one.

## Try it on a computer

`cd tools/app_release && dart test` publishes, unlocks, stops and checks releases on a pretend server on the same computer:
`test/support/fake_digit_server.dart`. Start with "the steps in order" in `test/commands_test.dart`.
