import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../academic_session.dart';
import '../campus_network/campus_network_bridge.dart';

class CloudPrint {
  static const channel = MethodChannel('xiyuan_pocket/cloud_print');
  static const _cacheName = 'cloud_scans';

  final _academic = AcademicSession();
  int? _session;

  @visibleForTesting
  static Future<Map<String, dynamic>> Function(Map<String, Object?> command)?
      debugCall;

  static Future<Map<String, dynamic>> _call(
      String action, Map<String, Object?> fields) async {
    final command = {'cmd': 'cloudPrint', 'action': action, ...fields};
    final injected = debugCall;
    if (injected != null) return injected(command);
    final bridge = CampusNetworkBridge.instance;
    if (!await bridge.isAvailable()) {
      throw StateError('云打印网络组件不可用');
    }
    final data = await bridge.call(command);
    return Map<String, dynamic>.from(data as Map);
  }

  Future<void> connect({
    required bool vpn,
    String? username,
    String? password,
  }) async {
    _session = null;
    await _academic.run(() async {
      final data = await _call('connect', {
        'vpn': vpn,
        if (!vpn) 'username': username,
        if (!vpn) 'password': password,
      });
      _academic.check();
      _session = data['session'] as int;
    });
  }

  Future<Map<String, dynamic>> request(String action,
          [Map<String, Object?> fields = const {}]) =>
      _academic.run(() => _call(action, {...fields, 'session': _session}));

  static Future<Directory> _scanRoot() async {
    final cache = await getTemporaryDirectory();
    return Directory('${cache.path}/$_cacheName');
  }

  static String scanName(String value) {
    final name = value
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_')
        .trim()
        .replaceFirst(RegExp(r'^\.+'), '');
    if (name.isEmpty) return '扫描件';
    return String.fromCharCodes(name.runes.take(65));
  }

  Future<String> download(String jobId, String name) async {
    _academic.check();
    final dir = await AcademicSession.write(() async {
      final root = await _scanRoot();
      _academic.check();
      return (await root.create(recursive: true)).createTemp('scan-');
    });
    try {
      await request('download', {'jobId': jobId, 'directory': dir.path});
      final path = await AcademicSession.write(() async {
        _academic.check();
        final file = await File('${dir.path}/scan')
            .rename('${dir.path}/${scanName(name)}');
        return file.path;
      });
      _academic.check();
      return path;
    } catch (_) {
      if (await dir.exists()) await dir.delete(recursive: true);
      rethrow;
    }
  }

  static Future<void> clear() async {
    final bridge = CampusNetworkBridge.instance;
    if (Platform.isAndroid && await bridge.isAvailable()) {
      await _call('close', const {});
    }
    if (Platform.isAndroid) {
      final root = await _scanRoot();
      if (await root.exists()) await root.delete(recursive: true);
    }
  }
}
