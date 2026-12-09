import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/app.dart';
import 'package:xiyuan_pocket/pages/course_table_home_page.dart';
import 'package:xiyuan_pocket/pages/toolbox_page.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';
import 'package:xiyuan_pocket/theme/app_theme.dart';
import 'package:xiyuan_pocket/widgets/course_grid_widgets.dart';
import 'package:xiyuan_pocket/widgets/desktop_sidebar.dart';

/// 桌面宽屏外壳（阶段 1「Windows 基线」）的自动化验证：
/// - 宽窗口（>= 900）走左侧栏 + 内容双栏，不渲染底部导航；
/// - 窄窗口仍走原底部导航；
/// - 点侧栏能切到课表 / 服务页（懒加载 + 保活不破坏）。
///
/// 说明：这里只验证外壳与切页，不触发真实网络；各页面 init 中的请求
/// 在测试环境下由各自的 try/catch 兜底。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'disclaimer_dismissed': true,
      'jwgl_notice_dismissed': true,
    });
  });

  Future<void> pumpAt(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          title: '掌上锡院',
          theme: AppTheme.lightTheme,
          home: const MainApp(),
        ),
      ),
    );
    // 首帧 + postFrameCallback（免责声明已置为已读，不会再弹窗）
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> tearDownTree(WidgetTester tester) async {
    // 卸载整棵树，触发各 State.dispose（取消计时器），避免 pending timer 报警。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('宽窗口走桌面侧栏双栏布局', (tester) async {
    await pumpAt(tester, const Size(1280, 800));

    expect(find.byType(DesktopSidebar), findsOneWidget);
    // 品牌文字只在侧栏断言：首页 AppBar 也有一处「掌上锡院」。
    expect(
      find.descendant(of: find.byType(DesktopSidebar), matching: find.text('掌上锡院')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(DesktopSidebar), matching: find.text('无锡学院')),
      findsOneWidget,
    );

    for (final label in ['首页', '消息', '课表', '服务', '我的']) {
      expect(
        find.descendant(
          of: find.byType(DesktopSidebar),
          matching: find.text(label),
        ),
        findsOneWidget,
        reason: '侧栏应包含「$label」',
      );
    }

    await tearDownTree(tester);
  });

  testWidgets('窄窗口保持移动端底部导航', (tester) async {
    await pumpAt(tester, const Size(480, 900));

    expect(find.byType(DesktopSidebar), findsNothing);
    // 移动端导航项在低栏里，用「用户」标签区分侧栏的「我的」。
    expect(find.text('用户'), findsOneWidget);

    await tearDownTree(tester);
  });

  testWidgets('点侧栏可切到课表页与服务页', (tester) async {
    await pumpAt(tester, const Size(1280, 800));

    await tester.tap(find.descendant(
      of: find.byType(DesktopSidebar),
      matching: find.text('课表'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(CourseTableHomePage), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.byType(DesktopSidebar),
      matching: find.text('服务'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(ToolboxPage), findsOneWidget);

    await tearDownTree(tester);
  });

  testWidgets('桌面端可在课表页新增课程（编辑课表可用）', (tester) async {
    await pumpAt(tester, const Size(1280, 800));

    // 进入课表页。
    await tester.tap(find.descendant(
      of: find.byType(DesktopSidebar),
      matching: find.text('课表'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 点一个空白课时格 → 弹出「添加课程」表单（预填星期/节次）。
    await tester.tap(find.byType(CourseDayCell).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('课程名称')), findsOneWidget);

    // 输入课程名并保存。
    await tester.enterText(find.descendant(of: dialog, matching: find.byType(TextField)).first, '高等数学');
    await tester.pump();
    final addBtn = find.descendant(of: dialog, matching: find.text('添加'));
    await tester.ensureVisible(addBtn);
    await tester.pump();
    await tester.tap(addBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 课程应出现在课表里，表单已关闭、数据已落库。
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('高等数学'), findsWidgets);
    final saved = await CourseStorage.loadCourses();
    expect(saved.any((c) => c.name == '高等数学'), isTrue);

    await tearDownTree(tester);
  });
}
