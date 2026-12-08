import 'package:flutter_dotenv/flutter_dotenv.dart' show Parser;

/// What Android says about an APK file or the installed app: the values an
/// update must share with the app it replaces.
class PackageIdentity {
  const PackageIdentity({
    required this.packageName,
    required this.versionCode,
    required this.signingCertSha256,
    this.env,
  });

  final String packageName;
  final int versionCode;

  /// Lowercase hex, no separators. Null when Android returned no signer.
  final String? signingCertSha256;

  /// The APK's bundled Flutter `.env` (`assets/flutter_assets/.env`), parsed.
  /// Null for the installed app, and for an APK without that file.
  final Map<String, String>? env;

  static PackageIdentity? fromMap(Map<Object?, Object?>? map) {
    final packageName = map?['packageName'];
    final versionCode = map?['versionCode'];
    if (packageName is! String || versionCode is! int) return null;
    final cert = map?['signingCertSha256'];
    final env = map?['flutterEnv'];
    return PackageIdentity(
      packageName: packageName,
      versionCode: versionCode,
      signingCertSha256: cert is String ? cert : null,
      env: env is String ? parseDotEnv(env) : null,
    );
  }
}

/// Values of a `.env` file, read the way the app reads its own .env
/// (flutter_dotenv: comments, quotes and `export` handled the same).
Map<String, String> parseDotEnv(String text) => const Parser().parse(text.split('\n'));
