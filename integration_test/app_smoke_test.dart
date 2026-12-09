// 真机端到端冒烟测试。Windows 桌面（左侧栏形态）与 Android 模拟器/真机
// （底部导航形态）都能跑，同一份流程覆盖两种响应式布局。
//
// 走一条真实用户会走的路：启动 → 过免责声明 → 五个 Tab 转一圈 →
// 课表方案面板 → 服务页学业入口。不碰教务/校园网（需要真实账号，且会改远端状态）。
//
// 刻意只写**一个** testWidgets：
//   integration_test 全程在同一个 app 进程里跑，每个用例都调一次 app.main()
//   会不断 runApp 新树，旧的 Navigator / Overlay 状态跟着残留（实测会出现
//   ModalBarrier 压住页面，导致后面每次 tap 只留一条 warnIfMissed）。
//   一条连续流程既贴近真实使用，也避开这种跨用例污染。
//
// 跑法（仓库路径含中文，先映射 ASCII 盘符，否则 linker 解析失败）：
//   subst W: "C:\src"
//   flutter test integration_test/app_smoke_test.dart -d windows
//   subst W: /D
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:xiyuan_pocket/main.dart' as app;
import 'package:xiyuan_pocket/app.dart';
import 'package:xiyuan_pocket/pages/splash_page.dart';
import 'package:xiyuan_pocket/widgets/desktop_sidebar.dart';

/// 真机跑不能用 pumpAndSettle：application 里有一堆周期定时器
/// （课程提醒、校园网定时任务、网络质量采样），永远等不到「没有待处理帧」。
/// 改用「真实等待 + pump」推进。
Future<void> settle(WidgetTester tester,
    {Duration wait = const Duration(milliseconds: 900)}) async {
  await Future<void>.delayed(wait);
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 等条件成立。启动耗时在不同设备上差得很远 —— Android 首次运行要把内置快照
/// 写进缓存（`SeedData.ensureApplied()`，实测模拟器上 3~9 秒），而且那一步在
/// `runApp()` 之前，屏幕上什么都不动。固定 sleep 一定会在某个平台上不够。
Future<void> waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 45),
  required String reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('等待超时（${timeout.inSeconds}s）：$reason');
}

/// 与 [waitUntil] 相同，但超时后不失败、只返回当前判定结果。
/// 用于「可能会出现、也可能不出现」的 UI（比如已经点过「不再提醒」的免责声明）。
Future<bool> waitUntilOptional(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  return condition();
}

/// 导航容器：桌面宽屏是左侧 DesktopSidebar，手机是底部那条带 Key 的自定义
/// 导航条（一排 _NavButton，不是 Material 的 NavigationBar，按类型找不到）。
bool navVisible() =>
    find.byType(DesktopSidebar).evaluate().isNotEmpty ||
    find.byKey(const ValueKey('bottomNav')).evaluate().isNotEmpty;

/// 按索引点导航项。
///
/// 不能按文字定位：两套布局的文案根本不一致 —— 桌面侧栏第 5 项是「我的」，
/// 手机底部是「用户」；手机中间的课表还是个纯图标按钮（`_CenterCourseButton`），
/// 压根没有文字。所以两边统一下发 `nav-<index>` 这个 Key。
Future<void> tapNav(WidgetTester tester, int index, String name) async {
  final target = find.byKey(ValueKey('nav-$index'));
  expect(target, findsOneWidget,
      reason: '导航栏里找不到「$name」(nav-$index)');
  await tester.tap(target);
  await settle(tester, wait: const Duration(milliseconds: 1100));

  // 课表页 initState 的 postFrameCallback 会弹「温馨提示」（教务 0:00-6:00
  // 不可用），barrierDismissible=false —— 不点掉的话，紧跟着的下一次侧栏
  // 点击必然落空（实测：错的那一次总是跟在「课表」后面，换个 Tab 顺序错位
  // 也跟着走，才定位到这里）。
  final notice = find.text('我知道了');
  if (await waitUntilOptional(tester, () => notice.evaluate().isNotEmpty,
      timeout: const Duration(seconds: 3))) {
    await tester.tap(notice.first);
    await settle(tester, wait: const Duration(milliseconds: 500));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('真机冒烟：启动 → 五个 Tab → 课表方案 → 学业入口', (tester) async {
    app.main();
    // 启动期：main() 在 runApp 之前要 await 日志 / 通知 / 内置快照三件事。
    // Android 首次运行实测 3~9 秒（模拟器上 SeedData 写缓存尤其慢），
    // 这段时间屏幕上什么都不动，所以等「导航真的出现」，别睡固定时长。
    await waitUntil(tester, navVisible,
        reason: '启动后一直没出现导航栏（main() 的初始化被卡住了？）');

    // 首次启动的免责声明（barrierDismissible=false）会吞掉全部点击，必须先过掉。
    // 它由 MainApp.initState 的 postFrameCallback 异步触发，比导航晚一步；
    // 点过「不再提醒」之后就不会再弹，所以这里超时不报错。
    final ack = find.text('我已知晓并继续使用');
    if (await waitUntilOptional(tester, () => ack.evaluate().isNotEmpty)) {
      await tester.tap(ack.first);
      await settle(tester, wait: const Duration(milliseconds: 700));
    }
    expect(ack, findsNothing, reason: '免责声明没关掉，后续点击都会被 barrier 吞掉');

    // 桌面宽屏走左侧固定栏，窄屏（手机）走底部导航——两种形态至少命中一种
    final hasRail = find.byType(DesktopSidebar).evaluate().isNotEmpty;
    final hasBar =
        find.byKey(const ValueKey('bottomNav')).evaluate().isNotEmpty;
    if (!hasRail && !hasBar) {
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .where((s) => s != null)
          .take(15)
          .toList();
      debugPrint('DIAG splash=${find.byType(SplashPage).evaluate().length} '
          'mainapp=${find.byType(MainApp).evaluate().length} '
          'scaffold=${find.byType(Scaffold).evaluate().length} '
          'texts=$texts');
    }
    expect(hasRail || hasBar, isTrue, reason: '既没有侧边栏也没有底部导航');

    // 1) 五个 Tab 依次打开，不能出现渲染异常
    const tabs = [(1, '消息'), (2, '课表'), (3, '服务'), (4, '用户'), (0, '首页')];
    for (final (index, name) in tabs) {
      await tapNav(tester, index, name);
      expect(find.byType(ErrorWidget), findsNothing,
          reason: '切到「$name」后出现 ErrorWidget（渲染异常）');
    }

    // 2) 课表页：顶栏胶囊 → 方案面板
    await tapNav(tester, 2, '课表');
    final chip = find.byKey(const ValueKey('courseTableChip'));
    expect(chip, findsOneWidget, reason: '顶栏应有课表方案胶囊');
    await tester.tap(chip);
    await settle(tester, wait: const Duration(milliseconds: 1000));
    expect(find.text('课表方案'), findsWidgets, reason: '应弹出「课表方案」面板');
    expect(find.text('新建空白课表'), findsWidgets,
        reason: '面板应有「新建空白课表」入口');

    // 点面板外关掉，避免它挡住后面切 Tab
    await tester.tapAt(const Offset(12, 12));
    await settle(tester, wait: const Duration(milliseconds: 700));

    // 3) 服务页：能看到「我的学业」入口（本轮新增模块）
    await tapNav(tester, 3, '服务');
    await settle(tester, wait: const Duration(milliseconds: 1200));
    expect(find.text('我的学业'), findsWidgets, reason: '服务页应列出「我的学业」');

    // 4) 导入面板三个入口：教务 / PDF / 实验课（后两个是本轮新增）。
    //    刻意放到最后：这个面板是 isScrollControlled 的高面板，点空白关不干净，
    //    放在中间会挡住后续点击（实测会把「服务」那一步挤掉）。
    await tapNav(tester, 2, '课表');
    final importBtn = find.byTooltip('从教务系统导入');
    expect(importBtn, findsOneWidget, reason: '课表页右上角应有导入按钮');
    await tester.tap(importBtn);
    await settle(tester, wait: const Duration(milliseconds: 1000));
    expect(find.text('导入课程'), findsWidgets, reason: '应弹出导入方式面板');
    expect(find.text('从 PDF 课表导入'), findsWidgets, reason: '缺少 PDF 导入入口');
    expect(find.text('从实验管理系统导入'), findsWidgets, reason: '缺少实验课导入入口');
  });
}
