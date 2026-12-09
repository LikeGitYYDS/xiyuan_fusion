import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'campus_network_bridge.dart';
import 'campus_network_types.dart';

/// WebVPN 会话状态（阶段 3 · 校外访问）。
@immutable
class CampusWebVpnStatus {
  const CampusWebVpnStatus({
    required this.loggedIn,
    required this.gateway,
    required this.message,
  });

  final bool loggedIn;
  final String gateway;
  final String message;

  static const CampusWebVpnStatus unknown = CampusWebVpnStatus(
    loggedIn: false,
    gateway: CampusWebVpnService.gateway,
    message: '尚未检测 WebVPN 会话',
  );

  factory CampusWebVpnStatus.fromJson(Map<String, dynamic> json) {
    return CampusWebVpnStatus(
      loggedIn: json['loggedIn'] == true || json['logged_in'] == true,
      gateway: (json['gateway'] ?? CampusWebVpnService.gateway).toString(),
      message: (json['message'] ?? '').toString(),
    );
  }

  String get label => loggedIn ? '已登录 WebVPN' : '未登录 WebVPN';
}

/// WebVPN 校外访问：会话登录 / 状态 / 注销 / URL 加密包装。
///
/// 协议与算法由 Rust 原生核心实现（vpnLogin / vpnStatus / vpnLogout / vpnWrapUrl），
/// 凭据只在调用时传给原生核心，不落盘到 WebVPN 会话；本类只负责可选的本机记忆。
class CampusWebVpnService {
  CampusWebVpnService._();

  static const String gateway = 'https://webvpn.cwxu.edu.cn';
  static const String _prefsUserKey = 'campus_webvpn_user';
  static const String _securePwdKey = 'campus_webvpn_pwd';

  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static const _walletWebView = MethodChannel('xiyuan_pocket/wallet_webvpn');
  static final sessionRevision = ValueNotifier(0);

  /// Reuse the gateway session or sign in with the saved academic credentials.
  /// The automatic route does not write the separate WebVPN profile.
  static Future<void> ensureForAccount(String user, String password) async {
    String account = user.trim();
    String secret = password;
    if (secret.isEmpty) {
      final saved = await loadUsername();
      if (saved.isNotEmpty && (account.isEmpty || account == saved)) {
        final remembered = await loadPassword();
        if (remembered.isNotEmpty) {
          account = saved;
          secret = remembered;
        }
      }
    }
    final data = await _call({
      'cmd': 'vpnEnsure',
      if (account.isNotEmpty) 'vpnUser': account,
      if (account.isNotEmpty && secret.isNotEmpty) 'vpnPassword': secret,
    });
    if (data?['loggedIn'] != true) throw StateError('请先在校园网工具登录 WebVPN');
  }

  static Future<Map<String, dynamic>> walletAccess(String user,
      {bool serviceTicket = false}) async {
    final data = await _call({
      'cmd': 'vpnWalletAccess',
      'vpnUser': user,
      'serviceTicket': serviceTicket,
    });
    if (data == null) throw StateError('WebVPN 钱包会话不可用');
    return data;
  }

  static Future<void> bindWalletWebView(int owner, String cookie) async {
    if (await _walletWebView.invokeMethod<bool>('bind', {
      'owner': owner, 'cookie': cookie,
    }) != true) throw StateError('无法建立 WebVPN 充值页面会话');
  }

  static Future<void> releaseWalletWebView([int? owner]) async {
    if (!Platform.isAndroid) return;
    try {
      await _walletWebView.invokeMethod<void>('release', owner);
    } on MissingPluginException {
      // Wallet WebView is an Android feature.
    }
  }

  static Future<void> clearAcademicSession() async {
    if (!Platform.isAndroid) return;
    final bridge = CampusNetworkBridge.instance;
    if (await bridge.isAvailable()) await _call({'cmd': 'vpnClearAcademic'});
    sessionRevision.value++;
    await releaseWalletWebView();
  }

  /// 测试注入：替换原生调用。
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(Map<String, dynamic> cmd)? debugCall;

  static Future<Map<String, dynamic>?> _call(Map<String, dynamic> cmd) async {
    final injected = debugCall;
    if (injected != null) return injected(cmd);
    final bridge = CampusNetworkBridge.instance;
    if (!await bridge.isAvailable()) {
      throw StateError(
          '需要原生校园网核心：Windows 执行 scripts/build_rust_windows.ps1，');
    }
    final data = await bridge.call(cmd);
    if (data is Map) return Map<String, dynamic>.from(data);
    return null;
  }

  static void _validate(String user, String password) {
    if (user.trim().isEmpty) throw StateError('请先填写 WebVPN 账号（通常为学号）');
    if (password.isEmpty) throw StateError('请填写 WebVPN 密码');
  }

  /// 建立 WebVPN 会话（CAS 验证码自动识别 → TGT → 网关）。
  static Future<CampusLoginResult> login({
    required String username,
    required String password,
    bool remember = false,
  }) async {
    _validate(username, password);
    try {
      final data = await _call({
        'cmd': 'vpnLogin',
        'vpnUser': username.trim(),
        'vpnPassword': password,
      });
      final success = data?['loggedIn'] == true;
      if (success) {
        sessionRevision.value++;
        await releaseWalletWebView();
        await saveUsername(username.trim());
        if (remember) {
          await savePassword(password);
        } else {
          await clearPassword();
        }
      }
      return CampusLoginResult(
        success: success,
        message: (data?['message'] ?? (success ? 'WebVPN 登录成功' : 'WebVPN 登录失败')).toString(),
        code: success ? '0' : 'webvpn_failed',
        retryable: false,
      );
    } catch (error) {
      return CampusLoginResult.failure('WebVPN 登录失败：$error', code: 'native_error');
    }
  }

  /// 查询当前会话状态（会向网关探活）。
  static Future<CampusWebVpnStatus> status() async {
    final data = await _call({'cmd': 'vpnStatus'});
    if (data == null) return CampusWebVpnStatus.unknown;
    return CampusWebVpnStatus.fromJson(data);
  }

  /// 注销：只清理本地会话（WebVPN 网关无标准注销端点）。
  static Future<bool> logout() async {
    final data = await _call({'cmd': 'vpnLogout'});
    sessionRevision.value++;
    await releaseWalletWebView();
    return data != null && data['loggedIn'] != true;
  }

  /// 把校内 URL 包装成 WebVPN 可访问的加密链接。
  static Future<String> wrapUrl(String url) async {
    final target = url.trim();
    if (target.isEmpty) throw StateError('请输入要访问的校内地址');
    if (!target.startsWith('http://') && !target.startsWith('https://')) {
      throw StateError('地址必须以 http:// 或 https:// 开头');
    }
    final data = await _call({'cmd': 'vpnWrapUrl', 'url': target});
    final wrapped = (data?['wrappedUrl'] ?? '').toString();
    if (wrapped.isEmpty) throw StateError('原生核心未返回加密地址');
    return wrapped;
  }

  // ---------------------------------------------------------- 本机记忆

  static Future<String> loadUsername() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_prefsUserKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> saveUsername(String username) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsUserKey, username);
    } catch (_) {}
  }

  static Future<String> loadPassword() async {
    try {
      return await _secure.read(key: _securePwdKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> savePassword(String password) async {
    try {
      await _secure.write(key: _securePwdKey, value: password);
    } catch (_) {}
  }

  static Future<void> clearPassword() async {
    try {
      await _secure.delete(key: _securePwdKey);
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTest() {
    debugCall = null;
  }
}
