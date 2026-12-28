import 'package:app_release/src/release_rules.dart';

const app = 'org.egov.app', cert = '1111111111111111111111111111111111111111111111111111111111111111';
final oldSha = 'a' * 64, newSha = 'b' * 64;

ApkFacts apkWith(
        {int code = 115,
        String? sha,
        String server = 'https://uat.example.org/',
        String tenant = 'ng',
        String package = app,
        String key = cert}) =>
    ApkFacts(
        packageName: package,
        version: '2.2.$code',
        versionCode: code,
        certSha256: key,
        baseUrl: server,
        tenantId: tenant,
        mdmsPath: 'mdms-v2/v1/_search',
        sha256: sha ?? newSha,
        size: 1000);

/// Release 114 is live. [change] adds or replaces fields; a value of [gone] takes the field away.
const gone = Object();
ReleaseRecord live([Map<String, Object?> change = const {}]) => ReleaseRecord({
      'packageName': app,
      'version': '2.2.114',
      'versionCode': 114,
      'highestVersionCode': 114,
      'downloadUrl': 'filestore:old',
      'sha256': oldSha,
      'size': 900,
      'baseUrl': 'https://UAT.example.org',
      'tenantId': 'ng',
      'publishedCertSha256': cert,
      'releaseNotes': 'old notes',
      ...change,
    }..removeWhere((_, v) => v == gone));
