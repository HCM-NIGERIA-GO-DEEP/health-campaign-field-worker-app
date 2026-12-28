import 'package:digit_downloader/digit_downloader.dart'
    show BackgroundDownloadMode, CertificatePinSet, FreeSpaceRule;
import 'package:http/http.dart' as http;

import 'install_mode.dart';

/// Reads the newest release and returns it in the JSON shape of
/// [UpdateManifest], or null when no release is published.
typedef ManifestLoader = Future<Map<String, dynamic>?> Function(http.Client client);

/// Returns the address to download now for a release's `downloadUrl`.
typedef DownloadUrlResolver = Future<Uri> Function(http.Client client, Uri downloadUrl);

/// Configuration for a [DigitInstaller] instance.
///
/// Deliberately host-agnostic: [manifestUrl] can point at anything that
/// serves the manifest JSON shape, and a [manifestLoader] can read it from
/// any other place — hosting-specific details (addresses, names, tokens)
/// belong in the consuming app, never hardcoded here.
class DigitInstallerConfig {
  const DigitInstallerConfig({
    this.manifestUrl,
    this.manifestLoader,
    this.downloadUrlResolver,
    this.headersBuilder,
    this.certificatePins,
    this.installMode = InstallMode.consumerConfirm,
    this.chunkCount = 4,
    this.minChunkSize = 1024 * 1024,
    this.maxRetriesPerChunk = 3,
    this.reopenAfterInstall = false,
    this.backgroundDownloadMode = BackgroundDownloadMode.systemManaged,
    this.expectedBaseUrl,
    this.expectedTenantId,
    this.checkTimeout = const Duration(seconds: 15),
    this.freeSpaceRule = defaultFreeSpaceRule,
  }) : assert(
         (manifestUrl == null) != (manifestLoader == null),
         'Give exactly one of manifestUrl and manifestLoader',
       );

  /// Two copies of the APK (the download, and Android's copy in its install
  /// session) plus 100 MB left for the app's own data.
  static const defaultFreeSpaceRule =
      FreeSpaceRule(fileCopies: 2, extraBytes: 100 * 1024 * 1024);

  /// Free storage a download needs before it starts; null skips the check.
  /// Read only by the Android background download engine.
  final FreeSpaceRule? freeSpaceRule;

  /// How long a manifest fetch may take, and how long [downloadUrlResolver]
  /// may take. Without a limit, a connection with no data (weak signal, wifi
  /// without internet) keeps the check running for minutes. Ends in a
  /// `NetworkFailure` without a status code. It ends the waiting, not the
  /// request: a late answer is dropped.
  final Duration checkTimeout;

  /// Where the manifest is. Give this or [manifestLoader], never both.
  final Uri? manifestUrl;

  /// Reads the manifest instead of a GET to [manifestUrl]. An
  /// `UpdateFailure` that it throws is shown as it is, so its text must not
  /// hold an address that nobody may see.
  final ManifestLoader? manifestLoader;

  /// Asked at every start of a download, also when the file is already
  /// complete, so a short-lived signed link is always a new one. Without it,
  /// the release's own `downloadUrl` is used. A failure that it throws is
  /// treated as in [manifestLoader].
  final DownloadUrlResolver? downloadUrlResolver;

  /// Rebuilt on every request, so short-lived bearer tokens stay fresh.
  /// Applies to both the fetch from [manifestUrl] and the APK download, but
  /// not to [manifestLoader] and [downloadUrlResolver]. Leave it out when the
  /// download address is a signed link: the storage can refuse a second login.
  final Future<Map<String, String>> Function()? headersBuilder;

  final CertificatePinSet? certificatePins;

  final InstallMode installMode;

  final int chunkCount;
  final int minChunkSize;
  final int maxRetriesPerChunk;

  /// Android: installing an update over the running app always kills its
  /// process — the OS won't let new code load into a live process. When
  /// `true`, a static receiver for `ACTION_MY_PACKAGE_REPLACED` picks this
  /// up once the update finishes (nothing Dart- or Kotlin-side survives
  /// the process kill to do it directly) and shows a "tap to reopen"
  /// notification — not an automatic relaunch: Android blocks starting an
  /// Activity from a background receiver, so a notification the user taps
  /// is the only mechanism that actually works. On API 33+ this also
  /// prompts for `POST_NOTIFICATIONS` (best-effort — a decline just means
  /// no notification, [install] still proceeds) right before installing.
  /// `false` by default: leaving the user on the home screen after an
  /// update is a legitimate choice too, so this is opt-in rather than
  /// automatic. No effect on platforms other than Android.
  final bool reopenAfterInstall;

  /// Whether the update download needs to survive the app being
  /// backgrounded ([BackgroundDownloadMode.appLifecycle], the default) or
  /// fully killed ([BackgroundDownloadMode.systemManaged], which also
  /// shows a live progress notification). Passed straight through to the
  /// underlying `digit_downloader` request.
  final BackgroundDownloadMode backgroundDownloadMode;

  /// When set, a manifest is refused unless its `baseUrl` is this value,
  /// so a build never installs an APK made for another server. Compared
  /// trimmed, without trailing '/', case-insensitive. A manifest without
  /// `baseUrl` is refused too.
  final String? expectedBaseUrl;

  /// Same as [expectedBaseUrl], for the manifest's `tenantId`.
  final String? expectedTenantId;
}
