import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';
import 'package:xiyuan_pocket/widgets/course_table_switcher_sheet.dart';

/// 「课表方案」面板：切换 / 改名 / 删除的交互契约。
///
/// 面板只做存储层操作，返回 true 表示「有改动」——页面据此重载并联动
/// 小组件与上课提醒。这里钉住的是**面板自己的行为**，页面联动另说。
Course _c(String id, String name) => Course(
      id: id,
      name: name,
      weekday: 1,
      startSlot: 1,
      endSlot: 2,
      colorValue: 0xFFD2E5F8,
      source: CourseSource.manual,
    );

Future<void> _openSheet(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (ctx) => TextButton(
          onPressed: () => showCourseTableSwitcher(ctx),
          child: const Text('打开'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets('列出全部方案，标出当前那份', (tester) async {
    await CourseStorage.createTable(name: '我的课表', courses: [_c('a', '高数')]);
    await CourseStorage.createTable(name: '张同学的课表', courses: [
      _c('b', '大学物理'),
      _c('c', '线性代数'),
    ]);

    await _openSheet(tester);

    expect(find.text('课表方案'), findsOneWidget);
    expect(find.text('我的课表'), findsOneWidget);
    // 名字行 + 「N 门课」副标题
    expect(find.text('张同学的课表'), findsOneWidget);
    expect(find.text('2 门课'), findsOneWidget);
    expect(find.text('1 门课'), findsOneWidget);
    // 当前激活那份打勾（面板里只有一个勾）
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('点另一份就切过去，并关闭面板', (tester) async {
    await CourseStorage.createTable(name: 'A', courses: [_c('a', '甲课')]);
    final idB = await CourseStorage.createTable(name: 'B', courses: [_c('b', '乙课')]);

    await _openSheet(tester);
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();

    expect(await CourseStorage.activeTableId(), isNot(idB),
        reason: '点 A 应该切到 A');
    expect(find.text('课表方案'), findsNothing, reason: '切完要收起面板');
  });

  testWidgets('改名：输入新名字后行内立刻更新', (tester) async {
    await CourseStorage.createTable(name: '旧名字', courses: [_c('a', '甲课')]);

    await _openSheet(tester);
    await tester.tap(find.byTooltip('重命名').first);
    await tester.pumpAndSettle();

    expect(find.text('重命名课表'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '新学期');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.text('新学期'), findsOneWidget);
    expect(find.text('旧名字'), findsNothing);
    expect((await CourseStorage.activeTable()).name, '新学期');
  });

  testWidgets('空名字不提交（对话框不关、不写脏数据）', (tester) async {
    await CourseStorage.createTable(name: '原名字', courses: [_c('a', '甲课')]);

    await _openSheet(tester);
    await tester.tap(find.byTooltip('重命名').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.text('重命名课表'), findsOneWidget, reason: '空名字时对话框要留着');
    expect((await CourseStorage.activeTable()).name, '原名字');
  });

  testWidgets('删除：确认后这一份消失，激活自动落到剩下那份', (tester) async {
    await CourseStorage.createTable(name: 'A', courses: [_c('a', '甲课')]);
    await CourseStorage.createTable(name: 'B', courses: [_c('b', '乙课')]);

    await _openSheet(tester);
    // 两行各一个删除按钮，删第一行（A，非激活）
    await tester.tap(find.byTooltip('删除这份课表').first);
    await tester.pumpAndSettle();
    expect(find.text('删除课表'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('A'), findsNothing);
    expect((await CourseStorage.loadTables()).length, 1);
    expect((await CourseStorage.activeTable()).name, 'B');
  });

  testWidgets('🔴 只剩一份时不提供删除入口（存储层也不许删）', (tester) async {
    await CourseStorage.createTable(name: '唯一的一份', courses: [_c('a', '甲课')]);

    await _openSheet(tester);

    expect(find.text('唯一的一份'), findsOneWidget);
    expect(find.byTooltip('删除这份课表'), findsNothing);
    expect(await CourseStorage.deleteTable(
            (await CourseStorage.loadTables()).first.id),
        isFalse);
  });

  testWidgets('点当前这份：只收起面板，不算改动', (tester) async {
    final id = await CourseStorage.createTable(name: '当前这份', courses: [_c('a', '甲课')]);
    bool? changed;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async {
              changed = await showCourseTableSwitcher(ctx);
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('当前这份'));
    await tester.pumpAndSettle();

    expect(find.text('课表方案'), findsNothing, reason: '点当前这份应当收起面板');
    expect(changed, isFalse, reason: '没有任何写入 → 不触发页面重载与小组件/提醒联动');
    expect(await CourseStorage.activeTableId(), id);
  });

  testWidgets('非本人课表带「导入 / 手动」标记，避免误以为会被同步', (tester) async {
    await CourseStorage.createTable(name: '我的课表', courses: [_c('a', '甲课')]);
    await CourseStorage.createTable(
      name: '别人的课表',
      courses: [_c('b', '乙课')],
      kind: 'imported',
    );

    await _openSheet(tester);

    expect(find.text('导入'), findsOneWidget);
    expect(find.text('我的课表'), findsOneWidget);
  });
}
