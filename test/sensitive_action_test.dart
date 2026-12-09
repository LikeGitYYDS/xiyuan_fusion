import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/pages/tools/campus_network_page.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_account_store.dart';
import 'package:xiyuan_pocket/services/user_verification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const shellChannel = MethodChannel('xiyuan_pocket/desktop_shell');
  final secureValues = <String, String>{};

  setUp(() {
    secureValues.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
      final args = (call.arguments as Map?)?.cast<Object?, Object?>();
      final key = args?['key'] as String?;
      switch (call.method) {
        case 'read':
          return secureValues[key];
        case 'write':
          secureValues[key!] = args!['value'] as String;
          return null;
        case 'delete':
          secureValues.remove(key);
          return null;
        case 'readAll':
          return Map<String, String>.from(secureValues);
        case 'deleteAll':
          secureValues.clear();
          return null;
        case 'containsKey':
          return secureValues.containsKey(key);
      }
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shellChannel, (call) async {
      if (call.method == 'verifyUserStart') return null;
      if (call.method == 'verifyUserPoll') {
        return <Object?, Object?>{
          'done': true,
          'available': false,
          'verified': false,
          'message': '设备没有可用的 Windows Hello 验证方式',
        };
      }
      return null;
    });
    UserVerificationService.debugChannel = shellChannel;
    UserVerificationService.pollInterval = const Duration(milliseconds: 1);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shellChannel, null);
    UserVerificationService.resetForTest();
  });

  testWidgets('查看已保存的校园网密码需要身份验证', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'campus_net_accounts':
            '[{"username":"20230001","operator":""}]',
        'campus_net_active_account': '20230001',
      });
      await CampusAccountStore.savePassword('20230001', 'secretpwd');
    });
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: CampusNetworkPage()));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    final eye = find.byIcon(Icons.visibility_outlined).first;
    await tester.ensureVisible(eye);
    await tester.tap(eye);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('身份验证'), findsOneWidget);
    expect(find.text('请输入当前校园网密码'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'wrongpwd');
    await tester.tap(find.text('验证'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('密码不正确'), findsOneWidget);

    await tester.tap(eye);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(find.byType(TextField).last, 'secretpwd');
    await tester.tap(find.text('验证'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('secretpwd'), findsWidgets);
  });
}