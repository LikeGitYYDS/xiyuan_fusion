import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../repositories/todo_repository.dart';
import 'app_log.dart';
import 'campus_network/campus_auto_reconnect.dart';
import 'campus_network/campus_network_engine.dart';
import 'campus_network/campus_network_types.dart';
import 'campus_network/campus_network_quality.dart';
import 'campus_network/campus_schedule.dart';
import 'course_storage.dart';
import 'desktop_shell_service.dart';

/// 一次状态诊断的结果，可直接转成可读文本。
class DiagnosticsSnapshot {
  DiagnosticsSnapshot({
    required this.generatedAt,
    required this.appVersion,
    required this.platformText,
    required this.nativeAvailable,
    required this.nativeVersion,
    required this.nativeError,
    required this.portalUrl,
    required this.campusStatusText,
    required this.campusMessage,
    required this.campusUid,
    required this.campusCheckedAt,
    required this.autoReconnectEnabled,
    required this.autoReconnectInterval,
    required this.autoReconnectState,
    required this.scheduleCount,
    required this.qualitySummary,
    required this.qualityHistoryCount,
    required this.courseCount,
    required this.todoCount,
    required this.logCount,
    required this.desktopSupported,
    required this.closeToTray,
    required this.autoStart,
  });

  final DateTime generatedAt;
  final String appVersion;
  final String platformText;
  final bool nativeAvailable;
  final String? nativeVersion;
  final String? nativeError;
  final String portalUrl;
  final String campusStatusText;
  final String campusMessage;
  final String? campusUid;
  final DateTime? campusCheckedAt;
  final bool autoReconnectEnabled;
  final int autoReconnectInterval;
  final String autoReconnectState;
  final int scheduleCount;
  final String qualitySummary;
  final int qualityHistoryCount;
  final int courseCount;
  final int todoCount;
  final int logCount;
  final bool desktopSupported;
  final bool closeToTray;
  final bool autoStart;

  String get timeText {
    String two(int v) => v < 10 ? '0$v' : '$v';
    final d = generatedAt;
    return '${d.year}-${two(d.month)}-${two(d.day)} '
        '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  String get nativeText {
    if (!nativeAvailable) {
      return nativeError == null ? '不可用' : '不可用（$nativeError）';
    }
    return nativeVersion == null ? '可用' : '可用 v$nativeVersion';
  }

  String get campusCheckedText {
    final at = campusCheckedAt;
    if (at == null) return '尚未检测';
    String two(int v) => v < 10 ? '0$v' : '$v';
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  String toText() {
    final buffer = StringBuffer()
      ..writeln('掌上锡院 · 诊断报告')
      ..writeln('生成时间: $timeText')
      ..writeln('应用版本: $appVersion')
      ..writeln('运行平台: $platformText')
      ..writeln()
      ..writeln('## 运行环境')
      ..writeln('- 原生校园网核心: $nativeText')
      ..writeln('- Portal 地址: $portalUrl')
      ..writeln('- 桌面托盘: ${desktopSupported ? '支持' : '不支持'}')
      ..writeln('- 关闭窗口后后台运行: ${closeToTray ? '开启' : '关闭'}')
      ..writeln('- 开机自动启动: ${autoStart ? '开启' : '关闭'}')
      ..writeln()
      ..writeln('## 校园网状态')
      ..writeln('- 状态: $campusStatusText')
      ..writeln('- 说明: $campusMessage')
      ..writeln('- 在线账号: ${campusUid ?? '未登录/未获取'}')
      ..writeln('- 最近检测: $campusCheckedText')
      ..writeln('- 自动重连: ${autoReconnectEnabled ? '开启' : '关闭'}（间隔 ${autoReconnectInterval ~/ 60} 分钟）')
      ..writeln('- 自动重连状态: $autoReconnectState')
      ..writeln('- 定时任务规则: $scheduleCount 条')
      ..writeln('- 网络质量: $qualitySummary')
      ..writeln('- 网络质量历史: $qualityHistoryCount 条')
      ..writeln()
      ..writeln('## 本地数据')
      ..writeln('- 课程: $courseCount 门')
      ..writeln('- 待办: $todoCount 条')
      ..writeln('- 内存日志: $logCount 条')
      ..writeln()
      ..writeln('## 说明')
      ..writeln('- 诊断包不包含密码、Cookie、令牌等敏感内容。')
      ..writeln('- 日志仅保存在本机，保留 ${AppLog.retentionDays} 天，可随时清空。');
    return buffer.toString();
  }
}

class DiagnosticsService {
  DiagnosticsService._();

  /// 测试可注入导出目录，避免依赖 path_provider 插件。
  static String? debugExportDirectory;

  static Future<DiagnosticsSnapshot> collect() async {
    var version = '1.0.1';
    try {
      final info = await PackageInfo.fromPlatform();
      version = '${info.version}+${info.buildNumber}';
    } catch (_) {}

    try {
      await CampusNetworkEngine.init();
    } catch (_) {}

    final campus = CampusNetworkEngine.lastSnapshot;
    var autoSettings = const AutoReconnectSettings();
    try {
      autoSettings = await CampusAutoReconnect.load();
    } catch (_) {}
    try {
      await CampusScheduleService.load();
    } catch (_) {}
    final quality = CampusNetworkQualityService.latest;
    try {
      await CampusNetworkQualityService.load();
    } catch (_) {}

    var courseCount = 0;
    try {
      courseCount = (await CourseStorage.loadCourses()).length;
    } catch (_) {}
    var todoCount = 0;
    try {
      todoCount = (await TodoRepository.instance.getAll()).length;
    } catch (_) {}

    var desktop = DesktopShellService.fallback;
    try {
      desktop = await DesktopShellService.load();
    } catch (_) {}

    return DiagnosticsSnapshot(
      generatedAt: DateTime.now(),
      appVersion: version,
      platformText: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      nativeAvailable: CampusNetworkEngine.nativeAvailable,
      nativeVersion: CampusNetworkEngine.nativeVersion,
      nativeError: CampusNetworkEngine.nativeError,
      portalUrl: CampusNetworkEngine.portalUrl,
      campusStatusText: campus?.status.label ?? '尚无检测结果',
      campusMessage: campus?.message ?? '—',
      campusUid: campus?.uid,
      campusCheckedAt: campus?.checkedAt,
      autoReconnectEnabled: autoSettings.enabled,
      autoReconnectInterval: autoSettings.intervalSeconds,
      autoReconnectState: CampusAutoReconnect.state.summary,
      scheduleCount: CampusScheduleService.rules.length,
      qualitySummary: quality?.summary ?? '尚无测量记录',
      qualityHistoryCount: CampusNetworkQualityService.history.length,
      courseCount: courseCount,
      todoCount: todoCount,
      logCount: AppLog.entries.length,
      desktopSupported: DesktopShellService.supported,
      closeToTray: desktop.closeToTray,
      autoStart: desktop.autoStart,
    );
  }

  static Future<String> buildReport() async {
    final snapshot = await collect();
    return snapshot.toText();
  }

  static Future<Directory?> _exportDirectory() async {
    final override = debugExportDirectory;
    if (override != null) {
      final dir = Directory(override);
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }
    try {
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        final downloads = await getDownloadsDirectory();
        if (downloads != null) return downloads;
      }
      return await getApplicationDocumentsDirectory();
    } catch (_) {
      return null;
    }
  }

  /// 导出诊断包（报告 + 当前内存日志），返回文件路径；无法写入返回 null。
  static Future<String?> export() async {
    final dir = await _exportDirectory();
    if (dir == null) return null;
    final snapshot = await collect();
    final buffer = StringBuffer(snapshot.toText());
    buffer.writeln();
    buffer.writeln('## 运行日志（最近 ${AppLog.entries.length} 条）');
    if (AppLog.entries.isEmpty) {
      buffer.writeln('（暂无日志）');
    } else {
      for (final entry in AppLog.entries) {
        buffer.writeln(entry.toLine());
      }
    }
    final d = snapshot.generatedAt;
    String two(int v) => v < 10 ? '0$v' : '$v';
    final name = '掌上锡院诊断_${d.year}${two(d.month)}${two(d.day)}_'
        '${two(d.hour)}${two(d.minute)}${two(d.second)}.txt';
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    try {
      await file.writeAsString(buffer.toString(), flush: true);
      AppLog.info('导出诊断包: ${file.path}', category: AppLogCategory.app);
      return file.path;
    } catch (error) {
      AppLog.warn('导出诊断包失败: $error', category: AppLogCategory.app);
      return null;
    }
  }

  static Future<void> clearLogs() => AppLog.clear();

  static void resetForTest() {
    debugExportDirectory = null;
  }
}