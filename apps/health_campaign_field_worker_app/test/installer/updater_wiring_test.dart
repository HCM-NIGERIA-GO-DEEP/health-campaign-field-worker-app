import 'dart:convert';
import 'dart:io';

import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// `_start` and the side menu cannot run in a test on a computer. The part
/// of `_start` that decides is tested here, the rest is checked in the
/// source text, as in required_update_wiring_test.dart.
void main() {
  // Without comment lines: a line that is switched off does not count. One
  // space for every run of white space, so a reformat changes nothing.
  String source(String path) => File(path)
      .readAsLinesSync()
      .where((line) => !line.trimLeft().startsWith('//'))
      .join(' ')
      .replaceAll(RegExp(r'\s+'), ' ');

  test('the installer reads our own record and asks our own server for the link, with no login', () async {
    const server = 'https://uat.example.org/';
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path.contains('filestore')) {
        return http.Response(
          jsonEncode({
            'fileStoreIds': [
              {'id': 'abc', 'url': 'https://storage.example.org/a?sig=1'},
            ],
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'MdmsRes': {
            'HCM-APP-RELEASE': {
              'LatestRelease': [
                for (final (package, code) in [('org.other.app', 999), ('org.example.hcm', 116)])
                  {
                    'packageName': package,
                    'version': '2.2.$code',
                    'versionCode': code,
                    'downloadUrl': 'filestore:abc',
                    'sha256': 'x',
                    'baseUrl': server,
                    'tenantId': 'ba',
                    'checkIntervalMinutes': 60,
                  },
              ],
            },
          },
        }),
        200,
      );
    });
    Object? minutes;
    final config = AppUpdateController.installerConfigFor(
      baseUrl: server,
      mdmsPath: 'some/_search',
      tenantId: 'ba',
      packageName: 'org.example.hcm',
      onCheckInterval: (value) => minutes = value,
    );
    Future<UpdateState> check(DigitInstallerConfig config) =>
        DigitInstaller(config, httpClient: client).fetchLatest(currentVersionCode: 113, currentVersion: '2.2.113');

    final found = (await check(config) as UpdateAvailable).manifest;
    expect([found.versionCode, minutes], [116, 60]);
    expect('${await config.downloadUrlResolver!(client, found.downloadUrl)}', 'https://storage.example.org/a?sig=1');
    expect([
      for (final r in requests) '${r.method} ${r.url}',
    ], [
      'POST https://uat.example.org/some/_search',
      'GET https://uat.example.org/filestore/v1/files/url?tenantId=ba&fileStoreIds=abc',
    ]);
    expect(requests.first.body, contains('"MdmsCriteria":{"tenantId":"ba"'));
    for (final r in requests) {
      expect('${r.headers} ${r.body}'.toLowerCase(), isNot(anyOf(contains('authorization'), contains('authtoken'))));
    }
    expect([config.manifestUrl, config.headersBuilder, config.reopenAfterInstall], [null, null, true]);

    final otherTenant = AppUpdateController.installerConfigFor(
      baseUrl: server,
      mdmsPath: 'some/_search',
      tenantId: 'kb',
      packageName: 'org.example.hcm',
    );
    expect((await check(otherTenant) as UpdateFailed).reason, isA<IdentityMismatch>());

    // The record names another server than the one this build uses.
    final otherServer = AppUpdateController.installerConfigFor(
      baseUrl: 'https://prod.example.org/',
      mdmsPath: 'some/_search',
      tenantId: 'ba',
      packageName: 'org.example.hcm',
    );
    expect((await check(otherServer) as UpdateFailed).reason, isA<IdentityMismatch>());
  });

  test('the updater starts on Android only', () {
    expect(source('lib/installer/app_update_controller.dart'), contains('if (!isSupported) return;'));
  });

  test('the start hands over the settings of the build and the interval', () {
    final controller = source('lib/installer/app_update_controller.dart');
    for (final part in [
      'baseUrl: envConfig.variables.baseUrl,',
      'mdmsPath: envConfig.variables.mdmsApiPath,',
      'tenantId: envConfig.variables.tenantId,',
      'packageName: info.packageName,',
      'onCheckInterval: setCheckInterval,',
    ]) {
      expect(controller, contains(part));
    }
  });

  test('the start deletes old files and listens for the end of a sync', () {
    expect(
      source('lib/installer/app_update_controller.dart'),
      contains('await _attach(installer, info); '
          'unawaited(deleteStaleDownloads()); '
          "FlutterBackgroundService().on('serviceRunning').listen(onServiceRunning); }"),
    );
  });

  test('the card is on Home', () {
    expect(source('lib/pages/home.dart'), contains('InstallerCard(onSyncNow: () => attemptSyncUp(context)),'));
  });

  test('the menu entry is there on every Android phone', () {
    expect(source('lib/pages/authenticated.dart'),
        contains("if (AppUpdateController.isSupported) SidebarItem( title: 'Check for updates',"));
  });

  test('the message of the menu has its own colour, its capitals and room for its second sentence', () {
    expect(
      source('lib/installer/installer_card.dart'),
      contains('message: menuCheckMessage(outcome, controller), '
          'type: menuToastTypeOf(outcome, controller), '
          'sentenceCaseEnabled: false, '
          'digitToastThemeData: const DigitToastThemeData(maxLine: 4), );'),
    );
  });

  test('nothing of the GitHub updater is left in the app', () {
    final files = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart')) file,
    ];
    expect(files.length, greaterThan(100), reason: 'the whole app is read');
    final left = [
      for (final file in files)
        if (RegExp('UPDATE_RELEASE_REPO|updateReleaseRepo|[gG]ithub(Re|Token|Manifest)|api.github.com|installer_config.dart')
            .hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(left, isEmpty);
  });
}
