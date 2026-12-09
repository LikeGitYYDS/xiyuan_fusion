import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'campus_network_bridge.dart';
import 'campus_network_engine.dart';

/// 校园网「网络质量」测量（阶段 3）。
///
/// 测量本身由 Rust 原生核心完成（`quality` / `speedtest` 命令），
/// 本文件负责：调用原生核心、解析结果、按周期采样、保存历史与设置。
enum CampusQualityGrade { good, fair, poor, unknown }

extension CampusQualityGradeX on CampusQualityGrade {
  String get label {
    switch (this) {
      case CampusQualityGrade.good:
        return '良好';
      case CampusQualityGrade.fair:
        return '一般';
      case CampusQualityGrade.poor:
        return '较差';
      case CampusQualityGrade.unknown:
        return '未知';
    }
  }

  int get colorValue {
    switch (this) {
      case CampusQualityGrade.good:
        return 0xFF10B981;
      case CampusQualityGrade.fair:
        return 0xFFF59E0B;
      case CampusQualityGrade.poor:
        return 0xFFEF4444;
      case CampusQualityGrade.unknown:
        return 0xFF9CA3AF;
    }
  }
}

/// 一次 DNS 解析探测结果。
class CampusDnsProbe {
  const CampusDnsProbe({
    required this.host,
    required this.ok,
    this.ms,
    this.addrs = const <String>[],
    this.error,
  });

  final String host;
  final bool ok;
  final int? ms;
  final List<String> addrs;
  final String? error;

  factory CampusDnsProbe.fromJson(Map<String, dynamic> json) {
    final rawAddrs = json['addrs'];
    return CampusDnsProbe(
      host: (json['host'] ?? '').toString(),
      ok: json['ok'] == true,
      ms: _asInt(json['ms']),
      addrs: rawAddrs is List
          ? rawAddrs.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      error: _asString(json['error']),
    );
  }
}

/// 一次 HTTPS 质量探测结果。
class CampusHttpsProbe {
  const CampusHttpsProbe({
    required this.url,
    required this.ok,
    this.ms,
    this.status,
    this.error,
  });

  final String url;
  final bool ok;
  final int? ms;
  final int? status;
  final String? error;

  factory CampusHttpsProbe.fromJson(Map<String, dynamic> json) => CampusHttpsProbe(
        url: (json['url'] ?? '').toString(),
        ok: json['ok'] == true,
        ms: _asInt(json['ms']),
        status: _asInt(json['status']),
        error: _asString(json['error']),
      );
}

/// 一次完整测量结果（对应原生核心 `quality` 命令的 data）。
class CampusQualityReport {
  const CampusQualityReport({
    required this.portalReachable,
    required this.portalMessage,
    this.portalLatencyMs,
    this.dns = const <CampusDnsProbe>[],
    this.https = const <CampusHttpsProbe>[],
    this.gateway,
    this.doh,
    this.congestionConfirmed,
    required this.checkedAt,
  });

  final bool portalReachable;
  final String portalMessage;
  final int? portalLatencyMs;
  final List<CampusDnsProbe> dns;
  final List<CampusHttpsProbe> https;
  final ({bool ok, int? ms})? gateway;
  final CampusDnsProbe? doh;
  final bool? congestionConfirmed;
  final DateTime checkedAt;

  int get okDnsCount => dns.where((probe) => probe.ok).length;

  int get okHttpsCount => https.where((probe) => probe.ok).length;

  double? get averageDnsMs {
    final values = dns
        .where((probe) => probe.ok && probe.ms != null)
        .map((probe) => probe.ms!)
        .toList(growable: false);
    return _average(values);
  }

  double? get averageHttpsMs {
    final values = https
        .where((probe) => probe.ok && probe.ms != null)
        .map((probe) => probe.ms!)
        .toList(growable: false);
    return _average(values);
  }

  CampusQualityGrade get grade {
    final avg = averageHttpsMs;
    if (avg == null) {
      return CampusQualityGrade.unknown;
    }
    if (avg < 300) return CampusQualityGrade.good;
    if (avg < 800) return CampusQualityGrade.fair;
    return CampusQualityGrade.poor;
  }

  String get summary {
    final parts = <String>[];
    if (portalLatencyMs != null) parts.add('Portal ${portalLatencyMs!}ms');
    final dns = averageDnsMs;
    if (dns != null) parts.add('DNS ${dns.round()}ms');
    final https = averageHttpsMs;
    if (https != null) parts.add('HTTPS ${https.round()}ms');
    return parts.isEmpty ? '未取得有效测量结果' : parts.join(' · ');
  }

  factory CampusQualityReport.fromJson(Map<String, dynamic> json) {
    final rawDns = json['dns'];
    final rawHttps = json['https'];
    final gateway = json['gateway'];
    final doh = json['doh'];
    return CampusQualityReport(
      portalReachable: json['portalReachable'] == true || json['portal_reachable'] == true,
      portalMessage: (json['portalMessage'] ?? json['portal_message'] ?? '').toString(),
      portalLatencyMs: _asInt(json['portalLatencyMs'] ?? json['portal_latency_ms']),
      gateway: gateway is Map
          ? (ok: gateway['ok'] == true, ms: _asInt(gateway['ms']))
          : null,
      doh: doh is Map ? CampusDnsProbe.fromJson(doh.cast<String, dynamic>()) : null,
      congestionConfirmed: json['congestionConfirmed'] as bool?,
      dns: rawDns is List
          ? rawDns
              .whereType<Map>()
              .map((e) => CampusDnsProbe.fromJson(e.cast<String, dynamic>()))
              .toList(growable: false)
          : const <CampusDnsProbe>[],
      https: rawHttps is List
          ? rawHttps
              .whereType<Map>()
              .map((e) => CampusHttpsProbe.fromJson(e.cast<String, dynamic>()))
              .toList(growable: false)
          : const <CampusHttpsProbe>[],
      checkedAt: DateTime.now(),
    );
  }
}

/// 测速结果。
class CampusSpeedResult {
  const CampusSpeedResult({
    required this.url,
    required this.bytes,
    required this.ms,
  });

  final String url;
  final int bytes;
  final int ms;

  double get kbps => ms <= 0 ? 0 : bytes * 8 / ms;

  double get mbps => kbps / 1024;

  String get summary {
    final sizeKb = (bytes / 1024).toStringAsFixed(0);
    return '$sizeKb KB / ${ms}ms · ${mbps.toStringAsFixed(2)} Mbps';
  }

  factory CampusSpeedResult.fromJson(Map<String, dynamic> json) => CampusSpeedResult(
        url: (json['url'] ?? '').toString(),
        bytes: _asInt(json['bytes']) ?? 0,
        ms: _asInt(json['ms']) ?? 0,
      );
}

/// 一条质量历史记录（用于展示趋势，最多保留 50 条）。
class CampusQualityHistoryEntry {
  const CampusQualityHistoryEntry({
    required this.at,
    required this.grade,
    this.averageHttpsMs,
    this.portalLatencyMs,
    this.portalReachable = false,
  });

  final DateTime at;
  final CampusQualityGrade grade;
  final double? averageHttpsMs;
  final int? portalLatencyMs;
  final bool portalReachable;

  String get timeText {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.hour)}:${two(at.minute)}';
  }

  String get summary {
    final parts = <String>[timeText, grade.label];
    if (averageHttpsMs != null) {
      parts.add('HTTPS ${averageHttpsMs!.round()}ms');
    }
    return parts.join(' · ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.millisecondsSinceEpoch,
        'grade': grade.name,
        'https': averageHttpsMs,
        'portal': portalLatencyMs,
        'reachable': portalReachable,
      };

  factory CampusQualityHistoryEntry.fromJson(Map<String, dynamic> json) {
    final gradeName = (json['grade'] ?? '').toString();
    return CampusQualityHistoryEntry(
      at: DateTime.fromMillisecondsSinceEpoch(_asInt(json['at']) ?? 0),
      grade: CampusQualityGrade.values.firstWhere(
        (value) => value.name == gradeName,
        orElse: () => CampusQualityGrade.unknown,
      ),
      averageHttpsMs: _asDouble(json['https']),
      portalLatencyMs: _asInt(json['portal']),
      portalReachable: json['reachable'] == true,
    );
  }
}

/// 周期采样设置。
class CampusQualitySettings {
  const CampusQualitySettings({
    this.enabled = false,
    this.intervalSeconds = 300,
  });

  static const int minIntervalSeconds = 60;
  static const int maxIntervalSeconds = 3600;

  final bool enabled;
  final int intervalSeconds;

  int get effectiveIntervalSeconds =>
      intervalSeconds < minIntervalSeconds
          ? minIntervalSeconds
          : (intervalSeconds > maxIntervalSeconds
              ? maxIntervalSeconds
              : intervalSeconds);

  CampusQualitySettings copyWith({bool? enabled, int? intervalSeconds}) =>
      CampusQualitySettings(
        enabled: enabled ?? this.enabled,
        intervalSeconds: intervalSeconds ?? this.intervalSeconds,
      );
}

/// 网络质量服务（单例，全部静态成员）。
class CampusNetworkQualityService {
  CampusNetworkQualityService._();

  static const String prefsEnabledKey = 'campus_quality_enabled';
  static const String prefsIntervalKey = 'campus_quality_interval';
  static const String prefsHistoryKey = 'campus_quality_history';
  static const int historyLimit = 50;

  static const List<String> defaultDnsHosts = <String>['www.baidu.com', 'www.qq.com'];
  static const List<String> defaultHttpsUrls = <String>['https://www.baidu.com/', 'https://www.qq.com/'];
  static const String defaultSpeedUrl = 'https://www.baidu.com/';

  static final ValueNotifier<CampusQualityReport?> latestNotifier =
      ValueNotifier<CampusQualityReport?>(null);
  static final ValueNotifier<List<CampusQualityHistoryEntry>> historyNotifier =
      ValueNotifier<List<CampusQualityHistoryEntry>>(const <CampusQualityHistoryEntry>[]);

  static CampusQualitySettings settings = const CampusQualitySettings();
  static Timer? _timer;
  static bool _sampling = false;

  /// 测试注入点：替代原生调用。
  @visibleForTesting
  static Future<CampusQualityReport> Function()? debugMeasure;

  @visibleForTesting
  static Future<CampusSpeedResult> Function(String url)? debugSpeedTest;

  static CampusQualityReport? get latest => latestNotifier.value;

  static List<CampusQualityHistoryEntry> get history => historyNotifier.value;

  static bool get supported => CampusNetworkBridge.instance.libPath != null;

  static Future<CampusQualitySettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(prefsEnabledKey) ?? false;
    final interval = prefs.getInt(prefsIntervalKey) ?? 300;
    settings = CampusQualitySettings(enabled: enabled, intervalSeconds: interval);
    final rawHistory = prefs.getString(prefsHistoryKey);
    historyNotifier.value = _decodeHistory(rawHistory);
    return settings;
  }

  static Future<void> apply(CampusQualitySettings value) async {
    settings = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefsEnabledKey, value.enabled);
    await prefs.setInt(prefsIntervalKey, value.effectiveIntervalSeconds);
    if (value.enabled) {
      start();
    } else {
      stop();
    }
  }

  /// 立即测量一次（不改变周期采样设置）。
  static Future<CampusQualityReport> measureNow({
    List<String>? hosts,
    List<String>? httpsUrls,
  }) async {
    final injected = debugMeasure;
    CampusQualityReport report;
    if (injected != null) {
      report = await injected();
    } else {
      final available = await CampusNetworkBridge.instance.isAvailable();
      if (!available) {
        throw StateError(
          CampusNetworkBridge.instance.loadError ?? '原生校园网核心不可用，无法测量网络质量',
        );
      }
      final data = await CampusNetworkBridge.instance.call(<String, dynamic>{
        'cmd': 'quality',
        'hosts': hosts ?? defaultDnsHosts,
        'httpsUrls': httpsUrls ?? defaultHttpsUrls,
        ...await CampusNetworkEngine.portalRoute(),
      });
      report = CampusQualityReport.fromJson(
        (data is Map) ? data.cast<String, dynamic>() : <String, dynamic>{},
      );
    }
    latestNotifier.value = report;
    await _record(report);
    return report;
  }

  /// 测速：从指定地址下载一小段数据估算带宽。
  static Future<CampusSpeedResult> speedTest({
    String url = defaultSpeedUrl,
    int maxBytes = 524288,
  }) async {
    final injected = debugSpeedTest;
    if (injected != null) return injected(url);
    final available = await CampusNetworkBridge.instance.isAvailable();
    if (!available) {
      throw StateError(
        CampusNetworkBridge.instance.loadError ?? '原生校园网核心不可用，无法测速',
      );
    }
    final data = await CampusNetworkBridge.instance.call(<String, dynamic>{
      'cmd': 'speedtest',
      'url': url,
      'maxBytes': maxBytes,
    });
    return CampusSpeedResult.fromJson(
      (data is Map) ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  static Future<void> _record(CampusQualityReport report) async {
    final entry = CampusQualityHistoryEntry(
      at: report.checkedAt,
      grade: report.grade,
      averageHttpsMs: report.averageHttpsMs,
      portalLatencyMs: report.portalLatencyMs,
      portalReachable: report.portalReachable,
    );
    final next = <CampusQualityHistoryEntry>[entry, ...historyNotifier.value];
    if (next.length > historyLimit) next.removeRange(historyLimit, next.length);
    historyNotifier.value = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      prefsHistoryKey,
      jsonEncode(next.map((item) => item.toJson()).toList(growable: false)),
    );
  }

  static void start() {
    if (_timer != null) return;
    if (!settings.enabled) return;
    _timer = Timer.periodic(
      Duration(seconds: settings.effectiveIntervalSeconds),
      (_) => _tick(),
    );
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
  }

  static bool get isRunning => _timer != null;

  static Future<void> _tick() async {
    if (_sampling) return;
    _sampling = true;
    try {
      await measureNow();
    } catch (_) {
      // 周期采样失败不打断应用，页面可通过 latest / 历史看到缺失。
    } finally {
      _sampling = false;
    }
  }

  static void resetForTest() {
    stop();
    settings = const CampusQualitySettings();
    latestNotifier.value = null;
    historyNotifier.value = const <CampusQualityHistoryEntry>[];
    debugMeasure = null;
    debugSpeedTest = null;
  }

  static List<CampusQualityHistoryEntry> _decodeHistory(String? raw) {
    if (raw == null || raw.isEmpty) return const <CampusQualityHistoryEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <CampusQualityHistoryEntry>[];
      return decoded
          .whereType<Map>()
          .map((e) => CampusQualityHistoryEntry.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false);
    } catch (_) {
      return const <CampusQualityHistoryEntry>[];
    }
  }
}

int? _asInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString());
}

double? _asDouble(Object? value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

String? _asString(Object? value) {
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

double? _average(List<int> values) {
  if (values.isEmpty) return null;
  var sum = 0;
  for (final value in values) {
    sum += value;
  }
  return sum / values.length;
}
