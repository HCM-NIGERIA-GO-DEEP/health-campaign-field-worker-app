/// The tool was used in a wrong way: exit code 2. [text] is a fixed sentence.
class UsageError implements Exception {
  const UsageError(this.text);
  final String text;
}

/// Every value that rests on how the servers behave, each in one place.
class Settings {
  const Settings({
    this.phoneRecordPath = defaultPhoneRecordPath,
    this.uploadBaseUrl,
    this.uploadLimit = const Duration(minutes: 30),
    this.downloadLimit = const Duration(minutes: 30),
    this.requestLimit = const Duration(seconds: 30),
    this.phoneLimit = const Duration(seconds: 15),
    this.readTries = 3,
    this.readRetryPause = const Duration(seconds: 2),
    this.busyPause = const Duration(seconds: 2),
    this.equalReads = 5,
    this.readPause = const Duration(seconds: 3),
    this.lastReadPause = const Duration(seconds: 30),
    this.visibleLimit = const Duration(minutes: 5),
  });

  factory Settings.fromEnvironment(Map<String, String> env) {
    String? value(String name) {
      final text = (env[name] ?? '').trim();
      return text.isEmpty ? null : text;
    }

    final minutes = int.tryParse(value('UPLOAD_MINUTES') ?? '30');
    if (minutes == null || minutes < 1 || minutes > 240) {
      throw const UsageError('UPLOAD_MINUTES must be a whole number from 1 to 240.');
    }
    final upload = value('UPLOAD_BASE_URL');
    if (upload != null && !isServerAddress(upload)) {
      throw const UsageError('UPLOAD_BASE_URL must start with https:// and have no user, "?" or "#".');
    }
    return Settings(
      phoneRecordPath: value('MDMS_API_PATH') ?? defaultPhoneRecordPath,
      uploadBaseUrl: upload == null ? null : Uri.parse(upload),
      uploadLimit: Duration(minutes: minutes),
    );
  }

  /// Where phones read the record. The default of the app. An APK can name another path, and then that one counts.
  final String phoneRecordPath;
  static const defaultPhoneRecordPath = 'mdms-v2/v1/_search';

  /// Another address for the upload only. Null: the server itself.
  final Uri? uploadBaseUrl;

  /// For the whole upload, from connecting to the answer.
  final Duration uploadLimit;

  /// For the whole file.
  final Duration downloadLimit;

  /// For every other request.
  final Duration requestLimit;

  /// What a phone gives the server for the record and for the link: `DigitInstallerConfig.checkTimeout`. With more time
  /// here, `check` would say OK while no phone gets an answer.
  final Duration phoneLimit;

  /// A read is sent this many times in all.
  final int readTries;
  final Duration readRetryPause;

  /// A login, an upload or a change that got 429 is sent again after this pause, [busyTries] times in all.
  final Duration busyPause;
  static const busyTries = 3;

  /// Phones see a change when this many reads, [readPause] apart, and one more after [lastReadPause] show it. The
  /// tool stops looking after [visibleLimit].
  final int equalReads;
  final Duration readPause, lastReadPause, visibleLimit;

  /// The paths of the server.
  static const loginPath = 'user/oauth/token';
  static const searchPath = 'mdms-v2/v2/_search';
  static const createPath = 'mdms-v2/v2/_create/$schemaCode';
  static const updatePath = 'mdms-v2/v2/_update/$schemaCode';
  static const uploadPath = 'filestore/v1/files';
  static const linkPath = 'filestore/v1/files/url';

  /// The name of the record. The storage folder of the files starts with the tenant and [uploadModule].
  static const schemaModule = 'HCM-APP-RELEASE';
  static const schemaMaster = 'LatestRelease';
  static const schemaCode = '$schemaModule.$schemaMaster';
  static const uploadModule = 'hcm-app-release';

  /// The content type that is sent for the APK.
  static const apkType = 'application/vnd.android.package-archive';

  /// The `authorization` header with which the app logs in.
  static const loginClient = 'Basic ZWdvdi11c2VyLWNsaWVudDo=';

  /// The header that carries the login of an upload. An upload has no JSON body for it.
  static const tokenHeader = 'auth-token';
}

/// `https` with a host, or `http` on this computer. Without user, query and fragment. A host with `%` had a sign that no
/// host has, for example a space, and a port above 65535 cannot be opened.
bool isServerAddress(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return false;
  if (uri.host.contains('%') || uri.port < 1 || uri.port > 65535) return false;
  return uri.scheme == 'https' || (uri.scheme == 'http' && (uri.host == '127.0.0.1' || uri.host == 'localhost'));
}

/// [base] and [path] with exactly one slash between them.
Uri join(Uri base, String path) =>
    Uri.parse('${'$base'.replaceFirst(RegExp(r'/+$'), '')}/${path.replaceFirst(RegExp('^/+'), '')}');
