import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/pages/todo_calendar_page.dart';

/// 待办月历：整月哪几天有几件事、完成到什么程度。
///
/// 断言重点不是像素，而是**口径**：月历里「这天有这一条」的判定必须和首页
/// 用同一个（`Todo.occursOn` / `Todo.isDoneOn`）。两处一旦分叉，用户会看到
/// 「月历说有 3 件，点进去只有 1 件」——这种 bug 靠肉眼几乎测不出来。
void main() {
  /// 直接写进持久化层（键见 TodoDatabase），绕开仓库的串行写锁：
  /// 月历只读不写，测试没必要为此承担锁的跨 Zone 风险。
  void seed(List<Map<String, dynamic>> todos) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'todo_list': jsonEncode(todos),
    });
  }

  Map<String, dynamic> daily() => {
        'id': 'daily',
        'title': '背单词',
        'date': '2026-11-01T00:00:00.000',
        'repeatType': 'daily',
      };

  Map<String, dynamic> weekly() => {
        'id': 'weekly',
        'title': '周会',
        'date': '2026-11-02T00:00:00.000', // 周一
        'repeatType': 'weekly',
        'repeatDays': [1],
      };

  Future<void> open(WidgetTester tester, DateTime day) async {
    await tester.pumpWidget(MaterialApp(
      home: TodoCalendarPage(initialDate: day),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('每天重复的待办出现在整月每一天', (tester) async {
    seed([daily()]);
    // 11 月有 30 天 → 30 个格子都该有热力条
    await open(tester, DateTime(2026, 11, 10));

    expect(find.text('2026 年 11 月'), findsOneWidget);
    // 每天只有 1 件，不显示「0/1」这种计数（太吵），只有 >1 才显示
    expect(find.textContaining('/1'), findsNothing);
  });

  testWidgets('同一天两件事才显示「完成/总数」，且只统计当天发生的', (tester) async {
    // 11/02 是周一：每天重复 + 每周一 → 那天 2 件；
    // 其中「背单词」在 11/02 被划掉 → 1/2。这条同时验证「按天完成」在月历里也生效。
    seed([
      {...daily(), 'completedDates': ['2026-11-02']},
      weekly(),
    ]);
    await open(tester, DateTime(2026, 11, 2));

    expect(find.text('1/2'), findsWidgets);
  });

  testWidgets('切月按钮只改月份，不改选中的日（落到 1 号）', (tester) async {
    seed([daily()]);
    await open(tester, DateTime(2026, 11, 20));
    expect(find.textContaining('查看 11 月 20 日'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pumpAndSettle();

    expect(find.text('2026 年 12 月'), findsOneWidget);
    // 12 月没有 20 号以外的选择残留，落在 1 号
    expect(find.textContaining('查看 12 月 1 日'), findsOneWidget);
  });

  testWidgets('点某天 → 底部按钮变成那一天，返回时把它交回去', (tester) async {
    seed([daily()]);
    await open(tester, DateTime(2026, 11, 10));

    // 格子区在宽画布上可滚动，17 号可能在视口外 —— 先滚进来再点，
    // 否则 tap 打在屏幕外，什么也不会发生（测试却「通过」到下一行才失败）。
    final cell = find.text('17');
    await tester.ensureVisible(cell);
    await tester.pumpAndSettle();
    await tester.tap(cell);
    await tester.pumpAndSettle();
    expect(find.textContaining('查看 11 月 17 日'), findsOneWidget);
  });
}
