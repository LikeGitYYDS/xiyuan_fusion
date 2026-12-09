import 'dart:io';

import 'package:flutter/foundation.dart';

enum CampusAccessRoute { direct, webVpn }

enum CampusServiceTarget { wallet, printing }

/// Probes the service itself without credentials before selecting a route.
class CampusAccess {
  static const _ttl = Duration(seconds: 15);
  static final _active = <CampusServiceTarget, Future<CampusAccessRoute>>{};
  static final _cached =
      <CampusServiceTarget, ({CampusAccessRoute route, DateTime at})>{};
  static final _gate = Uri.parse('https://webvpn.cwxu.edu.cn/');
  static final _endpoints = {
    CampusServiceTarget.wallet: [
      Uri.parse('http://10.3.100.110/charge/feeitem'),
      Uri.parse(
          'http://10.3.100.110/berserker-app/frontInfo?synAccessSource=app'),
    ],
    CampusServiceTarget.printing: [
      Uri.parse('http://zzwy.cwxu.edu.cn:9130/api/client/Auth/Check'),
      Uri.parse(
          'http://zzwy.cwxu.edu.cn:9130/client/new/cprintPc/scanDoc.html'),
    ],
  };

  @visibleForTesting
  static Future<bool> Function(Uri)? debugReachable;

  @visibleForTesting
  static void resetForTest() {
    debugReachable = null;
    _cached.clear();
  }

  static Future<CampusAccessRoute> choose(CampusServiceTarget service,
      {bool refresh = false}) async {
    if (!Platform.isAndroid && debugReachable == null) {
      return CampusAccessRoute.direct;
    }
    final inflight = _active[service];
    if (inflight != null) return inflight;
    final cached = _cached[service];
    if (!refresh &&
        cached != null &&
        DateTime.now().difference(cached.at) < _ttl) return cached.route;
    final task = _choose(service);
    _active[service] = task;
    try {
      final route = await task;
      _cached[service] = (route: route, at: DateTime.now());
      return route;
    } finally {
      if (identical(_active[service], task)) _active.remove(service);
    }
  }

  static Future<CampusAccessRoute> _choose(CampusServiceTarget service) async {
    final probe = debugReachable ?? _reachable;
    final direct = await Future.wait(_endpoints[service]!.map(probe));
    if (direct.any((ok) => ok)) return CampusAccessRoute.direct;
    if (await probe(_gate)) return CampusAccessRoute.webVpn;
    throw StateError('当前无法访问校内服务或学校 WebVPN，请检查网络');
  }

  static Future<bool> _reachable(Uri address) async {
    const timeout = Duration(seconds: 3);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(address).timeout(timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(timeout);
      if (response.statusCode >= 200 && response.statusCode < 300 ||
          response.statusCode == 401 ||
          response.statusCode == 403) return true;
      if (response.statusCode < 300 || response.statusCode >= 400) return false;
      final location = response.headers.value(HttpHeaders.locationHeader);
      final next = location == null ? null : address.resolve(location);
      return next != null &&
          next.userInfo.isEmpty &&
          next.origin == address.origin;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
