import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/pages/tools/cloud_print_entry.dart';
import 'package:xiyuan_pocket/pages/tools/cloud_print_page.dart';
import 'package:xiyuan_pocket/services/academic_session.dart';
import 'package:xiyuan_pocket/services/campus/cloud_print.dart';
import 'package:xiyuan_pocket/services/campus/campus_access_route.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_webvpn.dart';

void main() {
  tearDown(CampusWebVpnService.resetForTest);
  tearDown(CampusAccess.resetForTest);
  tearDown(() => CloudPrint.debugCall = null);

  test('uses the official route directly on campus', () async {
    final address =
        await CloudPrintEntry.address(scans: false, viaWebVpn: false);
    expect(address.host, 'zzwy.cwxu.edu.cn');
    expect(address.port, 9130);
    expect(address.path, endsWith('/printDoc.html'));
  });

  test('off-campus entry requests a wrapped school link from the WebVPN facade',
      () async {
    CampusWebVpnService.debugCall = (cmd) async {
      expect(cmd['cmd'], 'vpnWrapUrl');
      expect(cmd['url'],
          'http://zzwy.cwxu.edu.cn:9130/client/new/cprintPc/scanDoc.html');
      return {
        'wrappedUrl': 'https://webvpn.cwxu.edu.cn/http-9130/sample/scanDoc.html'
      };
    };
    final address = await CloudPrintEntry.address(scans: true, viaWebVpn: true);
    expect(address.host, 'webvpn.cwxu.edu.cn');
  });

  test('never opens a redirected link outside the selected gateway', () async {
    CampusWebVpnService.debugCall =
        (_) async => {'wrappedUrl': 'https://example.com/printDoc.html'};
    await expectLater(
      CloudPrintEntry.address(scans: false, viaWebVpn: true),
      throwsFormatException,
    );
  });

  testWidgets('opens the selected scan page inside the Android app',
      (tester) async {
    const channel = MethodChannel('xiyuan_pocket/cloud_print');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => CloudPrintEntry.open(context),
            child: const Text('云打印'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('云打印'));
    await tester.pumpAndSettle();
    expect(find.text('图书馆云打印'), findsOneWidget);
    for (final section in ['上传', '打印任务', '扫描件', '使用记录']) {
      expect(find.widgetWithText(ChoiceChip, section), findsOneWidget);
    }
    await tester.tap(find.byType(PopupMenuButton<bool>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开扫描网页'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'open');
    expect(calls.single.arguments,
        'http://zzwy.cwxu.edu.cn:9130/client/new/cprintPc/scanDoc.html');
  });

  testWidgets(
      'automatically uses native WebVPN for off-campus print operations',
      (tester) async {
    SharedPreferences.setMockInitialValues({'user_remember_password': false});
    CampusAccess.debugReachable =
        (uri) async => uri.host == 'webvpn.cwxu.edu.cn';
    CampusWebVpnService.debugCall = (command) async {
      expect(command, {'cmd': 'vpnEnsure'});
      return {'loggedIn': true};
    };
    final commands = <Map<String, Object?>>[];
    CloudPrint.debugCall = (command) async {
      commands.add(command);
      return switch (command['action']) {
        'connect' => {'session': 7},
        'jobs' => {
            'result': [
              {'szJobName': '测试文档.pdf'}
            ]
          },
        'scans' => {
            'result': [
              {'dwJobId': 'scan-1', 'szDisplayName': '测试扫描.pdf'}
            ]
          },
        'records' => {
            'result': [
              {'dwDate': '20261203', 'dwPageNo': 2}
            ]
          },
        _ => throw StateError('Unexpected cloud print command'),
      };
    };
    await tester.pumpWidget(const MaterialApp(
      home: CloudPrintPage(openWebsite: CloudPrintEntry.openWebsite),
    ));
    expect(find.text('自动选择'), findsOneWidget);
    await tester.tap(find.text('连接云打印'));
    await tester.pumpAndSettle();
    expect(find.text('测试文档.pdf'), findsOneWidget);
    await tester.tap(find.text('扫描件'));
    await tester.pumpAndSettle();
    expect(find.text('测试扫描.pdf'), findsOneWidget);
    await tester.tap(find.text('使用记录'));
    await tester.pumpAndSettle();
    expect(find.text('2 页'), findsOneWidget);
    expect(commands.first,
        {'cmd': 'cloudPrint', 'action': 'connect', 'vpn': true});
    expect(commands.skip(1).map((entry) => entry['session']), [7, 7, 7]);
  });

  test('cloud print does not reuse a Dart session after academic logout',
      () async {
    CloudPrint.debugCall = (_) async => {'session': 8};
    final service = CloudPrint();
    await service.connect(vpn: true);
    await AcademicSession.duringLogout(() async {});
    await expectLater(service.request('scans'), throwsStateError);
  });
}
