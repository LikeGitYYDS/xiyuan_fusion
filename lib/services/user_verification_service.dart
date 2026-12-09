import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一次系统身份验证的结果。
class UserVerificationResult {
  const UserVerificationResult({
    required this.available,
    required this.verified,
    this.message = '',
  });

  /// 系统是否具备可用的验证方式（Windows Hello / 设备凭据）。
  final bool available;

  /// 用户是否通过验证。
  final bool verified;

  /// 失败原因（可直接展示给用户）。
  final String message;

  bool get cancelled => available && !verified;

  @override
  String toString() => 'UserVerificationResult(available: $available, verified: $verified, message: $message)';
}

/// 敏感操作验证：查看受保护凭据、管理在线会话前验证身份。
///
/// Windows 走原生 `UserConsentVerifier`（Windows Hello：PIN / 指纹 / 人脸），
/// 生物数据由系统保管，应用只拿到「是否通过」；其他平台由调用方回退到
/// 输入已保存的账户密码（见校园网页的 `_verifySensitiveAction`）。
class UserVerificationService {
  UserVerificationService._();

  static const MethodChannel _channel =
      MethodChannel('xiyuan_pocket/desktop_shell');

  /// 测试注入用通道。
  @visibleForTesting
  static MethodChannel? debugChannel;

  /// 轮询间隔，测试可调小。
  @visibleForTesting
  static Duration pollInterval = const Duration(milliseconds: 120);

  /// 等待用户完成验证的上限。
  @visibleForTesting
  static Duration timeout = const Duration(seconds: 60);

  static MethodChannel get _activeChannel => debugChannel ?? _channel;

  /// Android 原生通道（BiometricPrompt）。
  static const MethodChannel _androidChannel =
      MethodChannel('xiyuan_pocket/user_verification');

  /// 测试注入用 Android 通道。
  @visibleForTesting
  static MethodChannel? debugAndroidChannel;

  /// 测试用平台覆盖；为空时使用真实平台。
  @visibleForTesting
  static TargetPlatform? debugPlatform;

  static MethodChannel get _activeAndroidChannel =>
      debugAndroidChannel ?? _androidChannel;

  /// 真实平台优先用 dart:io 判定：测试环境的 defaultTargetPlatform
  /// 默认是 android，会把 Windows 宿主误判成 Android。
  static TargetPlatform get _platform {
    if (debugPlatform != null) return debugPlatform!;
    if (Platform.isAndroid) return TargetPlatform.android;
    if (Platform.isWindows) return TargetPlatform.windows;
    return defaultTargetPlatform;
  }

  /// 当前平台是否支持系统级身份验证（Windows Hello / Android BiometricPrompt）。
  static bool get supported =>
      !kIsWeb &&
      (Platform.isWindows ||
          Platform.isAndroid ||
          debugPlatform == TargetPlatform.android);

  /// 发起一次身份验证；不支持或超时都会返回 available=false。
  static Future<UserVerificationResult> verify({
    String reason = '验证身份后继续',
  }) async {
    if (!supported) {
      return const UserVerificationResult(
        available: false,
        verified: false,
        message: '当前平台暂不支持系统身份验证',
      );
    }
    if (_platform == TargetPlatform.android) {
      return _verifyAndroid(reason);
    }
    final requestId =
        'verify-${DateTime.now().microsecondsSinceEpoch}';
    try {
      await _activeChannel.invokeMethod<void>('verifyUserStart', <String, Object?>{
        'requestId': requestId,
        'message': reason,
      });
    } on PlatformException catch (error) {
      return UserVerificationResult(
        available: false,
        verified: false,
        message: error.message ?? '无法发起身份验证',
      );
    } on MissingPluginException {
      return const UserVerificationResult(
        available: false,
        verified: false,
        message: '当前平台暂不支持系统身份验证',
      );
    }
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      try {
        final raw = await _activeChannel
            .invokeMapMethod<String, dynamic>('verifyUserPoll', <String, Object?>{
          'requestId': requestId,
        });
        if (raw == null || raw['done'] != true) continue;
        return UserVerificationResult(
          available: raw['available'] == true,
          verified: raw['verified'] == true,
          message: (raw['message'] as String?) ?? '',
        );
      } on PlatformException catch (error) {
        return UserVerificationResult(
          available: false,
          verified: false,
          message: error.message ?? '身份验证失败',
        );
      }
    }
    return const UserVerificationResult(
      available: false,
      verified: false,
      message: '身份验证超时',
    );
  }

  static Future<UserVerificationResult> _verifyAndroid(String reason) async {
    final requestId = 'verify-${DateTime.now().microsecondsSinceEpoch}';
    try {
      final raw = await _activeAndroidChannel
          .invokeMapMethod<String, dynamic>('authenticate', <String, Object?>{
        'requestId': requestId,
        'message': reason,
      });
      if (raw == null) {
        return const UserVerificationResult(
          available: false,
          verified: false,
          message: '身份验证未返回结果',
        );
      }
      return UserVerificationResult(
        available: raw['available'] == true,
        verified: raw['verified'] == true,
        message: (raw['message'] as String?) ?? '',
      );
    } on PlatformException catch (error) {
      return UserVerificationResult(
        available: false,
        verified: false,
        message: error.message ?? '身份验证失败',
      );
    } on MissingPluginException {
      return const UserVerificationResult(
        available: false,
        verified: false,
        message: '当前平台暂不支持系统身份验证',
      );
    }
  }

  @visibleForTesting
  static void resetForTest() {
    debugChannel = null;
    debugAndroidChannel = null;
    debugPlatform = null;
    pollInterval = const Duration(milliseconds: 120);
    timeout = const Duration(seconds: 60);
  }
}