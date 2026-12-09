import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'campus_network/campus_account_store.dart';
import 'campus_network/campus_network_engine.dart';
import 'campus_network/campus_network_types.dart';

/// Windows 桌面外壳设置：系统托盘、关窗后台、开机自启。
class DesktopShellSettings {
  const DesktopShellSettings({
    required this.traySupported,
    required this.closeToTray,
    required this.autoStart,
  });

  /// 原生托盘是否创建成功。
  final bool traySupported;

  /// 关闭窗口后是否留在托盘后台运行。
  final bool closeToTray;

  /// 是否已注册开机自启动。
  final bool autoStart;

  static const DesktopShellSettings fallback = DesktopShellSettings(
    traySupported: false,
    closeToTray: false,
    autoStart: false,
  );

  DesktopShellSettings copyWith({
    bool? traySupported,
    bool? closeToTray,
    bool? autoStart,
  }) {
    return DesktopShellSettings(
      traySupported: traySupported ?? this.traySupported,
      closeToTray: closeToTray ?? this.closeToTray,
      autoStart: autoStart ?? this.autoStart,
    );
  }

  @override
  String toString() =>
      'DesktopShellSettings(tray: $traySupported, closeToTray: $closeToTray, '
      'autoStart: $autoStart)';
}

/// Windows 桌面外壳的原生桥：托盘菜单、关窗后后台运行、开机自启。
///
/// 原生侧见 windows/runner/tray_manager.{h,cpp} 与 flutter_window.cpp；
/// 通道名为 xiyuan_pocket/desktop_shell。非 Windows 平台全部降级为 no-op。
class DesktopShellService {
  DesktopShellService._();

  static const MethodChannel _channel =
      MethodChannel('xiyuan_pocket/desktop_shell');

  static const DesktopShellSettings fallback = DesktopShellSettings.fallback;

  static bool _initialized = false;

  /// 仅 Windows 桌面端支持（Web / 移动端为 false）。
  static bool get supported => !kIsWeb && Platform.isWindows;

  @visibleForTesting
  static MethodChannel get debugChannel => _channel;

  /// 读取托盘/后台运行/自启设置；原生不可用时返回 [fallback]。
  static Future<DesktopShellSettings> load() async {
    if (!supported) return fallback;
    try {
      final raw =
          await _channel.invokeMapMethod<String, dynamic>('getSettings');
      if (raw == null) return fallback;
      return DesktopShellSettings(
        traySupported: raw['traySupported'] == true,
        closeToTray: raw['closeToTray'] == true,
        autoStart: raw['autoStart'] == true,
      );
    } catch (_) {
      return fallback;
    }
  }

  /// 开启/关闭「关闭窗口后继续在托盘运行」，返回原生侧的实际值。
  static Future<bool> setCloseToTray(bool enabled) async {
    if (!supported) return false;
    try {
      final value =
          await _channel.invokeMethod<bool>('setCloseToTray', enabled);
      return value ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 开启/关闭开机自启动（写 HKCU\\...\\Run），返回原生侧的实际值。
  static Future<bool> setAutoStart(bool enabled) async {
    if (!supported) return false;
    try {
      final value = await _channel.invokeMethod<bool>('setAutoStart', enabled);
      return value ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 注册托盘动作回调。应在 runApp 前后调用一次（重复调用无副作用）。
  static Future<void> init() async {
    if (!supported || _initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  /// 托盘菜单「快捷登录校园网」：用已保存的账号静默登录一次。
  ///
  /// 没有保存账号或密码时返回 null（不打扰用户，用户可在窗口内手动登录）。
  static Future<CampusLoginResult?> quickLoginFromTray() async {
    final username = await CampusAccountStore.loadActiveUsername();
    if (username == null || username.isEmpty) return null;
    final password = await CampusAccountStore.loadPassword(username);
    if (password.isEmpty) return null;
    final operator = await CampusAccountStore.loadLastOperator();
    return CampusNetworkEngine.login(
      username: username,
      password: password,
      operator: operator,
    );
  }

  static Future<void> _handleMethodCall(MethodCall call) async {
    if (call.method != 'onTrayAction') return;
    if (call.arguments == 'quickLogin') {
      await quickLoginFromTray();
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _initialized = false;
    _channel.setMethodCallHandler(null);
  }
}
