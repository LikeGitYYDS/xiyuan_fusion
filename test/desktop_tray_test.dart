import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/desktop_shell_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DesktopShellService.resetForTest();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(DesktopShellService.debugChannel, null);
    DesktopShellService.resetForTest();
  });

  test('读取原生托盘与自启设置', () async {
    messenger.setMockMethodCallHandler(DesktopShellService.debugChannel,
        (call) async {
      expect(call.method, 'getSettings');
      return <String, dynamic>{
        'traySupported': true,
        'closeToTray': false,
        'autoStart': true,
      };
    });

    final settings = await DesktopShellService.load();
    expect(settings.traySupported, isTrue);
    expect(settings.closeToTray, isFalse);
    expect(settings.autoStart, isTrue);
  });

  test('切换开关转发参数并返回原生实际值', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(DesktopShellService.debugChannel,
        (call) async {
      calls.add(call);
      if (call.method == 'getSettings') {
        return <String, dynamic>{
          'traySupported': true,
          'closeToTray': true,
          'autoStart': false,
        };
      }
      if (call.method == 'setCloseToTray') {
        return call.arguments as bool;
      }
      if (call.method == 'setAutoStart') {
        return call.arguments as bool;
      }
      return null;
    });

    expect(await DesktopShellService.setCloseToTray(false), isFalse);
    expect(await DesktopShellService.setAutoStart(true), isTrue);
    expect(calls.map((c) => c.method).toList(),
        ['setCloseToTray', 'setAutoStart']);
    expect(calls.last.arguments, isTrue);
  });

  test('原生异常时退回默认设置', () async {
    messenger.setMockMethodCallHandler(DesktopShellService.debugChannel,
        (call) async {
      throw PlatformException(code: 'boom');
    });

    final settings = await DesktopShellService.load();
    expect(settings.traySupported, isFalse);
    expect(settings.closeToTray, isFalse);
    expect(settings.autoStart, isFalse);
    expect(await DesktopShellService.setAutoStart(true), isFalse);
  });

  test('快捷登录：无保存账号时不触发登录', () async {
    expect(await DesktopShellService.quickLoginFromTray(), isNull);
  });

  test('托盘动作回调注册后可处理 quickLogin 且不崩溃', () async {
    await DesktopShellService.init();
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      'xiyuan_pocket/desktop_shell',
      codec.encodeMethodCall(const MethodCall('onTrayAction', 'quickLogin')),
      (_) {},
    );
  });
}
