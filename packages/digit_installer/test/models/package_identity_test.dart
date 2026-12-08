import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseDotEnv', () {
    // Shape of the app's real .env: CRLF, quoted values, comment lines,
    // a trailing '/' on BASE_URL.
    const realShape = '# Server\r\n'
        'BASE_URL="https://uat.example.org/"\r\n'
        '#BASE_URL="https://prod.example.org/"\r\n'
        "TENANT_ID='ng'\r\n"
        'UPDATE_RELEASE_REPO=egov/hcm-releases # test repo\r\n'
        '\r\n'
        'TENANT_ID="other"\r\n';

    test('reads values as the app does', () {
      final env = parseDotEnv(realShape);
      expect(env['BASE_URL'], 'https://uat.example.org/');
      expect(env['TENANT_ID'], 'ng', reason: 'the first value of a repeated key wins, as in flutter_dotenv');
      expect(env['UPDATE_RELEASE_REPO'], 'egov/hcm-releases');
    });

    test('a commented-out key is not read', () {
      expect(parseDotEnv('#BASE_URL=https://prod.example.org/\n'), isEmpty);
    });
  });

  group('PackageIdentity.fromMap', () {
    test('parses the APK .env sent by Android', () {
      final identity = PackageIdentity.fromMap({
        'packageName': 'org.egov.app',
        'versionCode': 115,
        'signingCertSha256': 'abc',
        'flutterEnv': 'BASE_URL="https://uat.example.org/"\r\nTENANT_ID="ng"\r\n',
      });
      expect(identity?.env, {'BASE_URL': 'https://uat.example.org/', 'TENANT_ID': 'ng'});
    });

    test('is null when Android sent no package name or version', () {
      expect(PackageIdentity.fromMap(null), isNull);
      expect(PackageIdentity.fromMap({'packageName': 'org.egov.app'}), isNull);
      expect(PackageIdentity.fromMap({'versionCode': 1}), isNull);
    });

    test('has no env or certificate when Android sent none', () {
      final identity = PackageIdentity.fromMap({'packageName': 'org.egov.app', 'versionCode': 1});
      expect(identity?.env, isNull);
      expect(identity?.signingCertSha256, isNull);
    });
  });
}
