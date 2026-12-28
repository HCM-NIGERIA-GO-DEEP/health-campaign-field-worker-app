## Unreleased

* Dart and Android send no HEAD request any more: the first request is a `GET`
  for one byte, so links that are signed for `GET` work.
* An unexpected first answer (an error status, a web page, no usable size)
  ends the download and keeps the partial file.
* A dropped chunk continues after its last byte, and each byte counts once.
* A 4xx answer, except 408 and 429, ends the download at once.
* The Android service saves in the folder where the Dart side looks.
* No address in a failure text.

## 0.1.0

* Initial release: chunked HTTP Range downloads, pause/resume across app
  restarts via `just_storage`-backed snapshots, streaming SHA-256 checksum
  verification, and TLS certificate pinning.
