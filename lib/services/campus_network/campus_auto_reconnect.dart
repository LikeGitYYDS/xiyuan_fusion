import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_log.dart';
import 'campus_account_store.dart';
import 'campus_network_engine.dart';
import 'campus_network_types.dart';

/// 自动重连设置（阶段 3 · 自动重连）。
///
/// 校园网掉线后由前台进程按设定间隔检测，一旦判定为「校园网未认证」
/// 就用最近一次登录成功的账号自动重新认证。所有设置留在本机。
@immutable
class AutoReconnectSettings {
  const AutoReconnectSettings({
    this.enabled = false,
    this.intervalSeconds = defaultIntervalSeconds,
    this.onlyWhenCaptive = true,
  });

  static const int defaultIntervalSeconds = 120;
  static const int minIntervalSeconds = 60;
  static const int maxIntervalSeconds = 3600;

  /// 是否启用自动重连。
  final bool enabled;

  /// 检测间隔（秒），会被夹到 [minIntervalSeconds, maxIntervalSeconds]。
  final int intervalSeconds;

  /// 仅在「校园网未认证」时尝试登录（默认开启）。
  ///
  /// 关闭时只要不是 online 都会尝试，适合校园网网关偶发误判的场景。
  final bool onlyWhenCaptive;

  int get effectiveIntervalSeconds =>
      intervalSeconds.clamp(minIntervalSeconds, maxIntervalSeconds);

  AutoReconnectSettings copyWith({
    bool? enabled,
    int? intervalSeconds,
    bool? onlyWhenCaptive,
  }) {
    return AutoReconnectSettings(
      enabled: enabled ?? this.enabled,
      intervalSeconds: intervalSeconds ?? this.intervalSeconds,
      onlyWhenCaptive: onlyWhenCaptive ?? this.onlyWhenCaptive,
    );
  }
}

/// 自动重连的运行时状态（供页面展示，不入库）。
@immutable
class AutoReconnectState {
  const AutoReconnectState({
    this.running = false,
    this.lastAttemptAt,
    this.lastSuccess = false,
    this.lastMessage = '',
    this.consecutiveFailures = 0,
    this.nextAttemptAt,
  });

  final bool running;
  final DateTime? lastAttemptAt;
  final bool lastSuccess;
  final String lastMessage;
  final int consecutiveFailures;
  final DateTime? nextAttemptAt;

  AutoReconnectState copyWith({
    bool? running,
    DateTime? lastAttemptAt,
    bool? lastSuccess,
    String? lastMessage,
    int? consecutiveFailures,
    DateTime? nextAttemptAt,
  }) {
    return AutoReconnectState(
      running: running ?? this.running,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      lastSuccess: lastSuccess ?? this.lastSuccess,
      lastMessage: lastMessage ?? this.lastMessage,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      nextAttemptAt: nextAttemptAt ?? this.nextAttemptAt,
    );
  }

  String get summary {
    if (!running) return '自动重连未开启';
    if (lastAttemptAt == null) return '自动重连已开启，等待首次检测';
    String two(int v) => v.toString().padLeft(2, '0');
    final t = '${two(lastAttemptAt!.hour)}:${two(lastAttemptAt!.minute)}';
    return '$t ${lastSuccess ? '成功' : '未成功'}：$lastMessage';
  }
}

/// 自动重连调度器（进程内单例）。
///
/// 只在前台进程存活期间生效：Windows 依赖桌面端常驻，
/// Android 侧后续由前台服务接管（阶段 3 后续）。
class CampusAutoReconnect {
  CampusAutoReconnect._();

  static const String kEnabled = 'campus_auto_reconnect_enabled';
  static const String kInterval = 'campus_auto_reconnect_interval';
  static const String kOnlyCaptive = 'campus_auto_reconnect_only_captive';

  /// 页面订阅的运行时状态。
  static final ValueNotifier<AutoReconnectState> stateNotifier =
      ValueNotifier<AutoReconnectState>(const AutoReconnectState());

  static AutoReconnectSettings _settings = const AutoReconnectSettings();
  static AutoReconnectState _state = const AutoReconnectState();
  static Timer? _timer;
  static bool _busy = false;

  /// 失败退避：连续失败时按指数拉长下一次尝试（上限 15 分钟）。
  static const int _maxBackoffSeconds = 900;

  static AutoReconnectSettings get settings => _settings;
  static AutoReconnectState get state => _state;

  static bool get supported =>
      !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  // ---- 测试注入点（仅供单元测试替换真实引擎）----
  @visibleForTesting
  static Future<CampusNetworkSnapshot> Function()? debugDetect;

  @visibleForTesting
  static Future<CampusLoginResult> Function(
      String username, String password, String operator)? debugLogin;

  @visibleForTesting
  static bool? debugNativeAvailable;

  /// 测试注入：(用户名, 密码, 运营商)；为空时读本地账号存储。
  @visibleForTesting
  static (String, String, String)? debugCredentials;

  static Future<AutoReconnectSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    _settings = AutoReconnectSettings(
      enabled: prefs.getBool(kEnabled) ?? false,
      intervalSeconds:
          prefs.getInt(kInterval) ?? AutoReconnectSettings.defaultIntervalSeconds,
      onlyWhenCaptive: prefs.getBool(kOnlyCaptive) ?? true,
    );
    if (_settings.enabled && supported) {
      start();
    } else {
      _publish(_state.copyWith(running: false));
    }
    return _settings;
  }

  static Future<void> apply(AutoReconnectSettings settings) async {
    _settings = settings;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kEnabled, settings.enabled);
    await prefs.setInt(kInterval, settings.intervalSeconds);
    await prefs.setBool(kOnlyCaptive, settings.onlyWhenCaptive);
    if (settings.enabled) {
      start();
    } else {
      stop();
    }
  }

  static void start() {
    _timer?.cancel();
    if (!_settings.enabled || !supported) {
      _publish(_state.copyWith(running: false));
      return;
    }
    _publish(_state.copyWith(
      running: true,
      nextAttemptAt:
          DateTime.now().add(Duration(seconds: _settings.effectiveIntervalSeconds)),
    ));
    _timer = Timer.periodic(
      Duration(seconds: _settings.effectiveIntervalSeconds),
      (_) => runOnce(),
    );
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
    _publish(_state.copyWith(running: false, nextAttemptAt: null));
  }

  /// 执行一次「检测 → 需要时登录」。
  ///
  /// [manual] 为 true 时忽略失败退避（页面上的「立即检查」）。
  static Future<AutoReconnectState> runOnce({bool manual = false}) async {
    if (_busy) return _state;
    final now = DateTime.now();
    final next = _state.nextAttemptAt;
    if (!manual && next != null && now.isBefore(next)) {
      return _state;
    }

    _busy = true;
    try {
      if (!manual && await CampusNetworkEngine.nativeMonitorRunning()) {
        return _state;
      }
      final detect = debugDetect ?? CampusNetworkEngine.detect;
      CampusNetworkSnapshot snapshot;
      try {
        snapshot = await detect();
      } catch (e) {
        return _fail('状态检测失败：$e', now);
      }

      final nativeAvailable =
          debugNativeAvailable ?? CampusNetworkEngine.nativeAvailable;
      if (!nativeAvailable) {
        return _fail('原生校园网核心不可用（需先构建 campus_network_ffi 动态库）', now);
      }

      if (snapshot.status == CampusNetStatus.online) {
        return _ok('校园网已在线，无需重连', now);
      }
      if (_settings.onlyWhenCaptive &&
          snapshot.status != CampusNetStatus.captive) {
        final label = snapshot.status.label;
        return _ok('当前为「$label」，未尝试登录', now);
      }

      final creds = debugCredentials;
      String username = '';
      String password = '';
      String operator = '';
      if (creds != null) {
        username = creds.$1;
        password = creds.$2;
        operator = creds.$3;
      } else {
        final saved = await CampusAccountStore.loadActiveUsername();
        if (saved == null || saved.isEmpty) {
          return _fail('还没有保存的校园网账号，请先手动登录一次', now);
        }
        username = saved;
        password = await CampusAccountStore.loadPassword(saved);
        if (password.isEmpty) {
          return _fail('账号 $saved 未保存密码，请手动登录并勾选「记住密码」', now);
        }
        operator = await CampusAccountStore.loadLastOperator();
      }

      final login = debugLogin ??
          (String u, String p, String o) => CampusNetworkEngine.login(
                username: u,
                password: p,
                operator: o,
                rememberPassword: true,
                automatic: true,
              );
      CampusLoginResult result;
      try {
        result = await login(username, password, operator);
      } catch (e) {
        return _fail('自动登录失败：$e', now);
      }
      if (result.success) {
        return _ok('已自动重新登录：${result.message}', now);
      }
      if (result.code == 'reconnect_paused') {
        return _ok(result.message, now);
      }
      return _fail(result.message, now);
    } finally {
      _busy = false;
    }
  }

  static AutoReconnectState _ok(String message, DateTime at) {
    AppLog.info('自动重连：$message', category: AppLogCategory.campusNetwork);
    final state = AutoReconnectState(
      running: _settings.enabled && supported,
      lastAttemptAt: at,
      lastSuccess: true,
      lastMessage: message,
      consecutiveFailures: 0,
      nextAttemptAt: _settings.enabled && supported
          ? at.add(Duration(seconds: _settings.effectiveIntervalSeconds))
          : null,
    );
    _publish(state);
    return state;
  }

  static AutoReconnectState _fail(String message, DateTime at) {
    AppLog.warn('自动重连：$message', category: AppLogCategory.campusNetwork);
    final failures = _state.consecutiveFailures + 1;
    final backoff = _settings.effectiveIntervalSeconds *
        (1 << (failures > 4 ? 4 : failures - 1));
    final delay = backoff > _maxBackoffSeconds ? _maxBackoffSeconds : backoff;
    final state = AutoReconnectState(
      running: _settings.enabled && supported,
      lastAttemptAt: at,
      lastSuccess: false,
      lastMessage: message,
      consecutiveFailures: failures,
      nextAttemptAt: at.add(Duration(seconds: delay)),
    );
    _publish(state);
    return state;
  }

  static void _publish(AutoReconnectState state) {
    _state = state;
    stateNotifier.value = state;
  }

  /// 仅供测试：清空运行时状态与注入点。
  @visibleForTesting
  static void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _busy = false;
    _settings = const AutoReconnectSettings();
    _state = const AutoReconnectState();
    stateNotifier.value = _state;
    debugDetect = null;
    debugLogin = null;
    debugNativeAvailable = null;
    debugCredentials = null;
  }
}
