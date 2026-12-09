import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class CampusMonitorRules {
  const CampusMonitorRules({
    this.carrierEnabled = false,
    this.restoreMinute = 450,
    this.wifiEnabled = false,
    this.allow = const [],
    this.block = const [],
    this.start = 1380,
    this.end = 450,
    this.weakRssi,
    this.nightOnly = true,
  });

  static const _key = 'campus_monitor_rules_v1';
  final bool carrierEnabled;
  final int restoreMinute;
  final bool wifiEnabled;
  final List<String> allow;
  final List<String> block;
  final int start;
  final int end;
  final int? weakRssi;
  final bool nightOnly;

  static List<String> ssids(Iterable<Object?> entries) {
    final names = <String>{};
    for (final item in entries) {
      if (item is! String) throw const FormatException('SSID 列表格式无效');
      final name = item.trim();
      if (name.isEmpty) continue;
      if (utf8.encode(name).length > 32 ||
          name.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw const FormatException('每个 Wi-Fi 名称最多 32 字节');
      }
      names.add(name);
    }
    if (names.length > 40) throw const FormatException('每个清单最多 40 个名称');
    return names.toList();
  }

  static List<String> _readSsids(Object? value) => switch (value) {
        null => const [],
        final List values => ssids(values),
        _ => throw const FormatException('SSID 列表格式无效'),
      };

  static int _minute(Object? value, int fallback,
      {int min = 0, int max = 1439}) {
    if (value == null) return fallback;
    if (value is int && value >= min && value <= max) return value;
    throw const FormatException('规则时段无效');
  }

  static int? _rssi(Object? value) {
    if (value == null || value == 0) return null;
    if (value is int && value >= -95 && value <= -40) return value;
    throw const FormatException('弱信号阈值应在 −95 至 −40 dBm 之间');
  }

  Map<String, Object?> toJson() => {
        'carrierEnabled': carrierEnabled,
        'restoreMinute': restoreMinute,
        'wifi': {
          'enabled': wifiEnabled,
          'allow': allow,
          'block': block,
          'start': start,
          'end': end,
          'weakRssi': weakRssi,
          'nightOnly': nightOnly,
        },
      };

  factory CampusMonitorRules.fromJson(Map raw, {bool keepEnabled = true}) {
    final wifi = raw['wifi'] ?? const {};
    if (wifi is! Map) throw const FormatException('Wi-Fi 规则格式无效');
    return CampusMonitorRules(
      carrierEnabled: keepEnabled && raw['carrierEnabled'] == true,
      restoreMinute: _minute(raw['restoreMinute'], 450, min: 1, max: 1379),
      wifiEnabled: keepEnabled && wifi['enabled'] == true,
      allow: _readSsids(wifi['allow']),
      block: _readSsids(wifi['block']),
      start: _minute(wifi['start'], 1380),
      end: _minute(wifi['end'], 450),
      weakRssi: _rssi(wifi['weakRssi']),
      nightOnly: wifi['nightOnly'] != false,
    );
  }

  factory CampusMonitorRules.fromCampusLogin(Map raw) {
    final allow = _readSsids(raw['wifiCurfewAllowed']);
    final blocked = _readSsids(raw['wifiCurfewExcluded']);
    final restore = raw['nightRestoreMinutes'];
    return CampusMonitorRules(
      restoreMinute:
          restore is int && restore > 0 && restore < 1380 ? restore : 450,
      allow: blocked.contains('*') ? allow : const [],
      block: blocked.contains('*') && allow.isNotEmpty
          ? const []
          : blocked.where((ssid) => !allow.contains(ssid)).toList(),
      weakRssi:
          _rssi(raw['wifiCurfewWeakRssi'] ?? raw['wifi_curfew_weak_rssi']),
    );
  }

  static Future<CampusMonitorRules> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const CampusMonitorRules();
    return CampusMonitorRules.fromJson(jsonDecode(raw) as Map);
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, jsonEncode(toJson()))) {
      throw StateError('校园网规则保存失败');
    }
  }
}
