import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/pages/tools/campus_network_page.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_account_store.dart';
import 'package:xiyuan_pocket/services/service_catalog.dart';
import 'package:xiyuan_pocket/services/tool_navigator.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CampusNetworkSnapshot', () {
    test('camelCase PortalStatus 映射为 online', () {
      final snapshot = CampusNetworkSnapshot.fromPortalStatus({
        'reachable': true,
        'loginAvailable': false,
        'online': true,
        'message': '已登录',
        'uid': '2023123456@telecom',
      });
      expect(snapshot.status, CampusNetStatus.online);
      expect(snapshot.online, isTrue);
      expect(snapshot.uid, '2023123456@telecom');
      expect(snapshot.fromNative, isTrue);
    });

    test('snake_case PortalStatus 与兼容探测字段都可解析', () {
      final captive = CampusNetworkSnapshot.fromPortalStatus({
        'reachable': true,
        'login_available': true,
        'online': false,
        'message': '未认证',
      });
      expect(captive.status, CampusNetStatus.captive);
      expect(captive.loginAvailable, isTrue);

      final offCampus = CampusNetworkSnapshot.fromPortalStatus({
        'reachable': false,
        'online': false,
        'message': '不可达',
        'error_kind': 'timeout',
      });
      expect(offCampus.status, CampusNetStatus.offCampus);
      expect(offCampus.errorKind, 'timeout');
    });
  });

  group('CampusLoginResult', () {
    test('解析 Rust 登录返回', () {
      final ok = CampusLoginResult.fromJson({
        'code': '0',
        'message': '登录成功',
        'success': true,
        'retryable': false,
      });
      expect(ok.success, isTrue);
      expect(ok.message, '登录成功');

      final failed = CampusLoginResult.fromJson({
        'code': 'ac_auth_failed',
        'message': 'AC认证失败',
        'success': false,
        'retryable': true,
      });
      expect(failed.success, isFalse);
      expect(failed.code, 'ac_auth_failed');
      expect(failed.retryable, isTrue);
    });
  });

  group('校园网运营商', () {
    test('只接受 Rust validate_operator 允许的值', () {
      expect(CampusOperators.isValid(''), isTrue);
      expect(CampusOperators.isValid('@telecom'), isTrue);
      expect(CampusOperators.isValid('@unicom'), isTrue);
      expect(CampusOperators.isValid('@cmcc'), isTrue);
      expect(CampusOperators.isValid('@ctcc'), isFalse);
      expect(CampusOperators.isValid('telecom'), isFalse);
      expect(CampusOperators.label('@unicom'), '中国联通');
    });
  });

  group('CampusAccountStore', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('增删账号并保留当前选择', () async {
      final accounts = await CampusAccountStore.upsertAccount(
        const CampusNetAccount(username: '20230001', operator: '@telecom'),
      );
      expect(accounts.length, 1);

      final updated = await CampusAccountStore.upsertAccount(
        const CampusNetAccount(username: '20230001', operator: '@cmcc'),
      );
      expect(updated.length, 1);
      expect(updated.first.operator, '@cmcc');
      expect(updated.first.displayName, '20230001 · 中国移动');

      await CampusAccountStore.setActiveUsername('20230001');
      expect(await CampusAccountStore.loadActiveUsername(), '20230001');
      final active = await CampusAccountStore.loadActiveAccount();
      expect(active?.username, '20230001');

      final left = await CampusAccountStore.removeAccount('20230001');
      expect(left, isEmpty);
      expect(await CampusAccountStore.loadActiveUsername(), isNull);
    });

    test('坏数据回退为空列表', () async {
      SharedPreferences.setMockInitialValues(
        <String, Object>{'campus_net_accounts': '{not-json'},
      );
      expect(await CampusAccountStore.loadAccounts(), isEmpty);
    });
  });

  group('服务入口', () {
    test('服务页有校园网入口且进入不需要教务登录', () {
      final tool = mainServices.firstWhere((t) => t.id == 'campus_network');
      expect(tool.name, '校园网');
      expect(tool.needsNetwork, isTrue);
      expect(ToolNavigator.loginRequired.contains('campus_network'), isFalse);
      // 校园网页面需要现场检测，列表里应靠前，便于用户直达。
      expect(mainServices.first.id, 'campus_network');
    });
  });

  group('CampusNetworkPage', () {
    testWidgets('渲染登录表单并校验空学号', (tester) async {
      SharedPreferences.setMockInitialValues(
        <String, Object>{'campus_net_accounts': '[]'},
      );
      // 页面内容（状态卡 + 账号卡 + 说明卡）高于默认 800x600 测试窗口，
      // 放大逻辑分辨率，保证「登录校园网」按钮在可点击区域内。
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: CampusNetworkPage()),
      );
      // 让 initState 里的异步 bootstrap 跑起来（网络探测在测试环境立即失败）
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      expect(find.text('校园网'), findsWidgets);
      expect(find.text('登录校园网'), findsOneWidget);
      // 校园网账号卡与 WebVPN 卡各有一个「注销」按钮
      expect(find.text('注销'), findsWidgets);
      // 原生 DLL 是否可加载取决于构建机（rust/target/release 有 DLL 即原生，
      // 否则降级 Dart 兼容模式），这里只断言两种模式共有的账号表单。
      expect(find.text('校园网账号'), findsOneWidget);
      expect(find.text('记住密码'), findsWidgets);
      expect(find.text('自助服务'), findsOneWidget);
      expect(find.text('校外访问'), findsOneWidget);
      expect(find.text('登录 WebVPN'), findsOneWidget);

      await tester.ensureVisible(find.text('登录校园网'));
      await tester.pump();
      await tester.tap(find.text('登录校园网'));
      await tester.pump();
      expect(find.text('请输入学号'), findsOneWidget);
    });
  });
}