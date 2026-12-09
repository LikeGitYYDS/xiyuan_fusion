import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class CampusMonitorWindow {
  const CampusMonitorWindow(this.weekdays, this.start, this.end);

  final Set<int> weekdays;
  final int start;
  final int end;

  Map<String, Object> toJson() => {
        'weekdays': weekdays.toList()..sort(),
        'start': start,
        'end': end,
      };
}

class CampusMonitorWindows {
  static const storageKey = 'campus_monitor_windows_v1';
  static const maxGroups = 14;

  static List<CampusMonitorWindow> parse(Object? value, {bool legacy = false}) {
    if (value is! List || value.length > maxGroups) {
      throw const FormatException('后台巡检时段无效');
    }
    final windows = <CampusMonitorWindow>[];
    for (final group in value) {
      if (group is! Map || group['weekdays'] is! List) {
        throw const FormatException('星期分组无效');
      }
      final days = <int>{};
      for (final day in group['weekdays'] as List) {
        if (day is! int || day < 0 || day > 6) {
          throw const FormatException('星期分组无效');
        }
        days.add(day);
      }
      final start = group['start'];
      var end = group['end'];
      if (days.isEmpty ||
          start is! int ||
          end is! int ||
          start < 0 ||
          start > 1439 ||
          end < 0 ||
          end > 1440) {
        throw const FormatException('巡检时间无效');
      }
      if (legacy && (start == 0 || end <= start)) end = 1440;
      if (end <= start) throw const FormatException('结束时间必须晚于开始时间');
      windows.add(CampusMonitorWindow(days, start, end));
    }
    return windows;
  }

  static Future<List<CampusMonitorWindow>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(storageKey);
    if (stored == null) return [];
    return parse(jsonDecode(stored));
  }

  static Future<void> save(List<CampusMonitorWindow> windows) async {
    final json = windows.map((window) => window.toJson()).toList();
    parse(json);
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(storageKey, jsonEncode(json))) {
      throw StateError('无法保存巡检时段');
    }
  }
}
