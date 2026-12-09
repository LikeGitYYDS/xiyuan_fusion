import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'campus_monitor_windows_page.dart';
import 'campus_monitor_rules_page.dart';

class CampusMonitorToggle extends StatefulWidget {
  const CampusMonitorToggle({super.key});

  @override
  State<CampusMonitorToggle> createState() => _CampusMonitorToggleState();
}

class _CampusMonitorToggleState extends State<CampusMonitorToggle> {
  static const _channel = MethodChannel('xiyuan_pocket/android_network');
  Timer? _timer;
  bool _enabled = false;
  bool _running = false;
  bool _busy = true;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_busy) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final status = await _channel.invokeMapMethod<String, Object?>(
        'monitorStatus',
      );
      if (!mounted || status == null) return;
      setState(() {
        _enabled = status['enabled'] == true;
        _running = status['running'] == true;
        _message = status['message'] as String?;
      });
    } catch (_) {
      if (mounted) setState(() => _message = '无法读取后台监测状态');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _set(bool value) async {
    setState(() => _busy = true);
    try {
      final result =
          await _channel.invokeMethod<bool>('setMonitorEnabled', value);
      if (result != true) throw StateError('系统未允许切换');
      await _load();
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('系统未允许切换后台监测')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('校园网后台监测'),
            subtitle: Text(
              _running
                  ? _message ?? '正在检测校园网'
                  : _enabled
                      ? '监测已中断，可重新启动'
                      : '开启后通过常驻通知查看校园网状态',
            ),
            value: _enabled,
            onChanged: _busy ? null : _set,
          ),
          if (_enabled && !_running)
            TextButton(
              onPressed: _busy ? null : () => _set(true),
              child: const Text('重新启动监测'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                  builder: (_) => const CampusMonitorWindowsPage()),
            ),
            child: const Text('设置后台巡检时段'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const CampusMonitorRulesPage(),
              ),
            ),
            child: const Text('Wi-Fi 与运营商规则'),
          ),
        ],
      );
}
