import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xiyuan_pocket/services/android_update_service.dart';

void main() {
  final payload = utf8.encode('synthetic arm64 APK fixture');
  final digest = sha256.convert(payload);
  final manifest = {
    'abi': 'arm64-v8a',
    'apk': 'app-release.apk',
    'version': '1.1.0',
    'versionCode': 8,
    'sha256': digest.toString().toUpperCase(),
  };

  test('校验清单只接受完整匹配的 SHA-256', () {
    final parsed = AndroidReleaseManifest.parse(manifest);
    expect(parsed.buildNumber, 8);
    expect(parsed.matchesDigest(digest), isTrue);
    expect(parsed.matchesDigest(sha256.convert([1, 2, 3])), isFalse);
  });

  test('x86 APK、非法构建号和不完整哈希会被拒绝', () {
    for (final invalid in [
      {'abi': 'x86_64'},
      {'versionCode': 0},
      {'sha256': 'not-an-apk'},
      {'apk': '../different-app.apk'},
    ]) {
      expect(() => AndroidReleaseManifest.parse({...manifest, ...invalid}),
          throwsFormatException);
    }
  });

  const repo = 'local-fixture/xiyuan-fusion';
  const assetBase = 'https://github.com/$repo/releases/download/v1.1.0';
  const releaseApi = 'https://api.github.com/repos/$repo/releases/latest';
  MockClient release({String apk = '$assetBase/app-release.apk'}) =>
      MockClient((request) async {
        if (request.url.toString() == releaseApi) {
          return http.Response(
              jsonEncode({
                'assets': [
                  {
                    'name': 'android-arm64.json',
                    'browser_download_url': '$assetBase/android-arm64.json'
                  },
                  {'name': 'app-release.apk', 'browser_download_url': apk},
                ]
              }),
              200);
        }
        if (request.url.toString() == '$assetBase/android-arm64.json') {
          return http.Response('', 302, headers: {
            'location':
                'https://release-assets.githubusercontent.com/local-fixture'
          });
        }
        expect(request.url.host, 'release-assets.githubusercontent.com');
        return http.Response(jsonEncode(manifest), 200);
      });

  test('本地模拟只为较高构建号选择本融合仓的 APK', () async {
    final client = release();
    addTearDown(client.close);
    final next = await AndroidUpdateService.lookup(client,
        repository: repo, installedBuildNumber: 7);
    expect(next?.manifest.buildNumber, 8);
    expect(next?.apk, Uri.parse('$assetBase/app-release.apk'));
    expect(
        await AndroidUpdateService.lookup(client,
            repository: repo, installedBuildNumber: 8),
        isNull);
  });

  test('本地模拟拒绝跨仓库 APK', () async {
    final client = release(
        apk:
            'https://github.com/unrelated/pocket/releases/download/v1.1.0/app-release.apk');
    addTearDown(client.close);
    await expectLater(
        AndroidUpdateService.lookup(client,
            repository: repo, installedBuildNumber: 7),
        throwsFormatException);
  });
}
