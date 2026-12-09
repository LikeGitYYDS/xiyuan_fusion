import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class AndroidReleaseManifest {
  const AndroidReleaseManifest(this.version, this.buildNumber, this.sha256Hex);
  final String version;
  final int buildNumber;
  final String sha256Hex;

  static AndroidReleaseManifest parse(Object? json) {
    if (json is! Map ||
        json['abi'] != 'arm64-v8a' ||
        json['apk'] != 'app-release.apk') {
      throw const FormatException('更新清单与手机版架构不匹配');
    }
    final version = json['version'];
    final build = json['versionCode'];
    final digest = json['sha256'];
    if (version is! String ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
        build is! int ||
        build < 1 ||
        digest is! String ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('更新清单字段无效');
    }
    return AndroidReleaseManifest(version, build, digest.toLowerCase());
  }

  bool matchesDigest(Digest digest) => digest.toString() == sha256Hex;
}

class AndroidUpdateService {
  static const _repo = String.fromEnvironment('XIYUAN_RELEASE_REPOSITORY');
  static const _installer = MethodChannel('xiyuan_pocket/android_update');
  static const _apkName = 'app-release.apk';
  static const _manifestName = 'android-arm64.json';
  static const _maxApkBytes = 120 * 1024 * 1024;
  static bool get isConfigured =>
      RegExp(r'^[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+$').hasMatch(_repo);

  static Future<({AndroidReleaseManifest manifest, Uri apk})?> check() async {
    if (!Platform.isAndroid || !isConfigured) {
      throw StateError('当前安装包尚未配置融合仓发布源');
    }
    final current = await PackageInfo.fromPlatform();
    final installed = int.tryParse(current.buildNumber);
    if (installed == null) throw const FormatException('无法读取当前安装包的构建号');
    final client = http.Client();
    try {
      return await lookup(client,
          repository: _repo, installedBuildNumber: installed);
    } finally {
      client.close();
    }
  }

  static Future<({AndroidReleaseManifest manifest, Uri apk})?> lookup(
      http.Client client,
      {required String repository,
      required int installedBuildNumber}) async {
    final result = await _readJson(client,
        Uri.https('api.github.com', '/repos/$repository/releases/latest'));
    if (result is! Map || result['assets'] is! List) {
      throw const FormatException('发布列表格式无效');
    }
    final assets = (result['assets'] as List).whereType<Map>();
    Uri asset(String name) {
      for (final row in assets) {
        if (row['name'] != name) continue;
        final uri = Uri.tryParse('${row['browser_download_url'] ?? ''}');
        final parts = uri?.pathSegments ?? const [];
        if (uri != null &&
            uri.scheme == 'https' &&
            uri.host == 'github.com' &&
            uri.userInfo.isEmpty &&
            uri.port == 443 &&
            parts.length == 6 &&
            '${parts[0]}/${parts[1]}'.toLowerCase() ==
                repository.toLowerCase() &&
            parts[2] == 'releases' &&
            parts[3] == 'download' &&
            parts.last == name) {
          return uri;
        }
      }
      throw const FormatException('发布页缺少有效的 ARM64 安装包或校验清单');
    }

    final manifest = AndroidReleaseManifest.parse(
        await _readJson(client, asset(_manifestName)));
    return manifest.buildNumber > installedBuildNumber
        ? (manifest: manifest, apk: asset(_apkName))
        : null;
  }

  static Future<Object?> _readJson(http.Client client, Uri url) async {
    final response = await _send(client, url);
    final bytes = BytesBuilder();
    await for (final chunk
        in response.stream.timeout(const Duration(seconds: 20))) {
      if (bytes.length + chunk.length > 512 * 1024) {
        throw const FormatException('更新清单过大');
      }
      bytes.add(chunk);
    }
    return jsonDecode(utf8.decode(bytes.takeBytes()));
  }

  static Future<http.StreamedResponse> _send(
      http.Client client, Uri uri) async {
    for (var i = 0; i < 5; i++) {
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !{
            'api.github.com',
            'github.com',
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com'
          }.contains(uri.host)) {
        throw const FormatException('更新地址不受信任');
      }
      final request = http.Request('GET', uri)..followRedirects = false;
      final response =
          await client.send(request).timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) return response;
      final redirect = response.headers['location'];
      if (response.statusCode >= 300 &&
          response.statusCode < 400 &&
          redirect != null) {
        await response.stream
            .drain<void>()
            .timeout(const Duration(seconds: 10));
        uri = uri.resolve(redirect);
        continue;
      }
      throw HttpException('下载失败（HTTP ${response.statusCode}）');
    }
    throw const HttpException('更新下载重定向次数过多');
  }

  static Future<void> downloadAndInstall(
      AndroidReleaseManifest manifest, Uri apk) async {
    final cache = await getTemporaryDirectory();
    final directory =
        await Directory('${cache.path}/arm64_updates').create(recursive: true);
    final pending =
        File('${directory.path}/${DateTime.now().microsecondsSinceEpoch}.part');
    final verified = File('${directory.path}/app-release.apk');
    final client = http.Client();
    try {
      final response = await _send(client, apk);
      var received = 0;
      final output = pending.openWrite();
      try {
        await for (final chunk
            in response.stream.timeout(const Duration(seconds: 30))) {
          received += chunk.length;
          if (received > _maxApkBytes) throw const FormatException('安装包超过大小上限');
          output.add(chunk);
        }
      } finally {
        await output.close();
      }
      if (!manifest
          .matchesDigest(await sha256.bind(pending.openRead()).first)) {
        throw const FormatException('安装包 SHA-256 校验失败');
      }
      await pending.rename(verified.path);
      final outcome = await _installer.invokeMethod<String>('installVerified');
      if (outcome == 'permission') throw StateError('请允许从本应用安装更新，然后重试');
      if (outcome != 'started') throw const FormatException('系统无法打开安装确认');
    } finally {
      client.close();
      if (await pending.exists()) await pending.delete();
    }
  }
}
