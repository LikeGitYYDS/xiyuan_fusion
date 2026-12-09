import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/user_verification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('xiyuan_pocket/desktop_shell');

  setUp(() {
    UserVerificationService.debugChannel = channel;
    UserVerificationService.pollInterval = const Duration(milliseconds: 1);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    UserVerificationService.resetForTest();
  });

  void mockChannel(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  test('Windows Hello 验证通过并回传原因', () async {
    final calls = <String>[];
    mockChannel((call) async {
      calls.add(call.method);
      if (call.method == 'verifyUserStart') {
        final args = call.arguments as Map<Object?, Object?>;
        expect(args['message'], '查看已保存的凭据');
        expect((args['requestId'] as String).isNotEmpty, isTrue);
        return null;
      }
      return <Object?, Object?>{
        'done': true,
        'available': true,
        'verified': true,
        'message': '验证通过',
      };
    });
    final result =
        await UserVerificationService.verify(reason: '查看已保存的凭据');
    expect(result.available, isTrue);
    expect(result.verified, isTrue);
    expect(result.message, '验证通过');
    expect(calls, ['verifyUserStart', 'verifyUserPoll']);
  });

  test('未配置 Windows Hello 时返回可用性原因', () async {
    mockChannel((call) async {
      if (call.method == 'verifyUserStart') return null;
      return <Object?, Object?>{
        'done': true,
        'available': false,
        'verified': false,
        'message': '当前用户尚未设置 Windows Hello（PIN / 指纹 / 人脸）',
      };
    });
    final result = await UserVerificationService.verify();
    expect(result.available, isFalse);
    expect(result.verified, isFalse);
    expect(result.message, contains('尚未设置 Windows Hello'));
  });

  test('用户取消验证时 available 为真但未通过', () async {
    mockChannel((call) async {
      if (call.method == 'verifyUserStart') return null;
      return <Object?, Object?>{
        'done': true,
        'available': true,
        'verified': false,
        'message': '已取消验证',
      };
    });
    final result = await UserVerificationService.verify();
    expect(result.available, isTrue);
    expect(result.verified, isFalse);
    expect(result.cancelled, isTrue);
  });

  test('轮询未完成时超时返回不可用', () async {
    UserVerificationService.timeout = const Duration(milliseconds: 5);
    mockChannel((call) async {
      if (call.method == 'verifyUserStart') return null;
      return <Object?, Object?>{'done': false};
    });
    final result = await UserVerificationService.verify();
    expect(result.available, isFalse);
    expect(result.message, '身份验证超时');
  });

  test('原生通道缺失时返回不支持原因', () async {
    mockChannel((call) async {
      throw MissingPluginException('no native handler');
    });
    final result = await UserVerificationService.verify();
    expect(result.available, isFalse);
  });

  test('Android 平台调用 BiometricPrompt 并解析结果', () async {
    const androidChannel = MethodChannel('xiyuan_pocket/user_verification');
    UserVerificationService.debugPlatform = TargetPlatform.android;
    UserVerificationService.debugAndroidChannel = androidChannel;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(androidChannel, (call) async {
      calls.add(call.method);
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['message'], '查看已保存的校园网密码');
      expect((args['requestId'] as String).isNotEmpty, isTrue);
      return <Object?, Object?>{
        'available': true,
        'verified': true,
        'message': '验证通过',
      };
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidChannel, null),
    );
    final result = await UserVerificationService.verify(
      reason: '查看已保存的校园网密码',
    );
    expect(calls, ['authenticate']);
    expect(result.available, isTrue);
    expect(result.verified, isTrue);
    expect(result.message, '验证通过');
  });

  test('Android 未录入生物识别时返回不可用原因', () async {
    const androidChannel = MethodChannel('xiyuan_pocket/user_verification');
    UserVerificationService.debugPlatform = TargetPlatform.android;
    UserVerificationService.debugAndroidChannel = androidChannel;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(androidChannel, (call) async {
      return <Object?, Object?>{
        'available': false,
        'verified': false,
        'message': '设备尚未录入指纹或人脸，也未设置锁屏密码',
      };
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidChannel, null),
    );
    final result = await UserVerificationService.verify();
    expect(result.available, isFalse);
    expect(result.message, contains('尚未录入'));
  });

  test('测试环境会先走系统通道（Windows 宿主）', () {
    expect(UserVerificationService.supported, isTrue);
  });
}