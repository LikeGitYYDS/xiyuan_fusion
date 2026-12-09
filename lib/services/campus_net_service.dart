import 'package:flutter/foundation.dart';

import 'campus_network/campus_network_engine.dart';
import 'campus_network/campus_network_types.dart';

export 'campus_network/campus_network_types.dart'
    show
        CampusNetStatus,
        CampusNetStatusX,
        CampusNetworkSnapshot,
        CampusLoginResult,
        CampusNetAccount,
        CampusOperators;

/// 校园网检测门面（保留旧调用点 API 不变）。
///
/// 阶段 2 起真正的实现搬到 `lib/services/campus_network/`：
/// - Windows 走 Rust 原生核心（campus_network_ffi.dll）
/// - 原生核心不可用时自动降级为 Dart 兼容探测
///
/// 首页 / 服务页继续调用 [detect] 与 [lastStatus]，
/// 新页面用 [detectSnapshot] 拿带说明文案的完整快照。
class CampusNetService {
  /// 最近一次检测状态（首页直显用，避免切 Tab 重探闪「检测中」）
  static CampusNetStatus? get lastStatus => CampusNetworkEngine.lastStatus;

  /// 最近一次完整快照（含 uid / message / 来源）
  static CampusNetworkSnapshot? get lastSnapshot =>
      CampusNetworkEngine.lastSnapshot;

  /// 状态唯一来源：首页与「服务 → 校园网」都订阅它
  static ValueNotifier<CampusNetworkSnapshot?> get snapshotNotifier =>
      CampusNetworkEngine.snapshotNotifier;

  /// 检测校园网状态（原生优先，失败降级兼容探测）
  static Future<CampusNetStatus> detect() async =>
      (await CampusNetworkEngine.detect()).status;

  /// 检测并返回完整快照
  static Future<CampusNetworkSnapshot> detectSnapshot() =>
      CampusNetworkEngine.detect();
}