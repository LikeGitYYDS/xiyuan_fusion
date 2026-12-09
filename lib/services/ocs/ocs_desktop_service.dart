import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ocs_space_store.dart';

/// 随包 OCS Desktop 的运行状态。
class OcsDesktopStatus {
  const OcsDesktopStatus({
    required this.running,
    required this.ready,
    required this.embedded,
    required this.windowFound,
    required this.browserCount,
    required this.componentVersion,
    required this.dataRoot,
    required this.processId,
    required this.exitCode,
    required this.error,
  });

  final bool running;

  /// 原版管理页已经加载完成，可以放进宿主内容区。
  final bool ready;

  /// 已经挂进掌上锡院的原生内容区；false 时可能仍在启动或已切到独立窗口。
  final bool embedded;
  final bool windowFound;
  final int browserCount;
  final String componentVersion;
  final String dataRoot;
  final int processId;
  final int exitCode;
  final String error;

  static const OcsDesktopStatus stopped = OcsDesktopStatus(
    running: false,
    ready: false,
    embedded: false,
    windowFound: false,
    browserCount: 0,
    componentVersion: '',
    dataRoot: '',
    processId: 0,
    exitCode: 0,
    error: '',
  );

  factory OcsDesktopStatus.fromMap(Map<dynamic, dynamic> map) {
    int readInt(String key) {
      final value = map[key];
      return value is num ? value.toInt() : 0;
    }

    String readString(String key) {
      final value = map[key];
      return value is String ? value : '';
    }

    return OcsDesktopStatus(
      running: map['running'] == true,
      ready: map['ready'] == true,
      embedded: map['embedded'] == true,
      windowFound: map['windowFound'] == true,
      browserCount: readInt('browserCount'),
      componentVersion: readString('componentVersion'),
      dataRoot: readString('dataRoot'),
      processId: readInt('processId'),
      exitCode: readInt('exitCode'),
      error: readString('error'),
    );
  }
}

/// `components/ocs-desktop/ocs_build.json` 的只读投影。
class OcsComponentInfo {
  const OcsComponentInfo({
    required this.directory,
    required this.version,
    required this.commit,
    required this.assetSha256,
    required this.chromeVersion,
    required this.patches,
  });

  final String directory;
  final String version;
  final String commit;
  final String assetSha256;
  final String chromeVersion;
  final List<String> patches;

  bool get present => directory.isNotEmpty && version.isNotEmpty;
}

class OcsDesktopException implements Exception {
  const OcsDesktopException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

/// 掌上锡院 ↔ Windows 原生 OCS 宿主的唯一入口。
///
/// 原始管理界面、浏览器环境、脚本与设置都由随包的官方 Electron 客户端负责；
/// 这里只传“组件目录 / 数据目录 / 内容区矩形 / 生命周期”，不转发 OCS 业务命令。
class OcsDesktopService {
  OcsDesktopService._();

  static const MethodChannel _channel =
      MethodChannel('xiyuan_pocket/ocs_desktop');

  static bool get supported => !kIsWeb && Platform.isWindows;

  /// 测试可替换；生产恒为原生通道。
  @visibleForTesting
  static MethodChannel channel = _channel;

  static Directory componentDirectory() {
    final override = Platform.environment['XIYUAN_OCS_COMPONENT_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      return Directory(override.trim());
    }
    final executable = File(Platform.resolvedExecutable).parent.path;
    return Directory(
      '$executable${Platform.pathSeparator}components'
      '${Platform.pathSeparator}ocs-desktop',
    );
  }

  /// 每个教务账号一份 OCS 数据（浏览器环境、脚本、配置、日志）。
  ///
  /// 未登录使用 guest 空间；退出账号时由 `DataWipe` 删除当前空间。
  static Future<Directory> dataDirectory() async {
    final key = await OcsSpace.currentKey();
    final space = await OcsSpace.directoryFor(key);
    return Directory(
      '${space.path}${Platform.pathSeparator}ocs-desktop',
    );
  }

  static Future<OcsComponentInfo> loadComponentInfo() async {
    final directory = componentDirectory();
    final infoFile = File(
      '${directory.path}${Platform.pathSeparator}ocs_build.json',
    );
    if (!await infoFile.exists()) {
      return OcsComponentInfo(
        directory: directory.path,
        version: '',
        commit: '',
        assetSha256: '',
        chromeVersion: '',
        patches: const [],
      );
    }
    try {
      final raw = jsonDecode(await infoFile.readAsString());
      if (raw is! Map) throw const FormatException('组件信息不是对象');
      final patches = raw['patches'];
      return OcsComponentInfo(
        directory: directory.path,
        version: '${raw['version'] ?? ''}',
        commit: '${raw['upstreamCommit'] ?? ''}',
        assetSha256: '${raw['assetSha256'] ?? ''}',
        chromeVersion: '${raw['chromeVersion'] ?? ''}',
        patches:
            patches is List ? patches.whereType<String>().toList() : const [],
      );
    } catch (_) {
      return OcsComponentInfo(
        directory: directory.path,
        version: '',
        commit: '',
        assetSha256: '',
        chromeVersion: '',
        patches: const [],
      );
    }
  }

  static Future<OcsDesktopStatus> status() async {
    if (!supported) return OcsDesktopStatus.stopped;
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>('status');
      return raw == null
          ? OcsDesktopStatus.stopped
          : OcsDesktopStatus.fromMap(raw);
    } on MissingPluginException {
      return OcsDesktopStatus.stopped;
    } on PlatformException {
      return OcsDesktopStatus.stopped;
    }
  }

  static Future<OcsDesktopStatus> start() async {
    _ensureSupported();
    final component = componentDirectory();
    final info = await loadComponentInfo();
    if (!info.present) {
      throw OcsDesktopException(
        '随包 OCS Desktop 组件缺失或不完整：${component.path}\n'
        '请重新安装掌上锡院。安装包的 components\\ocs-desktop 目录不能删。',
        code: 'component_missing',
      );
    }
    if (!await File(
      '${component.path}${Platform.pathSeparator}ocs_integrity.txt',
    ).exists()) {
      throw const OcsDesktopException(
        'OCS 组件缺少完整性清单，已拒绝启动。请重新安装掌上锡院。',
        code: 'component_unverified',
      );
    }
    final data = await dataDirectory();
    await data.create(recursive: true);
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>('start', {
        'componentDir': component.path,
        'dataRoot': data.path,
      });
      return raw == null
          ? OcsDesktopStatus.stopped
          : OcsDesktopStatus.fromMap(raw);
    } on PlatformException catch (error) {
      throw OcsDesktopException(
        error.message ?? 'OCS 启动失败',
        code: error.code,
      );
    }
  }

  static Future<OcsDesktopStatus> embed(Rect rect) async {
    try {
      final raw =
          await channel.invokeMapMethod<String, dynamic>('embed', _rect(rect));
      return raw == null
          ? OcsDesktopStatus.stopped
          : OcsDesktopStatus.fromMap(raw);
    } on PlatformException catch (error) {
      throw OcsDesktopException(
        error.message ?? '同窗承载失败',
        code: error.code,
      );
    }
  }

  static Future<void> bounds(Rect rect) async {
    await channel.invokeMethod<void>('bounds', _rect(rect));
  }

  static Future<void> hide() async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>('hide');
    } catch (_) {
      // 页面退出时原生窗口可能已经销毁；隐藏失败不需要打扰学生。
    }
  }

  static Future<void> show() async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>('show');
    } catch (_) {
      // 同上。
    }
  }

  static Future<void> focus() async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>('focus');
    } catch (_) {}
  }

  static Future<OcsDesktopStatus> presentExternal() async {
    try {
      final raw =
          await channel.invokeMapMethod<String, dynamic>('presentExternal');
      return raw == null
          ? OcsDesktopStatus.stopped
          : OcsDesktopStatus.fromMap(raw);
    } on PlatformException catch (error) {
      throw OcsDesktopException(
        error.message ?? '无法打开独立窗口',
        code: error.code,
      );
    }
  }

  static Future<OcsDesktopStatus> stop() async {
    if (!supported) return OcsDesktopStatus.stopped;
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>('stop');
      return raw == null
          ? OcsDesktopStatus.stopped
          : OcsDesktopStatus.fromMap(raw);
    } on MissingPluginException {
      // 单元测试 / 未注册宿主的宿主环境：没有原生侧实现，等同于“本来就没在跑”。
      return OcsDesktopStatus.stopped;
    } on PlatformException {
      return OcsDesktopStatus.stopped;
    }
  }

  static Future<bool> openDataFolder() async {
    if (!supported) return false;
    try {
      return await channel.invokeMethod<bool>('openDataFolder') ?? false;
    } on PlatformException {
      return false;
    }
  }

  static Map<String, dynamic> _rect(Rect rect) => {
        'x': rect.left.round(),
        'y': rect.top.round(),
        'width': rect.width.round(),
        'height': rect.height.round(),
      };

  static void _ensureSupported() {
    if (!supported) {
      throw const OcsDesktopException(
        'OCS Desktop 只在 Windows 桌面版提供。',
        code: 'unsupported_platform',
      );
    }
  }

  @visibleForTesting
  static void resetForTest() {
    channel = _channel;
  }
}
