import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/campus_network/campus_monitor_rules.dart';

class CampusMonitorRulesPage extends StatefulWidget {
  const CampusMonitorRulesPage({super.key});

  @override
  State<CampusMonitorRulesPage> createState() => _CampusMonitorRulesPageState();
}

class _CampusMonitorRulesPageState extends State<CampusMonitorRulesPage> {
  static const _channel = MethodChannel('xiyuan_pocket/android_network');
  final _allow = TextEditingController();
  final _block = TextEditingController();
  final _rssi = TextEditingController();
  bool _loaded = false;
  bool _carrier = false;
  bool _wifi = false;
  bool _nightOnly = true;
  bool _canDisconnect = false;
  bool _ssidVisible = false;
  int _restore = 450;
  int _start = 1380;
  int _end = 450;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final config = await CampusMonitorRules.load();
      final capability = await _channel.invokeMapMethod<String, Object?>(
        'wifiRuleCapabilities',
      );
      if (!mounted) return;
      setState(() {
        _allow.text = config.allow.join('\n');
        _block.text = config.block.join('\n');
        _rssi.text = config.weakRssi?.toString() ?? '';
        _carrier = config.carrierEnabled;
        _wifi = config.wifiEnabled;
        _nightOnly = config.nightOnly;
        _restore = config.restoreMinute;
        _start = config.start;
        _end = config.end;
        _canDisconnect = capability?['disconnect'] == true;
        _ssidVisible = capability?['ssidVisible'] == true;
        _loaded = true;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取 Wi-Fi 与运营商规则');
    }
  }

  Future<void> _save() async {
    try {
      final weakText = _rssi.text.trim();
      final rssi = int.tryParse(weakText);
      if (weakText.isNotEmpty && rssi == null) {
        throw const FormatException('请输入有效的弱信号阈值');
      }
      final rule = CampusMonitorRules(
        carrierEnabled: _carrier,
        restoreMinute: _restore,
        wifiEnabled: _wifi,
        allow: CampusMonitorRules.ssids(_allow.text.split('\n')),
        block: CampusMonitorRules.ssids(_block.text.split('\n')),
        start: _start,
        end: _end,
        weakRssi: rssi,
        nightOnly: _nightOnly,
      );
      await CampusMonitorRules.fromJson(rule.toJson()).save();
      if (mounted) Navigator.pop(context);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '规则保存失败，请重试');
    }
  }

  ListTile _time(String label, int minutes, ValueChanged<int> select) {
    final current = TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      trailing: Text(current.format(context)),
      onTap: () async {
        final time =
            await showTimePicker(context: context, initialTime: current);
        if (mounted && time != null) {
          setState(() => select(time.hour * 60 + time.minute));
        }
      },
    );
  }

  @override
  void dispose() {
    _allow.dispose();
    _block.dispose();
    _rssi.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Wi-Fi 与运营商规则')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_error case final error?)
              Text(error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (!_loaded && _error == null) const LinearProgressIndicator(),
            if (!_loaded && _error != null)
              TextButton(onPressed: _load, child: const Text('重试')),
            if (_loaded) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('夜间切换校园线路'),
                subtitle:
                    const Text('后台监测运行时，周日至周四 23:00、周五和周六 23:30 切换。早晨恢复已选运营商。'),
                value: _carrier,
                onChanged: (value) => setState(() => _carrier = value),
              ),
              _time('恢复运营商时间', _restore, (value) => _restore = value),
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wi-Fi 连接规则'),
                subtitle: Text(_canDisconnect
                    ? '命中规则时断开当前连接。'
                    : '当前 Android 权限可识别规则，命中时通过监测通知提醒。'),
                value: _wifi,
                onChanged: (value) => setState(() => _wifi = value),
              ),
              if (!_ssidVisible)
                const Text('当前无法读取 Wi-Fi 名称。连接 Wi-Fi 后，可在系统设置中检查位置权限。'),
              if (_wifi) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('跟随夜间切换时段'),
                  value: _nightOnly,
                  onChanged: (value) => setState(() => _nightOnly = value),
                ),
                if (!_nightOnly) ...[
                  _time('每天开始', _start, (value) => _start = value),
                  _time('每天结束', _end, (value) => _end = value),
                  const Text('开始和结束相同表示全天生效。'),
                ],
                TextField(
                  controller: _allow,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '允许清单',
                    helperText: '每行一个 Wi-Fi 名称，留空允许全部',
                  ),
                ),
                TextField(
                  controller: _block,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '阻止清单',
                    helperText: '每行一个名称，阻止清单优先',
                  ),
                ),
                TextField(
                  controller: _rssi,
                  keyboardType:
                      const TextInputType.numberWithOptions(signed: true),
                  decoration: const InputDecoration(
                    labelText: '弱信号阈值（dBm）',
                    helperText: '范围 −95 至 −40，留空停用',
                  ),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(onPressed: _save, child: const Text('保存规则')),
            ],
          ],
        ),
      );
}
