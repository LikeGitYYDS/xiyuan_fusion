import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AndroidPrivateDnsTile extends StatefulWidget {
  const AndroidPrivateDnsTile({super.key});

  @override
  State<AndroidPrivateDnsTile> createState() => _AndroidPrivateDnsTileState();
}

class _AndroidPrivateDnsTileState extends State<AndroidPrivateDnsTile>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('xiyuan_pocket/android_network');
  String _status = '正在读取网络状态…';
  int _refreshId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final id = ++_refreshId;
    var status = '读取网络状态失败';
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(
        'privateDnsStatus',
      );
      if (data?['supported'] == false) {
        status = '系统版本不支持私人 DNS';
      } else if (data?['connected'] == false) {
        status = '没有活动网络';
      } else if (data?['connected'] == true) {
        final server = data?['server'] as String?;
        final active = data?['privateDnsActive'] == true;
        if (server != null) {
          status = active ? '已生效 · $server' : '尚未生效 · $server';
        } else {
          status = active ? '已生效 · 自动模式' : '当前网络未使用私人 DNS';
        }
        final validated = data?['validated'];
        if (validated is bool) {
          status += validated ? '\n系统已验证互联网可用' : '\n系统尚未验证互联网可用';
        }
      }
    } on PlatformException {
      // This status is optional and does not delay other campus tools.
    } on MissingPluginException {
      // Android builds without the network channel can still open the page.
    }
    if (mounted && id == _refreshId) setState(() => _status = status);
  }

  Future<void> _openSettings() async {
    var opened = false;
    try {
      opened = await _channel.invokeMethod<bool>('openNetworkSettings') == true;
    } on PlatformException {
      // Expose the same feedback as a device without the settings activity.
    } on MissingPluginException {
      // Expose the same feedback as a device without the settings activity.
    }
    if (mounted && !opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法打开系统网络设置')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('私人 DNS')),
              IconButton(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新私人 DNS 状态',
              ),
            ],
          ),
          Text(_status),
          TextButton(
            onPressed: _openSettings,
            child: const Text('打开系统网络设置'),
          ),
        ],
      );
}
