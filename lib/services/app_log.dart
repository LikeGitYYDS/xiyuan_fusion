import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 日志级别。数值越大越严重，用于筛选与默认留存策略。
enum AppLogLevel { debug, info, warn, error }

extension AppLogLevelX on AppLogLevel {
  String get label {
    switch (this) {
      case AppLogLevel.debug:
        return '调试';
      case AppLogLevel.info:
        return '信息';
      case AppLogLevel.warn:
        return '警告';
      case AppLogLevel.error:
        return '错误';
    }
  }

  String get shortLabel {
    switch (this) {
      case AppLogLevel.debug:
        return 'D';
      case AppLogLevel.info:
        return 'I';
      case AppLogLevel.warn:
        return 'W';
      case AppLogLevel.error:
        return 'E';
    }
  }
}

/// 日志分类：与融合方案「日志与诊断」的筛选维度对应。
enum AppLogCategory { app, campusNetwork, campusLife, notification, storage, ui }

extension AppLogCategoryX on AppLogCategory {
  String get label {
    switch (this) {
      case AppLogCategory.app:
        return '应用';
      case AppLogCategory.campusNetwork:
        return '校园网';
      case AppLogCategory.campusLife:
        return '校园生活';
      case AppLogCategory.notification:
        return '通知提醒';
      case AppLogCategory.storage:
        return '本地数据';
      case AppLogCategory.ui:
        return '界面';
    }
  }
}

class AppLogEntry {
  AppLogEntry({
    required this.at,
    required this.level,
    required this.category,
    required this.message,
    this.detail,
  });

  final DateTime at;
  final AppLogLevel level;
  final AppLogCategory category;
  final String message;
  final String? detail;

  bool matchesKeyword(String keyword) {
    final q = keyword.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (message.toLowerCase().contains(q)) return true;
    final d = detail;
    return d != null && d.toLowerCase().contains(q);
  }

  String get timeText {
    String two(int v) => v < 10 ? '0$v' : '$v';
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  String get dateTimeText {
    String two(int v) => v < 10 ? '0$v' : '$v';
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  /// 一行文本（写入文件与诊断包使用）。
  String toLine() {
    final buffer = StringBuffer()
      ..write(dateTimeText)
      ..write(' [')
      ..write(level.shortLabel)
      ..write('][')
      ..write(category.label)
      ..write('] ')
      ..write(message);
    final d = detail;
    if (d != null && d.isNotEmpty) {
      buffer.write(' | ');
      buffer.write(d.replaceAll('\n', ' '));
    }
    return buffer.toString();
  }
}

/// 应用内轻量日志。
///
/// 设计目标：不引入第三方日志依赖；内存环形缓冲（[maxEntries] 条）供诊断页实时筛选，
/// 同时按天追加到应用支持目录下的 `logs/app-YYYY-MM-DD.log`，保留 [retentionDays] 天。
/// 文件写入全部失败静默（例如测试环境没有 path_provider 插件）。
class AppLog {
  AppLog._();

  static const int maxEntries = 500;
  static const int retentionDays = 7;

  static final List<AppLogEntry> _entries = <AppLogEntry>[];
  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);
  static Directory? _logDirectory;
  static bool _initialized = false;
  static bool _persistEnabled = true;

  /// 内存中的日志（按时间从旧到新）。
  static List<AppLogEntry> get entries => List<AppLogEntry>.unmodifiable(_entries);

  static Future<void> init({bool captureFrameworkErrors = true}) async {
    if (_initialized) return;
    _initialized = true;
    if (captureFrameworkErrors) {
      FlutterError.onError = (details) {
        error(
          details.exceptionAsString(),
          category: AppLogCategory.app,
          detail: details.stack?.toString(),
        );
        FlutterError.presentError(details);
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        AppLog.error(
          '未捕获异常: $error',
          category: AppLogCategory.app,
          detail: stack.toString(),
        );
        return false;
      };
    }
    info('应用启动', category: AppLogCategory.app);
    await _prepareDirectory();
  }

  static Future<void> _prepareDirectory() async {
    if (!_persistEnabled) return;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}logs');
      if (!await dir.exists()) await dir.create(recursive: true);
      _logDirectory = dir;
      await _cleanupOldFiles();
    } catch (_) {
      _logDirectory = null;
    }
  }

  static Future<void> _cleanupOldFiles() async {
    final dir = _logDirectory;
    if (dir == null) return;
    try {
      final deadline = DateTime.now().subtract(const Duration(days: retentionDays));
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        final match = RegExp(r'app-(\d{4})-(\d{2})-(\d{2})\.log').firstMatch(name);
        if (match == null) continue;
        final date = DateTime(
          int.parse(match.group(1)!),
          int.parse(match.group(2)!),
          int.parse(match.group(3)!),
        );
        if (date.isBefore(deadline)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static void debug(
    String message, {
    AppLogCategory category = AppLogCategory.app,
    String? detail,
  }) =>
      log(AppLogLevel.debug, category, message, detail: detail);

  static void info(
    String message, {
    AppLogCategory category = AppLogCategory.app,
    String? detail,
  }) =>
      log(AppLogLevel.info, category, message, detail: detail);

  static void warn(
    String message, {
    AppLogCategory category = AppLogCategory.app,
    String? detail,
  }) =>
      log(AppLogLevel.warn, category, message, detail: detail);

  static void error(
    String message, {
    AppLogCategory category = AppLogCategory.app,
    String? detail,
  }) =>
      log(AppLogLevel.error, category, message, detail: detail);

  static void log(
    AppLogLevel level,
    AppLogCategory category,
    String message, {
    String? detail,
  }) {
    final entry = AppLogEntry(
      at: DateTime.now(),
      level: level,
      category: category,
      message: message,
      detail: detail,
    );
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    revisionNotifier.value++;
    if (kDebugMode) {
      debugPrint('[${entry.level.shortLabel}] ${entry.category.label} ${entry.message}');
    }
    _append(entry);
  }

  static void _append(AppLogEntry entry) {
    if (!_persistEnabled) return;
    final dir = _logDirectory;
    if (dir == null) return;
    unawaited(() async {
      try {
        final d = entry.at;
        String two(int v) => v < 10 ? '0$v' : '$v';
        final name = 'app-${d.year}-${two(d.month)}-${two(d.day)}.log';
        final file = File('${dir.path}${Platform.pathSeparator}$name');
        await file.writeAsString('${entry.toLine()}\n', mode: FileMode.append, flush: false);
      } catch (_) {}
    }());
  }

  static List<AppLogEntry> filter({
    Set<AppLogLevel>? levels,
    Set<AppLogCategory>? categories,
    String keyword = '',
  }) {
    return _entries.where((entry) {
      if (levels != null && levels.isNotEmpty && !levels.contains(entry.level)) {
        return false;
      }
      if (categories != null &&
          categories.isNotEmpty &&
          !categories.contains(entry.category)) {
        return false;
      }
      return entry.matchesKeyword(keyword);
    }).toList();
  }

  static Future<void> clear({bool deleteFiles = true}) async {
    _entries.clear();
    revisionNotifier.value++;
    if (!deleteFiles) return;
    final dir = _logDirectory;
    if (dir == null) return;
    try {
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static Future<Directory?> get logDirectoryForTest async {
    if (!_persistEnabled) return null;
    if (_logDirectory == null) await _prepareDirectory();
    return _logDirectory;
  }

  /// 供测试注入纯内存模式（不触碰 path_provider）。
  @visibleForTesting
  static void resetForTest({bool persist = false}) {
    _entries.clear();
    revisionNotifier.value++;
    _initialized = false;
    _persistEnabled = persist;
    _logDirectory = null;
  }
}