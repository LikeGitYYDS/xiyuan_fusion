import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'campus_network_bridge.dart';

/// 校园网自助服务（Dr.COM Self）客户端（阶段 3）。
///
/// 所有请求都通过 Rust 原生核心完成（自助系统需要会话 cookie 与 GBK 页面解析），
/// 原生核心不可用时抛 [StateError]。
class CampusSelfOperator {
  const CampusSelfOperator({
    required this.operator,
    required this.label,
    required this.account,
    required this.bound,
  });

  final String operator;
  final String label;
  final String account;
  final bool bound;

  String get maskedAccount {
    if (account.isEmpty) return '';
    if (account.length <= 7) return account;
    return '${account.substring(0, 3)}****${account.substring(account.length - 4)}';
  }

  factory CampusSelfOperator.fromJson(Map<String, dynamic> json) {
    final account = (json['account'] ?? '').toString();
    return CampusSelfOperator(
      operator: (json['operator'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      account: account,
      bound: json['bound'] == true || account.isNotEmpty,
    );
  }
}

/// 在线设备（/Self/dashboard/getOnlineList）。
class CampusSelfSession {
  const CampusSelfSession({
    required this.sessionId,
    this.ip = '',
    this.mac = '',
    this.loginTime = '',
    this.useTimeSeconds = 0,
    this.downKb = 0,
    this.upKb = 0,
    this.hostName = '',
    this.terminalType = '',
  });

  final String sessionId;
  final String ip;
  final String mac;
  final String loginTime;
  final int useTimeSeconds;
  final int downKb;
  final int upKb;
  final String hostName;
  final String terminalType;

  factory CampusSelfSession.fromJson(Map<String, dynamic> json) {
    int asInt(Object? value) {
      if (value is int) return value;
      if (value is num) return value.round();
      return int.tryParse('${value ?? ''}') ?? 0;
    }

    return CampusSelfSession(
      sessionId: (json['sessionId'] ?? json['sessionid'] ?? '').toString(),
      ip: (json['ip'] ?? '').toString(),
      mac: (json['mac'] ?? '').toString(),
      loginTime: (json['loginTime'] ?? '').toString(),
      useTimeSeconds: asInt(json['useTimeSeconds'] ?? json['useTime']),
      downKb: asInt(json['downKb'] ?? json['downFlow']),
      upKb: asInt(json['upKb'] ?? json['upFlow']),
      hostName: (json['hostName'] ?? '').toString(),
      terminalType: (json['terminalType'] ?? '').toString(),
    );
  }

  String get useTimeText {
    if (useTimeSeconds <= 0) return '刚刚上线';
    final hours = useTimeSeconds ~/ 3600;
    final minutes = (useTimeSeconds % 3600) ~/ 60;
    if (hours > 0) return '$hours 小时 $minutes 分钟';
    return '$minutes 分钟';
  }

  String get trafficText {
    final downMb = downKb / 1024;
    final upMb = upKb / 1024;
    return '下行 ${downMb.toStringAsFixed(1)} MB · 上行 ${upMb.toStringAsFixed(1)} MB';
  }

  String get terminalLabel {
    final type = terminalType.replaceAll('#', '').toUpperCase();
    if (type.contains('PC') || type.contains('WINDOWS')) return '电脑';
    if (type.contains('PHONE') || type.contains('ANDROID') || type.contains('IOS')) {
      return '手机';
    }
    return terminalType.isEmpty ? '未知设备' : terminalType;
  }
}

/// 近期上网记录（/Self/dashboard/getLoginHistory，数组的数组）。
class CampusSelfHistoryRow {
  const CampusSelfHistoryRow({
    required this.loginAtMs,
    this.logoutAtMs = 0,
    this.ip = '',
    this.mac = '',
    this.minutes = 0,
    this.flowMb = 0,
    this.chargeType = 0,
    this.costMoney = 0,
    this.hostName = '',
    this.terminalType = '',
  });

  final int loginAtMs;
  final int logoutAtMs;
  final String ip;
  final String mac;
  final int minutes;
  final double flowMb;
  final int chargeType;
  final double costMoney;
  final String hostName;
  final String terminalType;

  factory CampusSelfHistoryRow.fromJson(Map<String, dynamic> json) {
    int asInt(Object? value) {
      if (value is int) return value;
      if (value is num) return value.round();
      return int.tryParse('${value ?? ''}') ?? 0;
    }

    double asDouble(Object? value) {
      if (value is num) return value.toDouble();
      return double.tryParse('${value ?? ''}') ?? 0;
    }

    return CampusSelfHistoryRow(
      loginAtMs: asInt(json['loginAtMs'] ?? json['loginTime']),
      logoutAtMs: asInt(json['logoutAtMs'] ?? json['logoutTime']),
      ip: (json['ip'] ?? json['userIp'] ?? '').toString(),
      mac: (json['mac'] ?? json['macAddress'] ?? '').toString(),
      minutes: asInt(json['minutes'] ?? json['time']),
      flowMb: asDouble(json['flowMb'] ?? json['flow']),
      chargeType: asInt(json['chargeType']),
      costMoney: asDouble(json['costMoney']),
      hostName: (json['hostName'] ?? '').toString(),
      terminalType: (json['terminalType'] ?? '').toString(),
    );
  }

  DateTime? get loginAt {
    if (loginAtMs <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(loginAtMs);
  }

  String get loginTimeText {
    final at = loginAt;
    if (at == null) return '—';
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
  }

  String get durationText {
    if (minutes <= 0) return '不足 1 分钟';
    if (minutes < 60) return '$minutes 分钟';
    return '${minutes ~/ 60} 小时 ${minutes % 60} 分钟';
  }

  String get flowText => '${flowMb.toStringAsFixed(1)} MB';
}

/// 账单页汇总（/Self/bill/getUserOnlineLog 的 summary）。
class CampusSelfBillSummary {
  const CampusSelfBillSummary({
    required this.total,
    this.recordCount = 0,
    this.flowMb = 0,
    this.minutes = 0,
    this.costMoney = 0,
  });

  final int total;
  final int recordCount;
  final double flowMb;
  final int minutes;
  final double costMoney;

  static double _num(Map<String, dynamic> map, String key) {
    final value = map[key] ?? map[key.toLowerCase()];
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}') ?? 0;
  }

  factory CampusSelfBillSummary.fromJson(Map<String, dynamic> data) {
    final summary = <String, dynamic>{};
    final raw = data['summary'];
    if (raw is Map) {
      raw.forEach((key, value) => summary['$key'] = value);
    }
    final rawTotal = data['total'];
    return CampusSelfBillSummary(
      total: rawTotal is num ? rawTotal.round() : int.tryParse('${rawTotal ?? ''}') ?? 0,
      recordCount: _num(summary, 'COU').round(),
      flowMb: _num(summary, 'FLOW'),
      minutes: _num(summary, 'TIME').round(),
      costMoney: _num(summary, 'COSTMONEY'),
    );
  }

  String get summaryText {
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    final timeText = hours > 0 ? '$hours 小时 $rest 分钟' : '$minutes 分钟';
    return '共 $recordCount 条 · 时长 $timeText · 流量 ${flowMb.toStringAsFixed(1)} MB · 费用 ¥${costMoney.toStringAsFixed(2)}';
  }
}

class CampusSelfService {
  CampusSelfService._();

  /// 自助服务系统基地址（校园网内网可达）。
  static const String selfBaseUrl = 'http://10.1.80.200:8080/Self';

  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static String _passwordKey(String account) => 'campus_self_pwd_$account';

  /// 测试注入：替换原生调用。
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(Map<String, dynamic> command)? debugCall;

  static Future<Map<String, dynamic>> _call(Map<String, dynamic> command) async {
    final hook = debugCall;
    if (hook != null) return hook(command);
    final available = await CampusNetworkBridge.instance.isAvailable();
    if (!available) {
      throw StateError('需要原生校园网核心：Windows 执行 scripts/build_rust_windows.ps1，Android 执行 scripts/build_rust_android.ps1 后重新构建');
    }
    final data = await CampusNetworkBridge.instance.call(command);
    if (data is Map) return Map<String, dynamic>.from(data);
    throw StateError('原生校园网核心返回数据格式不正确');
  }

  static void _validate(String account, String password) {
    if (account.trim().isEmpty) throw StateError('请先填写学号');
    if (password.isEmpty) throw StateError('请填写自助服务密码（默认为身份证后 6 位）');
  }

  static Future<String> loadPassword(String account) async {
    if (account.isEmpty) return '';
    try {
      return await _secure.read(key: _passwordKey(account)) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> savePassword(String account, String password) async {
    if (account.isEmpty) return;
    try {
      if (password.isEmpty) {
        await _secure.delete(key: _passwordKey(account));
      } else {
        await _secure.write(key: _passwordKey(account), value: password);
      }
    } catch (_) {
      // 安全存储不可用时静默降级：本次会话仍可用，只是不记住。
    }
  }

  static Future<List<CampusSelfOperator>> queryBindStatus({
    required String account,
    required String password,
  }) async {
    _validate(account, password);
    final data = await _call({'cmd': 'selfBind', 'account': account.trim(), 'password': password});
    final list = data['operators'];
    if (list is! List) return <CampusSelfOperator>[];
    return list
        .whereType<Map>()
        .map((item) => CampusSelfOperator.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  static Future<List<CampusSelfSession>> onlineSessions({
    required String account,
    required String password,
  }) async {
    _validate(account, password);
    final data = await _call({'cmd': 'selfOnline', 'account': account.trim(), 'password': password});
    final list = data['sessions'];
    if (list is! List) return <CampusSelfSession>[];
    return list
        .whereType<Map>()
        .map((item) => CampusSelfSession.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  static Future<bool> kickSession({
    required String account,
    required String password,
    required String sessionId,
  }) async {
    _validate(account, password);
    if (sessionId.isEmpty) return false;
    final data = await _call({
      'cmd': 'selfOffline',
      'account': account.trim(),
      'password': password,
      'sessionId': sessionId,
    });
    return data['success'] == true;
  }

  static Future<List<CampusSelfHistoryRow>> loginHistory({
    required String account,
    required String password,
  }) async {
    _validate(account, password);
    final data = await _call({'cmd': 'selfHistory', 'account': account.trim(), 'password': password});
    final list = data['rows'];
    if (list is! List) return <CampusSelfHistoryRow>[];
    return list
        .whereType<Map>()
        .map((item) => CampusSelfHistoryRow.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  static Future<CampusSelfBillSummary> billSummary({
    required String account,
    required String password,
    required DateTime start,
    required DateTime end,
  }) async {
    _validate(account, password);
    String date(DateTime value) {
      String two(int part) => part.toString().padLeft(2, '0');
      return '${value.year}-${two(value.month)}-${two(value.day)}';
    }

    final data = await _call({
      'cmd': 'selfBill',
      'account': account.trim(),
      'password': password,
      'startDate': date(start),
      'endDate': date(end),
    });
    return CampusSelfBillSummary.fromJson(data);
  }

  static void resetForTest() {
    debugCall = null;
  }
}