import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'campus_graph.dart';

/// 路网数据的读取入口。
///
/// Android 走原生只读通道（`AssetManager` → 字节），读的是 APK 里打包的
/// `assets/campus_nav/campus_graph.geojson`；非 Android（桌面调试、单测）
/// 退回 Flutter asset。两条路读的是**同一份文件**，因为 pubspec 直接把
/// `android/app/src/main/assets/...` 声明成了 Flutter asset。
///
/// 首次打开解码并校验，之后内存复用；文件损坏时抛 [CampusGraphException]，
/// 由界面显示概览 + 错误提示，不影响返回。
class CampusGraphStore {
  CampusGraphStore._();

  static const MethodChannel _channel =
      MethodChannel('xiyuan_pocket/campus_nav');

  /// 原生侧 AssetManager 的相对路径。
  static const String androidAssetPath = 'campus_nav/campus_graph.geojson';

  /// Flutter asset 的相对路径（同一份文件）。
  static const String bundleAssetPath =
      'android/app/src/main/assets/campus_nav/campus_graph.geojson';

  static CampusGraphData? _cache;

  /// 是否已有内存副本。
  static bool get isLoaded => _cache != null;

  /// 已加载的数据包（未加载为 null），界面用来显示版本号。
  static CampusGraphData? get cached => _cache;

  static Future<CampusGraphData> load({bool forceReload = false}) async {
    if (!forceReload && _cache != null) return _cache!;
    final raw = await readRaw();
    final data = CampusGraphData.parse(raw);
    if (data.nodes.isEmpty) {
      throw CampusGraphException(const [
        CampusGraphIssue(
          code: 'graph_unavailable',
          message: '请先添加可使用的校园路网数据。',
        ),
      ]);
    }
    _cache = data;
    return data;
  }

  /// 读原始文本。Android 优先走原生通道，失败则退到 rootBundle。
  static Future<String> readRaw() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final bytes = await _channel.invokeMethod<Uint8List>(
          'loadCampusGraph',
          {'assetPath': androidAssetPath},
        );
        if (bytes != null && bytes.isNotEmpty) {
          return utf8.decode(bytes);
        }
      } on PlatformException catch (e) {
        debugPrint('读路网失败（原生通道）：${e.code} ${e.message}，回退 rootBundle');
      } on MissingPluginException {
        // 旧版本 APK 没有这个通道，或者跑在纯 Dart 环境里。
      }
    }
    return rootBundle.loadString(bundleAssetPath);
  }

  @visibleForTesting
  static void debugSetCache(CampusGraphData? data) => _cache = data;
}
