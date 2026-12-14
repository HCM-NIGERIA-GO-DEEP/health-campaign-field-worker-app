/// Why an update lifecycle ended in [UpdateFailed]. Sealed so callers can
/// pattern-match exhaustively instead of inspecting error strings.
sealed class UpdateFailure {
  const UpdateFailure();
}

final class NetworkFailure extends UpdateFailure {
  const NetworkFailure(this.message, [this.cause, this.statusCode]);
  final String message;
  final Object? cause;

  /// The HTTP status when the server answered, e.g. 404 when no release is
  /// published. Null when no answer came (offline, timeout).
  final int? statusCode;

  @override
  String toString() => 'NetworkFailure($message)';
}

final class ManifestParseFailure extends UpdateFailure {
  const ManifestParseFailure(this.message);
  final String message;

  @override
  String toString() => 'ManifestParseFailure($message)';
}

final class ChecksumMismatch extends UpdateFailure {
  const ChecksumMismatch({required this.expectedSha256, required this.actualSha256});
  final String expectedSha256;
  final String actualSha256;

  @override
  String toString() => 'ChecksumMismatch(expected: $expectedSha256, actual: $actualSha256)';
}

final class SignatureMismatch extends UpdateFailure {
  const SignatureMismatch({required this.expectedSha256, required this.actualSha256});
  final String? expectedSha256;
  final String actualSha256;

  @override
  String toString() => 'SignatureMismatch(expected: $expectedSha256, actual: $actualSha256)';
}

/// What an [IdentityMismatch] found different.
enum IdentityField {
  /// The manifest names another server than this build's.
  baseUrl,

  /// The manifest names another tenant than this build's.
  tenantId,

  /// The APK is another app.
  packageName,

  /// The APK is signed with another key than the installed app.
  signingCert,

  /// The APK's version code is not the one the manifest announced.
  versionCode,

  /// Android refused to install the APK over the installed app
  /// (PackageInstaller status INVALID, CONFLICT or INCOMPATIBLE: for
  /// example another key, a lower version, or a phone it does not support).
  /// [IdentityMismatch.expected] holds the status, [IdentityMismatch.actual]
  /// Android's message. The same file can never install, so it is final.
  installRefused,
}

/// The update is not for this app on this server. Missing values count as
/// different, so an incomplete manifest or an unreadable APK is refused.
final class IdentityMismatch extends UpdateFailure {
  const IdentityMismatch({required this.field, required this.expected, required this.actual});
  final IdentityField field;
  final String expected;
  final String actual;

  @override
  String toString() => 'IdentityMismatch(${field.name}: expected $expected, actual $actual)';
}

final class CertificatePinningFailure extends UpdateFailure {
  const CertificatePinningFailure(this.host);
  final String host;

  @override
  String toString() => 'CertificatePinningFailure($host)';
}

final class UserCancelled extends UpdateFailure {
  const UserCancelled();

  @override
  String toString() => 'UserCancelled()';
}

/// The user hasn't granted "install unknown apps" for this app (API 26+).
/// Surfaced distinctly from a generic error so the host app can prompt the
/// user via [DigitInstaller.openInstallUnknownAppsSettings] rather than show
/// a cryptic install failure.
final class InstallUnknownAppsNotPermitted extends UpdateFailure {
  const InstallUnknownAppsNotPermitted();

  @override
  String toString() => 'InstallUnknownAppsNotPermitted()';
}

final class UnsupportedPlatform extends UpdateFailure {
  const UnsupportedPlatform({required this.platform, required this.operation});
  final String platform;
  final String operation;

  @override
  String toString() => 'UnsupportedPlatform($operation on $platform)';
}

final class InstallerError extends UpdateFailure {
  const InstallerError({this.nativeStatusCode, required this.message});
  final int? nativeStatusCode;
  final String message;

  @override
  String toString() => 'InstallerError($nativeStatusCode: $message)';
}

/// The device has too little free storage for the update: before the
/// download, while it ran, or while Android installed it. A partial
/// download is already deleted. The numbers are null when not known (an
/// install refused by Android gives none).
final class InsufficientStorage extends UpdateFailure {
  const InsufficientStorage({this.neededBytes, this.availableBytes});
  final int? neededBytes;
  final int? availableBytes;

  @override
  String toString() => 'InsufficientStorage(needed: $neededBytes, available: $availableBytes)';
}

final class DownloadIncomplete extends UpdateFailure {
  const DownloadIncomplete({required this.bytesReceived, required this.totalBytes});
  final int bytesReceived;
  final int totalBytes;

  @override
  String toString() => 'DownloadIncomplete($bytesReceived/$totalBytes)';
}

final class UnknownFailure extends UpdateFailure {
  const UnknownFailure(this.error, [this.stackTrace]);
  final Object error;
  final StackTrace? stackTrace;

  @override
  String toString() => 'UnknownFailure($error)';
}
