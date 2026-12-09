import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_log.dart';
import 'campus_account_store.dart';
import 'campus_network_bridge.dart';
import 'campus_network_types.dart';

/// 校园网能力门面（Dart 侧唯一接口）。
///
/// 职责边界（融合方案「平台各自实现一次，Dart 只维护一个接口」）：
/// - **桌面（Windows）**：优先走 Rust 原生核心 `campus_network_ffi.dll`，
///   由它负责 Portal 探测、登录、注销、运营商与 Portal 地址；
/// - **原生核心不可用时**（未编译 / 非 Windows 平台 / 加载失败）：
///   自动降级到本文件的 Dart 兼容探测——只保留「状态检测」，
///   登录/注销明确返回不可用（不假装成功）。
///
/// 首页与「服务 → 校园网」共享本类的 [snapshotNotifier]，
/// 满足融合方案「同一种状态同一个来源」。
class CampusNetworkEngine {
  CampusNetworkEngine._();

  /// 默认 Portal（与 Rust `config::default_portal_url()` 一致）
  static const String defaultPortalUrl = 'http://10.1.99.100';

  /// 兼容探测直接打认证页（带 801 端口，旧逻辑沿用）
  static const String _compatAuthHost = 'http://10.1.99.100:801/eportal';

  /// 国内可达 204 端点（未认证时网关会 302 拦截，用于判定校园网）
  static const List<String> _http204 = [
    'http://connect.rom.miui.com/generate_204',
    'http://wifi.vivo.com.cn/generate_204',
  ];

  /// 全校唯一的状态来源：首页与校园网页面都订阅它。
  static final ValueNotifier<CampusNetworkSnapshot?> snapshotNotifier =
      ValueNotifier<CampusNetworkSnapshot?>(null);

  static CampusNetworkSnapshot? get lastSnapshot => snapshotNotifier.value;

  /// 兼容旧调用点（首页直接读 `CampusNetService.lastStatus`）
  static CampusNetStatus? get lastStatus => lastSnapshot?.status;

  static const String _outboundKey = 'campus_outbound_adapter_ip';
  static const _androidNetwork = MethodChannel('xiyuan_pocket/android_network');

  static Future<T?> _androidCall<T>(String method) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _androidNetwork.invokeMethod<T>(method);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<bool> nativeMonitorRunning() async =>
      (await _androidCall<Map<Object?, Object?>>('monitorStatus'))?['running'] == true;

  static Future<Map<String, dynamic>> portalRoute() async {
    final route = await _androidCall<Map<Object?, Object?>>('campusWifiSource');
    return {
      'adapterIp': route?['adapterIp'] ?? _outboundIp,
      if (route?['wifiNetworkHandle'] != null)
        'wifiNetworkHandle': route!['wifiNetworkHandle'],
      if (route?['gateway'] != null) 'gateway': route!['gateway'],
    };
  }

  static bool _initStarted = false;
  static bool _nativeAvailable = false;
  static String? _nativeError;
  static String _portalUrl = defaultPortalUrl;
  static String? _outboundIp;

  static bool get nativeAvailable => _nativeAvailable;
  static String? get nativeError => _nativeError;
  static String? get nativeVersion => CampusNetworkBridge.instance.version;
  static String get portalUrl => _portalUrl;

  /// 当前出站网卡 IPv4（为空表示由系统路由决定）。
  static String? get outboundAdapterIp => _outboundIp;

  /// 设置出站网卡：原生核心会绑定该本地地址发起探测/登录/注销。
  static Future<void> setOutboundAdapterIp(String? ip) async {
    final value = (ip == null || ip.trim().isEmpty) ? null : ip.trim();
    _outboundIp = value;
    final prefs = await SharedPreferences.getInstance();
    if (value == null) {
      await prefs.remove(_outboundKey);
    } else {
      await prefs.setString(_outboundKey, value);
    }
    AppLog.info(
      value == null ? '校园网出站网卡：跟随系统路由' : '校园网出站网卡：$value',
      category: AppLogCategory.campusNetwork,
    );
  }

  /// 是否支持校园网原生核心（本阶段仅 Windows 提供 DLL）
  static bool get platformSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  static Future<void> init() async {
    if (_initStarted) return;
    _initStarted = true;
    if (kIsWeb) {
      _nativeError = 'Web 平台不支持校园网原生核心';
      return;
    }
    if (!Platform.isWindows && !Platform.isAndroid) {
      _nativeError = '当前平台（${Platform.operatingSystem}）未提供校园网原生核心';
      return;
    }
    _outboundIp = (await SharedPreferences.getInstance()).getString(_outboundKey);
    final ok = await CampusNetworkBridge.instance.isAvailable();
    _nativeAvailable = ok;
    _nativeError = ok ? null : CampusNetworkBridge.instance.loadError;
  }

  /// 检测校园网状态（原生优先，失败降级兼容探测）。
  static Future<CampusNetworkSnapshot> detect() async {
    await init();

    if (_nativeAvailable) {
      try {
        final data = await CampusNetworkBridge.instance.call({
          'cmd': 'detect',
          ...await portalRoute(),
        });
        final json = data is Map
            ? Map<String, dynamic>.from(data)
            : <String, dynamic>{'message': data?.toString() ?? ''};
        final snapshot = CampusNetworkSnapshot.fromPortalStatus(json);
        snapshotNotifier.value = snapshot;
        AppLog.info('校园网检测：${snapshot.status.label}（原生核心）',
            category: AppLogCategory.campusNetwork, detail: snapshot.message);
        return snapshot;
      } catch (e) {
        // 原生核心单次失败不永久降级，记录后仍走兼容探测（下次重试原生）
        _nativeError = '原生核心检测失败：$e';
        AppLog.warn('原生核心检测失败：$e', category: AppLogCategory.campusNetwork);
      }
    }

    final compat = await _compatDetect();
    snapshotNotifier.value = compat;
    AppLog.info('校园网检测：${compat.status.label}（Dart 兼容模式）',
        category: AppLogCategory.campusNetwork, detail: compat.message);
    return compat;
  }

  /// 登录校园网（需要 Rust 原生核心）。
  ///
  /// [rememberPassword] 为 true 时把账号与密码写入本地存储（密码进安全存储）。
  static Future<CampusLoginResult> login({
    required String username,
    required String password,
    String operator = '',
    bool rememberPassword = true,
    bool automatic = false,
  }) async {
    final user = username.trim();
    if (user.isEmpty) {
      return CampusLoginResult.failure('请输入学号', code: 'invalid_username');
    }
    if (password.isEmpty) {
      return CampusLoginResult.failure('请输入密码', code: 'invalid_password');
    }
    if (!CampusOperators.isValid(operator)) {
      return CampusLoginResult.failure('运营商选择无效', code: 'invalid_operator');
    }

    await init();
    if (!_nativeAvailable) {
      return CampusLoginResult.failure(
        _nativeError ?? '当前平台未接入校园网原生核心，暂不支持登录',
        code: 'native_unavailable',
      );
    }

    try {
      final data = await CampusNetworkBridge.instance.call({
        'cmd': 'login',
        'username': user,
        'password': password,
        'operator': operator,
        ...await portalRoute(),
        if (automatic) 'automatic': true,
      });
      final json = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{'success': false, 'message': data?.toString() ?? ''};
      final result = CampusLoginResult.fromJson(json);
      if (result.success && !automatic) {
        await _androidCall<void>('resumeMonitorLogin');
      }
      if (result.success && rememberPassword) {
        await CampusAccountStore.upsertAccount(
          CampusNetAccount(username: user, operator: operator),
        );
        await CampusAccountStore.setActiveUsername(user);
        await CampusAccountStore.savePassword(user, password);
        await CampusAccountStore.saveLastOperator(operator);
      }
      if (result.code != 'reconnect_paused') await detect();
      if (!result.success && _isNetworkFailure(result.message)) {
        return _networkFailureResult(result.message, result.code);
      }
      return result;
    } catch (e) {
      return _networkFailureResult('登录请求失败：$e', 'native_error');
    }
  }

  /// 注销校园网（需要 Rust 原生核心）。
  static Future<CampusLoginResult> logout() async {
    await _androidCall<void>('pauseMonitorLogin');
    await init();
    if (!_nativeAvailable) {
      return CampusLoginResult.failure(
        _nativeError ?? '当前平台未接入校园网原生核心，暂不支持注销',
        code: 'native_unavailable',
      );
    }
    try {
      final data = await CampusNetworkBridge.instance.call({
        'cmd': 'logout',
        ...await portalRoute(),
      });
      final json = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{'success': false, 'message': data?.toString() ?? ''};
      final result = CampusLoginResult.fromJson(json);
      await detect();
      if (!result.success && _isNetworkFailure(result.message)) {
        return _networkFailureResult(result.message, result.code);
      }
      return result;
    } catch (e) {
      return _networkFailureResult('注销请求失败：$e', 'native_error');
    }
  }

  /// 判断是否为网络层失败（不在校内网 / VPN / 无路由），这类失败值得给用户可执行提示。
  static bool _isNetworkFailure(String message) {
    final lower = message.toLowerCase();
    const patterns = [
      'error sending request',
      'timed out',
      'network is unreachable',
      'connection refused',
      'failed to lookup address',
      'connection closed',
      '无法连接',
    ];
    return patterns.any((pattern) => lower.contains(pattern));
  }

  /// 网络类失败统一补一条排查提示，并写入日志便于诊断页导出。
  static CampusLoginResult _networkFailureResult(String message, String code) {
    AppLog.warn('校园网网络请求失败：$message', category: AppLogCategory.campusNetwork);
    final text = message.contains('请求失败') ? message : '请求失败：$message';
    return CampusLoginResult(
      success: false,
      message: '$text\n请确认已连接校园网 Wi-Fi（能访问 10.1.99.100），并关闭 VPN、代理与「自动切换移动数据」后重试。',
      code: code.isEmpty ? 'network_error' : code,
      retryable: true,
    );
  }

  /// 设置 Portal 地址（Rust 侧会校验内网地址）。
  static Future<CampusLoginResult> setPortalUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return CampusLoginResult.failure('Portal 地址不能为空');
    }
    await init();
    if (!_nativeAvailable) {
      _portalUrl = trimmed;
      return const CampusLoginResult(
        success: true,
        message: '已保存（兼容模式下不生效）',
        code: 'compat_only',
      );
    }
    try {
      final data = await CampusNetworkBridge.instance.call({
        'cmd': 'setPortalUrl',
        'url': trimmed,
      });
      _portalUrl = trimmed;
      final json = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{'success': true, 'message': '已更新 Portal 地址'};
      return CampusLoginResult.fromJson(json);
    } catch (e) {
      return CampusLoginResult.failure('Portal 地址更新失败：$e');
    }
  }

  // ---------------------------------------------------------------------------
  // Dart 兼容探测（原生不可用时的降级路径，保留旧 `CampusNetService` 语义）
  // ---------------------------------------------------------------------------

  static Dio? _shared;
  static Dio get _client {
    final d = _shared ??= Dio(BaseOptions(
      sendTimeout: const Duration(seconds: 3),
      followRedirects: false,
      validateStatus: (_) => true,
    ));
    if (d.httpClientAdapter is IOHttpClientAdapter) {
      (d.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        return HttpClient()..findProxy = (_) => 'DIRECT';
      };
    }
    return d;
  }

  static Future<CampusNetworkSnapshot> _compatDetect() async {
    final (external, onCampus) = await (
      _externalOnline(),
      _canReachAuth(),
    ).wait;

    final CampusNetStatus status;
    if (external == true) {
      status = onCampus ? CampusNetStatus.online : CampusNetStatus.offCampus;
    } else {
      status = onCampus ? CampusNetStatus.captive : CampusNetStatus.offCampus;
    }

    final String message;
    switch (status) {
      case CampusNetStatus.online:
        message = '外网可达，且认证服务器在线';
        break;
      case CampusNetStatus.captive:
        message = '已连上校园网，但尚未通过认证';
        break;
      case CampusNetStatus.offCampus:
        message = '无法访问校园网认证服务器';
        break;
      case CampusNetStatus.unknown:
        message = '检测结果不确定';
        break;
    }
    return CampusNetworkSnapshot.compat(status, message: message);
  }

  static Future<bool?> _externalOnline() async {
    for (final url in _http204) {
      try {
        final resp = await _client.get(
          url,
          options: Options(
            connectTimeout: const Duration(seconds: 2),
            receiveTimeout: const Duration(seconds: 3),
          ),
        );
        final code = resp.statusCode;
        if (code == 204) return true;
        if (code != null && code >= 300 && code < 400) return false;
      } catch (_) {
        // 该端点不可达，尝试下一个
      }
    }
    return null;
  }

  static Future<bool> _canReachAuth() async {
    try {
      await _client.get(
        '$_compatAuthHost/',
        options: Options(
          connectTimeout: const Duration(seconds: 2),
          receiveTimeout: const Duration(seconds: 2),
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}
