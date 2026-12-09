import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/pages/tools/my_study_page.dart';

/// 我的学业页首帧的冒烟测试。
///
/// 只测「未登录」这一条路径：它不触发任何网络请求，能验证页面能正常建树、
/// 给出可执行的出路（去「我的」页登录），而不是一片空白。
/// 已登录路径会真的去过 CAS，属于联调范围（见 test/live_probe.dart）。
Future<void> _settle(WidgetTester tester) async {
  // 真实的 SharedPreferences / 安全存储读取要走平台通道，得放到真实异步里跑。
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 80));
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('未绑定账号时提示去登录，而不是空白页', (tester) async {
    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: MyStudyPage()),
    ));
    // initState 里的 ensureLoaded 是异步的，等它落地。
    // ⚠️ 不能用 pumpAndSettle：首次进页面时 `_checking` 走的是**不确定进度条**，
    //    那是一个永不停止的动画，pumpAndSettle 会一直等到超时。
    await _settle(tester);

    expect(find.text('我的学业'), findsOneWidget);
    expect(find.text('请先登录统一认证账号'), findsOneWidget);
    expect(find.textContaining('「我的」页面完成登录'), findsOneWidget);
  });

  testWidgets('没有账号时刷新按钮不可用（避免点了没反应的死路）', (tester) async {
    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: MyStudyPage()),
    ));
    await _settle(tester);

    final refresh = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.refresh_rounded),
        matching: find.byType(IconButton),
      ),
    );
    expect(refresh.onPressed, isNull);
  });
}
