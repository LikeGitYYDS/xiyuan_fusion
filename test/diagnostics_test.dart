import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/pages/diagnostics_page.dart';
import 'package:xiyuan_pocket/services/app_log.dart';
import 'package:xiyuan_pocket/services/diagnostics_service.dart';

void main() {
  setUp(() {
    AppLog.resetForTest();
    DiagnosticsService.resetForTest();
  });

  tearDown(() {
    DiagnosticsService.resetForTest();
  });

  test('日志条目格式化为一行文本', () {
    final entry = AppLogEntry(
      at: DateTime(2026, 11, 19, 16, 5, 3),
      level: AppLogLevel.error,
      category: AppLogCategory.campusNetwork,
      message: '原生核心检测失败',
      detail: 'timeout\nretry',
    );
    expect(entry.timeText, '16:05:03');
    expect(entry.toLine(),
        '2026-11-19 16:05:03 [E][校园网] 原生核心检测失败 | timeout retry');
    expect(entry.matchesKeyword('原生'), isTrue);
    expect(entry.matchesKeyword('retry'), isTrue);
    expect(entry.matchesKeyword('不存在'), isFalse);
    expect(entry.matchesKeyword(''), isTrue);
  });

  test('环形缓冲最多保留 500 条并支持级别/分类/关键词筛选', () {
    for (var i = 0; i < 510; i++) {
      AppLog.info('第 $i 条', category: AppLogCategory.storage);
    }
    expect(AppLog.entries.length, AppLog.maxEntries);
    expect(AppLog.entries.first.message, '第 10 条');

    AppLog.error('校园网失败', category: AppLogCategory.campusNetwork);
    AppLog.warn('网络一般', category: AppLogCategory.campusNetwork);
    final errors = AppLog.filter(levels: {AppLogLevel.error});
    expect(errors.length, 1);
    expect(errors.single.message, '校园网失败');

    final network = AppLog.filter(categories: {AppLogCategory.campusNetwork});
    expect(network.length, 2);

    final keyword = AppLog.filter(keyword: '网络一般');
    expect(keyword.length, 1);
    expect(keyword.single.level, AppLogLevel.warn);
  });

  test('清空日志后内存为空', () async {
    AppLog.info('一');
    AppLog.info('二');
    expect(AppLog.entries.length, 2);
    await AppLog.clear(deleteFiles: false);
    expect(AppLog.entries, isEmpty);
  });

  test('诊断报告包含运行环境、校园网状态与本地数据段落', () async {
    AppLog.info('测试日志条目', category: AppLogCategory.app);
    final report = await DiagnosticsService.buildReport();
    expect(report, contains('掌上锡院 · 诊断报告'));
    expect(report, contains('## 运行环境'));
    expect(report, contains('原生校园网核心'));
    expect(report, contains('## 校园网状态'));
    expect(report, contains('## 本地数据'));
    expect(report, contains('日志仅保存在本机'));
  });

  test('导出诊断包写入报告与运行日志', () async {
    final dir = await Directory.systemTemp.createTemp('zsy_diagnostics_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    DiagnosticsService.debugExportDirectory = dir.path;
    AppLog.info('导出前的测试日志', category: AppLogCategory.storage);
    final path = await DiagnosticsService.export();
    expect(path, isNotNull);
    final file = File(path!);
    expect(await file.exists(), isTrue);
    expect(file.uri.pathSegments.last, startsWith('掌上锡院诊断_'));
    final text = await file.readAsString();
    expect(text, contains('掌上锡院 · 诊断报告'));
    expect(text, contains('## 运行日志'));
    expect(text, contains('导出前的测试日志'));
  });

  testWidgets('诊断页渲染状态诊断与筛选区', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppLog.info('页面渲染测试', category: AppLogCategory.ui);
    await tester.pumpWidget(
      const MaterialApp(home: DiagnosticsPage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('日志与诊断'), findsOneWidget);
    expect(find.text('状态诊断'), findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);
    expect(find.text('运行日志'), findsOneWidget);
    expect(find.text('页面渲染测试'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}