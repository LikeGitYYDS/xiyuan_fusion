import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/pages/add_todo_sheet.dart';
import 'package:xiyuan_pocket/repositories/todo_repository.dart';

/// 标题里写自然语言 → 表单自动填日期/时间，保存后标题被清洗。
///
/// 这条交互的关键不是「解析对不对」（解析器有独立单测），
/// 而是**表单有没有真的用上解析结果**，以及会不会偷偷改掉用户看到的内容 ——
/// 所以这里断言「保存进库的标题」和「事前显示出的识别提示」。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  /// 按真实用法弹出面板。
  ///
  /// ⚠️ 不能用 `home: AddTodoSheet(...)`：面板保存成功后会 `Navigator.pop`，
  ///    直接当根路由就变成「pop 掉唯一的路由」，导航器进入不收敛状态，
  ///    后续 `pumpAndSettle` 永远等不到稳态（表现是 timed out，不是崩溃）。
  ///
  /// ⚠️ 写锁重置必须在这里做，**不能放 setUp**：`setUp` 跑在用例的 FakeAsync
  ///    时间区之外，在那里新建的 Future 属于外层真实 Zone，用例里再往它上头挂
  ///    `.then` 就永远等不到调度 —— 表现为「保存点了没反应、数据一条没进」。
  Future<void> openSheet(WidgetTester tester) async {
    TodoRepository.resetWriteLockForTest(); // 见 resetWriteLockForTest 注释
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: ctx,
              isScrollControlled: true,
              builder: (_) => AddTodoSheet(initialDate: DateTime(2026, 11, 21)),
            ),
            child: const Text('打开表单'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开表单'));
    await tester.pumpAndSettle();
  }

  /// 点「保存」，并把保存后的收尾动画推完。
  ///
  /// 两个坑：
  ///   1. 必须先把按钮滚进视口 —— 表单比默认测试画布（800×600）高，
  ///      直接 tap 会打在视口外，测试不报错但什么也没保存；
  ///   2. 不能只靠 `pumpAndSettle` —— 保存成功后有 520ms 的展示延迟，
  ///      期间没有任何动画帧，`pumpAndSettle` 会在这段「静止」里提前返回，
  ///      定时器留着没跑，测试结束时被判为 Timer 泄漏。
  ///      所以显式把这段假时钟推过去。
  Future<void> tapSave(WidgetTester tester) async {
    final btn = find.widgetWithText(ElevatedButton, '保存');
    await tester.ensureVisible(btn);
    await tester.pumpAndSettle();
    await tester.tap(btn);
    await tester.pump(); // 进入「保存中」
    await tester.pump(const Duration(milliseconds: 400)); // 成功态动画
    await tester.pump(const Duration(milliseconds: 700)); // 520ms 展示延迟到点
    await tester.pump(const Duration(milliseconds: 400)); // 退场动画
  }

  testWidgets('「明天下午3点交作业」→ 显示识别提示，保存后标题为「交作业」', (tester) async {
    await openSheet(tester);

    await tester.enterText(find.byType(TextField).first, '明天下午3点交作业');
    await tester.pumpAndSettle();

    // 必须事前告诉用户「标题会被改写成什么」，否则等于偷偷删内容
    expect(find.textContaining('已识别'), findsOneWidget);
    expect(find.textContaining('标题存为「交作业」'), findsOneWidget);

    await tapSave(tester);

    final saved = (await TodoRepository.instance.getAll()).single;
    expect(saved.title, '交作业');
    // 「明天」由解析器按**真实时钟**推算（不信 initialDate），
    // 所以预期日期要跟着今天走，写死 11/22 会隔天就红。
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    expect(saved.date.year, tomorrow.year);
    expect(saved.date.month, tomorrow.month);
    expect(saved.date.day, tomorrow.day);
    // 「下午3点」→ 15:00，并且顺手打开了提醒
    expect(saved.reminderTime, isNotNull);
    expect(saved.reminderTime!.hour, 15);
    expect(saved.reminderTime!.minute, 0);
  });

  testWidgets('没有时间描述 → 不显示提示，标题原样保存', (tester) async {
    await openSheet(tester);

    await tester.enterText(find.byType(TextField).first, '交高数作业');
    await tester.pumpAndSettle();
    expect(find.textContaining('已识别'), findsNothing);

    await tapSave(tester);

    final saved = (await TodoRepository.instance.getAll()).single;
    expect(saved.title, '交高数作业');
    expect(saved.reminderTime, isNull);
  });

  testWidgets('标题只有时间 → 退回原文，不会存成空标题', (tester) async {
    await openSheet(tester);

    await tester.enterText(find.byType(TextField).first, '明天3点');
    await tester.pumpAndSettle();

    await tapSave(tester);

    final saved = (await TodoRepository.instance.getAll()).single;
    expect(saved.title, '明天3点', reason: '清洗后为空时必须用原文，否则待办没有标题');
  });
}
