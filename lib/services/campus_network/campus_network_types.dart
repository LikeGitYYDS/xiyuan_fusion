/// 校园网领域类型：连接状态、状态快照、认证结果、账号。
///
/// 阶段 2 起，这些类型是 Dart 侧「唯一校园网接口」的公共契约：
/// 原生核心（rust/campus_network）与兼容探测（dart）都归一到
/// [CampusNetworkSnapshot]，页面与首页只消费快照，不关心实现来自哪里。
///
/// 注意：[CampusNetStatus] 原先定义在 `campus_net_service.dart`，
/// 迁移到本文件后仍由 `campus_net_service.dart` re-export，旧导入无需改动。
library;

/// 校园网连接状态：
/// - unknown：检测中 / 无法判定
/// - online：已连校园网并通过认证（可上外网）
/// - captive：连上校园网但未认证（被 captive 重定向到登录页）
/// - offCampus：无法访问认证服务器（不在校园网内）
enum CampusNetStatus { unknown, online, captive, offCampus }

extension CampusNetStatusX on CampusNetStatus {
  /// 首页小字与校园网页面共用的中文文案。
  String get label {
    switch (this) {
      case CampusNetStatus.unknown:
        return '校园网检测中…';
      case CampusNetStatus.online:
        return '校园网已连接';
      case CampusNetStatus.captive:
        return '校园网未认证';
      case CampusNetStatus.offCampus:
        return '非校园网';
    }
  }

  /// 状态点颜色（与首页 `HomeCampusNetStatus` 保持一致）。
  int get colorValue {
    switch (this) {
      case CampusNetStatus.unknown:
        return 0xFF9CA3AF;
      case CampusNetStatus.online:
        return 0xFF10B981;
      case CampusNetStatus.captive:
        return 0xFFF59E0B;
      case CampusNetStatus.offCampus:
        return 0xFF9CA3AF;
    }
  }
}

/// 一次校园网检测的快照。
///
/// 字段与 Rust 侧 `PortalStatus` 一一对应（reachable / login_available /
/// online / message / uid / error_kind），并额外记录来源与时间。
class CampusNetworkSnapshot {
  /// 归一化状态（页面直接消费）
  final CampusNetStatus status;

  /// 是否探测到认证服务器（校园网内）
  final bool reachable;

  /// 认证页是否可用（可发起登录）
  final bool loginAvailable;

  /// 是否已认证在线
  final bool online;

  /// 原生核心给的说明文案
  final String message;

  /// 已登录时的 uid（运营商后缀可解析）
  final String? uid;

  /// 错误分类（原生核心给出，便于诊断）
  final String? errorKind;

  /// true=来自 Rust 原生核心；false=Dart 兼容探测
  final bool fromNative;

  /// 检测时间
  final DateTime checkedAt;

  CampusNetworkSnapshot({
    required this.status,
    required this.message,
    this.reachable = false,
    this.loginAvailable = false,
    this.online = false,
    this.uid,
    this.errorKind,
    this.fromNative = false,
    DateTime? checkedAt,
  }) : checkedAt = checkedAt ?? DateTime.now();

  /// 原生核心返回的 PortalStatus → 快照。
  factory CampusNetworkSnapshot.fromPortalStatus(
    Map<String, dynamic> json, {
    bool fromNative = true,
    DateTime? checkedAt,
  }) {
    final reachable = json['reachable'] == true;
    final loginAvailable = json['login_available'] == true ||
        json['loginAvailable'] == true;
    final online = json['online'] == true;
    final message = (json['message'] as String?) ?? '';
    final uid = (json['uid'] as String?)?.trim();
    final errorKind = (json['error_kind'] as String?) ??
        (json['errorKind'] as String?);

    CampusNetStatus status;
    if (online) {
      status = CampusNetStatus.online;
    } else if (loginAvailable || reachable) {
      status = CampusNetStatus.captive;
    } else {
      status = CampusNetStatus.offCampus;
    }

    return CampusNetworkSnapshot(
      status: status,
      message: message,
      reachable: reachable,
      loginAvailable: loginAvailable,
      online: online,
      uid: (uid == null || uid.isEmpty) ? null : uid,
      errorKind: errorKind,
      fromNative: fromNative,
      checkedAt: checkedAt,
    );
  }

  /// Dart 兼容探测构造（保留旧 `CampusNetService` 的组合判定语义）。
  factory CampusNetworkSnapshot.compat(
    CampusNetStatus status, {
    required String message,
    DateTime? checkedAt,
  }) =>
      CampusNetworkSnapshot(
        status: status,
        message: message,
        reachable: status != CampusNetStatus.offCampus,
        loginAvailable: status == CampusNetStatus.captive,
        online: status == CampusNetStatus.online,
        fromNative: false,
        checkedAt: checkedAt,
      );

  CampusNetworkSnapshot copyWith({
    CampusNetStatus? status,
    String? message,
    bool? reachable,
    bool? loginAvailable,
    bool? online,
    String? uid,
    String? errorKind,
    bool? fromNative,
    DateTime? checkedAt,
  }) =>
      CampusNetworkSnapshot(
        status: status ?? this.status,
        message: message ?? this.message,
        reachable: reachable ?? this.reachable,
        loginAvailable: loginAvailable ?? this.loginAvailable,
        online: online ?? this.online,
        uid: uid ?? this.uid,
        errorKind: errorKind ?? this.errorKind,
        fromNative: fromNative ?? this.fromNative,
        checkedAt: checkedAt ?? this.checkedAt,
      );
}

/// 登录 / 注销结果（对应 Rust 侧 `do_login_with_retry` 返回的 JSON）。
class CampusLoginResult {
  final bool success;
  final String message;
  final String code;
  final bool retryable;

  const CampusLoginResult({
    required this.success,
    required this.message,
    this.code = '',
    this.retryable = false,
  });

  factory CampusLoginResult.fromJson(Map<String, dynamic> json) {
    final message = (json['message'] as String?) ??
        (json['msg'] as String?) ??
        (json['success'] == true ? '操作成功' : '操作失败');
    return CampusLoginResult(
      success: json['success'] == true,
      message: message,
      code: (json['code'] ?? '').toString(),
      retryable: json['retryable'] == true,
    );
  }

  factory CampusLoginResult.failure(String message, {String code = 'failed'}) =>
      CampusLoginResult(success: false, message: message, code: code);
}

/// 运营商后缀：与 Rust `validate_operator` 允许值完全一致。
class CampusOperators {
  const CampusOperators._();

  /// (值, 中文名)
  static const List<(String, String)> presets = [
    ('', '默认（校园网）'),
    ('@telecom', '中国电信'),
    ('@unicom', '中国联通'),
    ('@cmcc', '中国移动'),
  ];

  static bool isValid(String op) =>
      op.isEmpty ||
      op == '@telecom' ||
      op == '@unicom' ||
      op == '@cmcc';

  static String label(String op) {
    for (final p in presets) {
      if (p.$1 == op) return p.$2;
    }
    return op.isEmpty ? '默认（校园网）' : op;
  }
}

/// 校园网账号（多账号管理）。密码不进 SharedPreferences，见
/// `campus_account_store.dart`（系统安全存储）。
class CampusNetAccount {
  final String username;
  final String operator;
  final String label;

  const CampusNetAccount({
    required this.username,
    this.operator = '',
    this.label = '',
  });

  String get displayName =>
      label.isNotEmpty ? label : '$username · ${CampusOperators.label(operator)}';

  Map<String, dynamic> toJson() => {
        'username': username,
        'operator': operator,
        if (label.isNotEmpty) 'label': label,
      };

  factory CampusNetAccount.fromJson(Map<String, dynamic> json) =>
      CampusNetAccount(
        username: (json['username'] ?? '').toString(),
        operator: (json['operator'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
      );

  CampusNetAccount copyWith({String? username, String? operator, String? label}) =>
      CampusNetAccount(
        username: username ?? this.username,
        operator: operator ?? this.operator,
        label: label ?? this.label,
      );
}