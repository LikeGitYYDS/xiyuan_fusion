import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'campus_monitor_windows.dart';
import 'campus_monitor_rules.dart';
import 'campus_network_types.dart';
import 'campus_schedule.dart';

/// Portable campus schedules. Account and network credentials stay on device.
class CampusRulesBackup {
  static const _type = 'xiyuan-campus-schedule';
  static const _maxBytes = 256 * 1024;

  static String encode(List<CampusScheduleRule> rules,
          {List<CampusMonitorWindow>? windows,
          CampusMonitorRules? monitorRules}) =>
      const JsonEncoder.withIndent('  ').convert({
        'type': _type,
        'version': 1,
        'rules': rules.map((rule) => rule.toJson()).toList(),
        if (windows != null)
          'checkWindows': windows.map((window) => window.toJson()).toList(),
        if (monitorRules != null) 'monitorRules': monitorRules.toJson(),
      });

  static List<CampusScheduleRule> decode(String text) {
    final json = jsonDecode(text);
    if (json is! Map) throw const FormatException('校园网规则文件无效');
    if (json['type'] == _type &&
        json['version'] == 1 &&
        json['rules'] is List) {
      final result = <CampusScheduleRule>[];
      final seen = <String>{};
      for (final row in json['rules'] as List) {
        if (row is! Map ||
            row['id'] is! String ||
            !(RegExp(r'^[0-9a-zA-Z_-]{1,64}$').hasMatch(row['id'] as String)) ||
            !seen.add(row['id'] as String) ||
            !['login', 'logout'].contains(row['action']) ||
            !_inRange(row['hour'], 0, 23) ||
            !_inRange(row['minute'], 0, 59) ||
            row['weekdays'] is! List ||
            (row['weekdays'] as List).isEmpty ||
            !(row['weekdays'] as List).every((item) => _inRange(item, 1, 7)) ||
            row['operator'] is! String ||
            !CampusOperators.isValid(row['operator'] as String) ||
            row['enabled'] is! bool) {
          throw const FormatException('至少一条定时规则无效');
        }
        result.add(CampusScheduleRule.fromJson(Map<String, dynamic>.from(row)));
      }
      return result;
    }

    // CampusLogin desktop exports a wrapper. Its native config uses these
    // same minute fields. 1440 disables a rule while zero is midnight.
    final config =
        json['type'] == 'campus-login-config' ? json['config'] : json;
    if (config is! Map ||
        (!config.containsKey('scheduledLoginMinutes') &&
            !config.containsKey('scheduledLogoutMinutes') &&
            !config.containsKey('campusCheckWindows') &&
            !config.containsKey('nightRestoreMinutes') &&
            !config.containsKey('wifiCurfewExcluded') &&
            !config.containsKey('wifiCurfewAllowed') &&
            !config.containsKey('wifiCurfewWeakRssi') &&
            !config.containsKey('wifi_curfew_weak_rssi'))) {
      throw const FormatException('无法识别校园网规则文件');
    }
    final operator = config['operator'];
    return [
      for (final (key, action) in [
        ('scheduledLoginMinutes', CampusScheduleAction.login),
        ('scheduledLogoutMinutes', CampusScheduleAction.logout),
      ])
        if (config[key] case final int minutes when _inRange(minutes, 0, 1439))
          CampusScheduleRule(
            id: 'campuslogin_${action.storageKey}_$minutes',
            action: action,
            hour: minutes ~/ 60,
            minute: minutes % 60,
            weekdays: const {1, 2, 3, 4, 5, 6, 7},
            operator: operator is String && CampusOperators.isValid(operator)
                ? operator
                : '',
            enabled: false,
          ),
    ];
  }

  static bool _inRange(Object? value, int min, int max) =>
      value is int && value >= min && value <= max;

  static List<CampusMonitorWindow>? decodeWindows(String text) {
    final root = jsonDecode(text);
    if (root is! Map) throw const FormatException('校园网规则文件无效');
    if (root['type'] == _type &&
        root['version'] == 1 &&
        root.containsKey('checkWindows')) {
      return CampusMonitorWindows.parse(root['checkWindows']);
    }
    final config =
        root['type'] == 'campus-login-config' ? root['config'] : root;
    if (config is Map && config.containsKey('campusCheckWindows')) {
      return CampusMonitorWindows.parse(config['campusCheckWindows'],
          legacy: true);
    }
    return null;
  }

  static Future<bool> export() async {
    final windows = await CampusMonitorWindows.load();
    final monitorRules = await CampusMonitorRules.load();
    final bytes = utf8.encode(encode(CampusScheduleService.rules,
        windows: windows, monitorRules: monitorRules));
    if (bytes.length > _maxBytes) throw const FormatException('规则文件超过 256 KB');
    return await FilePicker.platform.saveFile(
          dialogTitle: '导出校园网定时规则',
          fileName: 'xiyuan-campus-schedule.json',
          type: FileType.custom,
          allowedExtensions: ['json'],
          bytes: bytes,
        ) !=
        null;
  }

  static CampusMonitorRules? decodeMonitorRules(String text) {
    final root = jsonDecode(text);
    if (root is! Map) throw const FormatException('校园网规则文件无效');
    if (root['type'] == _type && root['version'] == 1) {
      final monitor = root['monitorRules'];
      return monitor is Map
          ? CampusMonitorRules.fromJson(monitor, keepEnabled: false)
          : null;
    }
    final config =
        root['type'] == 'campus-login-config' ? root['config'] : root;
    if (config is Map &&
        [
          'nightRestoreMinutes',
          'wifiCurfewExcluded',
          'wifiCurfewAllowed',
          'wifiCurfewWeakRssi',
          'wifi_curfew_weak_rssi',
        ].any(config.containsKey)) {
      return CampusMonitorRules.fromCampusLogin(config);
    }
    return null;
  }

  static Future<
      ({
        List<CampusScheduleRule> rules,
        List<CampusMonitorWindow>? windows,
        CampusMonitorRules? monitorRules
      })?> readImport() async {
    final selected = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (selected == null) return null;
    final file = selected.files.single;
    if (file.size > _maxBytes || file.path == null) {
      throw const FormatException('规则文件不可读，或超过 256 KB');
    }
    final bytes = await File(file.path!).readAsBytes();
    if (bytes.length > _maxBytes) throw const FormatException('规则文件超过 256 KB');
    final text = utf8.decode(bytes);
    return (
      rules: decode(text),
      windows: decodeWindows(text),
      monitorRules: decodeMonitorRules(text)
    );
  }

  static Future<int> addDisabledRules(List<CampusScheduleRule> incoming) async {
    final current = CampusScheduleService.rules;
    final ids = current.map((rule) => rule.id).toSet();
    final additions = [
      for (final rule in incoming)
        if (ids.add(rule.id)) rule.copyWith(enabled: false),
    ];
    if (additions.isNotEmpty) {
      await CampusScheduleService.save([...current, ...additions]);
    }
    return additions.length;
  }
}
