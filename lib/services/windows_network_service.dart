import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Windows 网络适配器信息（由原生 Runner 通过 GetAdaptersAddresses 读取）。
class WindowsNetworkAdapter {
  const WindowsNetworkAdapter({
    required this.name,
    required this.description,
    this.wireless = false,
    this.up = false,
    this.ipv4 = '',
    this.gateway = '',
    this.dns = const <String>[],
  });

  final String name;
  final String description;
  final bool wireless;
  final bool up;
  final String ipv4;
  final String gateway;
  final List<String> dns;

  String get typeLabel => wireless ? '无线' : '有线';
  String get statusLabel => up ? '已连接' : '未连接';

  factory WindowsNetworkAdapter.fromMap(Map<Object?, Object?> map) {
    final rawDns = map['dns'];
    final dns = <String>[];
    if (rawDns is List) {
      for (final item in rawDns) {
        if (item is String && item.isNotEmpty) dns.add(item);
      }
    }
    return WindowsNetworkAdapter(
      name: map['name'] is String ? map['name']! as String : '',
      description:
          map['description'] is String ? map['description']! as String : '',
      wireless: map['wireless'] == true,
      up: map['up'] == true,
      ipv4: map['ipv4'] is String ? map['ipv4']! as String : '',
      gateway: map['gateway'] is String ? map['gateway']! as String : '',
      dns: dns,
    );
  }
}

/// Windows 网络适配器与系统 DNS 操作（原生 Runner 侧 netsh / IP Helper）。
///
/// 只在 Windows 桌面可用；其他平台 [supported] 为 false。
class WindowsNetworkService {
  WindowsNetworkService._();

  static const MethodChannel _channel =
      MethodChannel('xiyuan_pocket/desktop_shell');

  /// 测试注入通道
  @visibleForTesting
  static MethodChannel? debugChannel;

  static MethodChannel get _active => debugChannel ?? _channel;

  static bool get supported => !kIsWeb && Platform.isWindows;

  /// 枚举适配器（排除回环）。原生不可用时抛 [PlatformException]。
  static Future<List<WindowsNetworkAdapter>> listAdapters() async {
    final raw = await _active.invokeMethod<List<Object?>>('listNetworkAdapters');
    if (raw == null) return const <WindowsNetworkAdapter>[];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map(WindowsNetworkAdapter.fromMap)
        .toList();
  }

  /// 把指定适配器的 DNS 设为静态服务器（第一个为主 DNS）。
  static Future<String?> setDns(
    String name,
    List<String> servers,
  ) async {
    final result = await _active.invokeMapMethod<String, Object?>(
      'setAdapterDns',
      <String, Object?>{'name': name, 'servers': servers},
    );
    if (result == null || result['ok'] != true) {
      final message = result?['message'];
      return message is String && message.isNotEmpty ? message : '设置 DNS 失败';
    }
    return null;
  }

  /// 恢复 DHCP 自动获取 DNS。
  static Future<String?> setDnsDhcp(String name) async {
    final result = await _active.invokeMapMethod<String, Object?>(
      'setAdapterDnsDhcp',
      <String, Object?>{'name': name},
    );
    if (result == null || result['ok'] != true) {
      final message = result?['message'];
      return message is String && message.isNotEmpty ? message : '恢复 DNS 失败';
    }
    return null;
  }
}