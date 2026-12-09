/// 校园网定时任务：按时间规则自动登录或注销。
///
/// 规则保存在 SharedPreferences（JSON 列表），执行结果经
/// [CampusScheduleService.lastRunNotifier] 广播给页面。
/// 定时器只在应用存活期间运行（30 秒轮询），同一条规则同一分钟只执行一次。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:shared_preferences/shared_preferences.dart';

import '../app_log.dart';
import 'campus_account_store.dart';
import 'campus_network_engine.dart';
import 'campus_network_types.dart';

/// 定时任务动作。
enum CampusScheduleAction { login, logout }

extension CampusScheduleActionX on CampusScheduleAction {
  String get label {
    switch (this) {
      case CampusScheduleAction.login:
        return '登录';
      case CampusScheduleAction.logout:
        return '注销';
    }
  }

  String get storageKey => this == CampusScheduleAction.login ? 'login' : 'logout';

  static CampusScheduleAction fromStorage(String? value) =>
      value == 'logout' ? CampusScheduleAction.logout : CampusScheduleAction.login;
}

/// 一条定时任务规则。
class CampusScheduleRule {
  final String id;
  final CampusScheduleAction action;
  final int hour;
  final int minute;

  /// 生效星期（1=周一 … 7=周日）。
  final Set<int> weekdays;

  /// 登录时使用的运营商后缀；为空表示沿用上次选择。
  final String operator;
  final bool enabled;

  const CampusScheduleRule({
    required this.id,
    required this.action,
    required this.hour,
    required this.minute,
    required this.weekdays,
    this.operator = '',
    this.enabled = true,
  });

  TimeOfDay get time => TimeOfDay(hour: hour, minute: minute);

  String get timeText =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  static const List<String> _weekdayNames = [
    '一', '二', '三', '四', '五', '六', '日',
  ];

  /// 星期文案：每天 / 工作日 / 周末 / 周一、周三。
  String get weekdayText {
    final sorted = weekdays.toList()..sort();
    if (sorted.length == 7) return '每天';
    if (sorted.length == 5 &&
        sorted.every((d) => d >= 1 && d <= 5)) {
      return '工作日';
    }
    if (sorted.length == 2 && sorted.contains(6) && sorted.contains(7)) {
      return '周末';
    }
    if (sorted.isEmpty) return '未选择';
    return sorted.map((d) => '周${_weekdayNames[d - 1]}').join('、');
  }

  String get summary {
    final op = operator.isEmpty ? '默认运营商' : CampusOperators.label(operator);
    final actionText =
        action == CampusScheduleAction.login ? '自动登录（$op）' : '自动注销';
    return '$timeText · $weekdayText · $actionText';
  }

  /// 是否应在 [now] 这一分钟触发（不含「今天已执行」判断）。
  bool isDue(DateTime now) =>
      enabled && weekdays.contains(now.weekday) && now.hour == hour && now.minute == minute;

  CampusScheduleRule copyWith({
    CampusScheduleAction? action,
    int? hour,
    int? minute,
    Set<int>? weekdays,
    String? operator,
    bool? enabled,
  }) =>
      CampusScheduleRule(
        id: id,
        action: action ?? this.action,
        hour: hour ?? this.hour,
        minute: minute ?? this.minute,
        weekdays: weekdays ?? this.weekdays,
        operator: operator ?? this.operator,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'action': action.storageKey,
        'hour': hour,
        'minute': minute,
        'weekdays': (weekdays.toList()..sort()),
        'operator': operator,
        'enabled': enabled,
      };

  factory CampusScheduleRule.fromJson(Map<String, dynamic> json) {
    final rawDays = (json['weekdays'] as List?) ?? const <dynamic>[];
    final days = <int>{};
    for (final d in rawDays) {
      if (d is int && d >= 1 && d <= 7) days.add(d);
    }
    return CampusScheduleRule(
      id: (json['id'] as String?) ?? DateTime.now().microsecondsSinceEpoch.toString(),
      action: CampusScheduleActionX.fromStorage(json['action'] as String?),
      hour: ((json['hour'] as int?) ?? 7).clamp(0, 23),
      minute: ((json['minute'] as int?) ?? 0).clamp(0, 59),
      weekdays: days.isEmpty ? {1, 2, 3, 4, 5, 6, 7} : days,
      operator: (json['operator'] as String?) ?? '',
      enabled: json['enabled'] != false,
    );
  }
}

/// 一次定时任务执行结果。
class CampusScheduleRun {
  final String ruleId;
  final String ruleSummary;
  final DateTime at;
  final bool success;
  final String message;

  const CampusScheduleRun({
    required this.ruleId,
    required this.ruleSummary,
    required this.at,
    required this.success,
    required this.message,
  });
}

/// 定时任务调度器（应用存活期间每 30 秒检查一次）。
class CampusScheduleService {
  static const String prefsKey = 'campus_schedules';
  static const String _lastRunPrefix = 'campus_schedule_last_';
  static const Duration tickInterval = Duration(seconds: 30);

  static final ValueNotifier<List<CampusScheduleRule>> rulesNotifier =
      ValueNotifier<List<CampusScheduleRule>>(const <CampusScheduleRule>[]);
  static final ValueNotifier<CampusScheduleRun?> lastRunNotifier =
      ValueNotifier<CampusScheduleRun?>(null);

  static Timer? _timer;
  static bool _checking = false;
  static List<CampusScheduleRule> _rules = const <CampusScheduleRule>[];

  static List<CampusScheduleRule> get rules => _rules;
  static CampusScheduleRun? get lastRun => lastRunNotifier.value;

  /// 测试注入：替代真实登录/注销执行体。
  @visibleForTesting
  static Future<CampusLoginResult> Function(CampusScheduleRule rule)? debugExecute;

  static Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

  static Future<List<CampusScheduleRule>> load() async {
    final prefs = await _prefs();
    final raw = prefs.getString(prefsKey);
    final list = <CampusScheduleRule>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              list.add(CampusScheduleRule.fromJson(
                  Map<String, dynamic>.from(item)));
            }
          }
        }
      } catch (_) {
        // 坏数据回退为空列表，避免整页不可用。
      }
    }
    _rules = list;
    rulesNotifier.value = List<CampusScheduleRule>.unmodifiable(list);
    return list;
  }

  static Future<void> save(List<CampusScheduleRule> rules) async {
    _rules = List<CampusScheduleRule>.from(rules);
    rulesNotifier.value = List<CampusScheduleRule>.unmodifiable(_rules);
    final prefs = await _prefs();
    await prefs.setString(
      prefsKey,
      jsonEncode(_rules.map((r) => r.toJson()).toList()),
    );
  }

  static Future<void> upsert(CampusScheduleRule rule) async {
    final next = List<CampusScheduleRule>.from(_rules);
    final index = next.indexWhere((r) => r.id == rule.id);
    if (index >= 0) {
      next[index] = rule;
    } else {
      next.add(rule);
    }
    next.sort((a, b) {
      final byTime = (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    await save(next);
  }

  static Future<void> remove(String id) async {
    final next = _rules.where((r) => r.id != id).toList();
    await save(next);
    final prefs = await _prefs();
    await prefs.remove('$_lastRunPrefix$id');
  }

  static Future<void> setEnabled(String id, bool enabled) async {
    final current = _rules.where((r) => r.id == id).toList();
    if (current.isEmpty) return;
    await upsert(current.first.copyWith(enabled: enabled));
  }

  /// 启动轮询（重复调用安全）。
  static void start() {
    _timer?.cancel();
    _timer = Timer.periodic(tickInterval, (_) => checkNow());
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// 检查并执行到点的规则；同一条规则同一分钟只执行一次。
  static Future<void> checkNow({DateTime? now}) async {
    if (_checking) return;
    _checking = true;
    try {
      final at = now ?? DateTime.now();
      if (_rules.isEmpty) await load();
      final prefs = await _prefs();
      final dayKey =
          '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
      for (final rule in _rules) {
        if (!rule.isDue(at)) continue;
        final guardKey = '$_lastRunPrefix${rule.id}';
        if (prefs.getString(guardKey) == dayKey) continue;
        await prefs.setString(guardKey, dayKey);
        CampusLoginResult result;
        final execute = debugExecute;
        if (execute != null) {
          result = await execute(rule);
        } else {
          result = await _execute(rule);
        }
        final run = CampusScheduleRun(
          ruleId: rule.id,
          ruleSummary: rule.summary,
          at: at,
          success: result.success,
          message: result.message,
        );
        lastRunNotifier.value = run;
        if (run.success) {
          AppLog.info('定时任务执行成功：${run.ruleSummary}（${run.message}）',
              category: AppLogCategory.campusNetwork);
        } else {
          AppLog.warn('定时任务执行失败：${run.ruleSummary}（${run.message}）',
              category: AppLogCategory.campusNetwork);
        }
      }
    } finally {
      _checking = false;
    }
  }

  static Future<CampusLoginResult> _execute(CampusScheduleRule rule) async {
    if (rule.action == CampusScheduleAction.logout) {
      return CampusNetworkEngine.logout();
    }
    final username = await CampusAccountStore.loadActiveUsername();
    if (username == null || username.isEmpty) {
      return CampusLoginResult.failure(
        '还没有保存的校园网账号，定时登录已跳过',
        code: 'no_account',
      );
    }
    final password = await CampusAccountStore.loadPassword(username);
    if (password.isEmpty) {
      return CampusLoginResult.failure(
        '账号 $username 未保存密码，定时登录已跳过',
        code: 'no_password',
      );
    }
    final operator = rule.operator.isNotEmpty
        ? rule.operator
        : await CampusAccountStore.loadLastOperator();
    return CampusNetworkEngine.login(
      username: username,
      password: password,
      operator: operator,
      rememberPassword: true,
      automatic: true,
    );
  }

  /// 仅供测试：清空缓存、停表与注入点。
  @visibleForTesting
  static void resetForTest() {
    stop();
    _checking = false;
    _rules = const <CampusScheduleRule>[];
    rulesNotifier.value = const <CampusScheduleRule>[];
    lastRunNotifier.value = null;
    debugExecute = null;
  }
}
