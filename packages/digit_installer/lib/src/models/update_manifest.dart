/// Describes an available update. This is the JSON shape `digit_installer`
/// expects at [DigitInstallerConfig.manifestUrl] and from
/// [DigitInstallerConfig.manifestLoader], wherever the releases are kept.
class UpdateManifest {
  const UpdateManifest({
    required this.version,
    required this.versionCode,
    required this.downloadUrl,
    required this.sha256,
    this.signingCertSha256,
    this.size,
    this.releaseNotes,
    this.mandatory = false,
    this.requiredBelowVersionCode,
    this.lockHome = false,
    this.baseUrl,
    this.tenantId,
  });

  /// Human-readable version, e.g. `"1.4.0"`.
  final String version;

  /// Monotonically increasing build number, compared against the host app's
  /// current version code to decide whether an update is available.
  final int versionCode;

  final Uri downloadUrl;

  /// Expected SHA-256 of the downloaded APK, verified before install. Also a
  /// part of the file's name, so [UpdateManifest.fromJson] reads only
  /// letters, digits and '-'.
  final String sha256;

  /// Expected SHA-256 of the APK's signing certificate. When present, this is
  /// checked against the new APK (and optionally the currently-installed
  /// app) before a PackageInstaller session is created. Optional because not
  /// every deployment pins a signing certificate.
  final String? signingCertSha256;

  final int? size;

  final String? releaseNotes;

  final bool mandatory;

  /// The update is required on every build whose version code is below
  /// this number. Null: not required for anyone.
  final int? requiredBelowVersionCode;

  /// A required release that also locks Home on the builds below
  /// [requiredBelowVersionCode] until they update. On only for JSON `true`.
  final bool lockHome;

  /// The server (`BASE_URL`) and tenant (`TENANT_ID`) the APK is built for.
  /// Checked against [DigitInstallerConfig.expectedBaseUrl] and
  /// [DigitInstallerConfig.expectedTenantId] when the host sets them.
  final String? baseUrl;
  final String? tenantId;

  factory UpdateManifest.fromJson(Map<String, dynamic> json) => UpdateManifest(
    version: json['version'] as String,
    versionCode: json['versionCode'] as int,
    downloadUrl: Uri.parse(json['downloadUrl'] as String),
    sha256: _checksum(json['sha256'] as String),
    signingCertSha256: json['signingCertSha256'] as String?,
    size: _positiveInt(json['size']),
    releaseNotes: _stringOrNull(json['releaseNotes']),
    mandatory: json['mandatory'] == true,
    requiredBelowVersionCode: _positiveInt(json['requiredBelowVersionCode']),
    lockHome: json['lockHome'] == true,
    baseUrl: json['baseUrl'] as String?,
    tenantId: json['tenantId'] as String?,
  );

  /// A wrong type is "not set": a hard cast would make the whole manifest
  /// unreadable and stop every update.
  static int? _positiveInt(Object? raw) => raw is int && raw > 0 ? raw : null;

  static String? _stringOrNull(Object? raw) => raw is String ? raw : null;

  /// In small letters, because both download engines compare it as a text. A person who corrects the record by hand may
  /// have capitals: PowerShell prints them.
  static String _checksum(String raw) => RegExp(r'^[A-Za-z0-9-]+$').hasMatch(raw)
      ? raw.toLowerCase()
      : throw const FormatException('sha256 may hold only letters, digits and "-"');

  Map<String, dynamic> toJson() => {
    'version': version,
    'versionCode': versionCode,
    'downloadUrl': downloadUrl.toString(),
    'sha256': sha256,
    if (signingCertSha256 != null) 'signingCertSha256': signingCertSha256,
    if (size != null) 'size': size,
    if (releaseNotes != null) 'releaseNotes': releaseNotes,
    'mandatory': mandatory,
    if (requiredBelowVersionCode != null)
      'requiredBelowVersionCode': requiredBelowVersionCode,
    if (lockHome) 'lockHome': true,
    if (baseUrl != null) 'baseUrl': baseUrl,
    if (tenantId != null) 'tenantId': tenantId,
  };
}
