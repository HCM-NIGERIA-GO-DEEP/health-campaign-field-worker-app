## Unreleased

* `DigitInstallerConfig.manifestLoader` and `downloadUrlResolver`: read the
  release from any place, and ask for the download address at every start.
  Give exactly one of `manifestUrl` and `manifestLoader`.
* Server and tenant are compared before the version. A release for another
  server is refused, also when it is not newer.
* `download()` emits `UpdateInitializing` at once and then always ends in a
  state, never in an exception.
* A download of a release that was replaced meanwhile never becomes the file
  of the new release. It ends with `UserCancelled`.
* No web address in a failure text. `NetworkFailure.cause` is no longer set,
  and `UnknownFailure.error` of a network or download failure is a `String`.
* A failed secure connection (`TlsException`) is a `NetworkFailure`.
* `UpdateManifest.fromJson`: a wrong type in `size`, `releaseNotes` or
  `mandatory` counts as "not set". `sha256` may hold only letters, digits and
  `-`.

## 0.1.0

* Initial release: Android `PackageInstaller` Session API installs (real-time
  progress, optional silent mode for Device-Owner/MDM apps), a Dart 3
  sealed-class update-lifecycle state machine, custom-header auth, SHA-256
  checksum + APK signature + TLS-pin verification (via `digit_downloader`), and
  no dependency on Google Play Store or Play Services.
