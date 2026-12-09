import 'package:flutter/material.dart';

import '../../services/campus_network/campus_network_engine.dart';
import '../../services/windows_network_service.dart';
import '../../theme/app_theme.dart';

/// 「网络适配器」（仅 Windows）：查看有线/无线适配器状态，
/// 选择校园网请求的出站网卡，切换系统 DNS（静态 / 恢复 DHCP）。
class NetworkAdaptersPage extends StatefulWidget {
  const NetworkAdaptersPage({super.key});

  @override
  State<NetworkAdaptersPage> createState() => _NetworkAdaptersPageState();
}

class _NetworkAdaptersPageState extends State<NetworkAdaptersPage> {
  List<WindowsNetworkAdapter> _adapters = const [];
  bool _loading = true;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final adapters = await WindowsNetworkService.listAdapters();
      if (!mounted) return;
      setState(() {
        _adapters = adapters;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取网络适配器失败：$e';
      });
    }
  }

  Future<void> _setOutbound(String? ip) async {
    await CampusNetworkEngine.setOutboundAdapterIp(ip);
    if (!mounted) return;
    setState(() {});
    _showSnack(ip == null ? '已恢复跟随系统路由' : '出站网卡已设为 $ip');
  }

  Future<void> _setDnsDhcp(WindowsNetworkAdapter adapter) async {
    setState(() => _busy = true);
    final error = await WindowsNetworkService.setDnsDhcp(adapter.name);
    if (!mounted) return;
    setState(() => _busy = false);
    _showSnack(error ?? '已恢复 DHCP 自动获取 DNS');
    if (error == null) await _load();
  }

  Future<void> _setDnsStatic(WindowsNetworkAdapter adapter) async {
    final controller = TextEditingController(
      text: adapter.dns.isEmpty ? '' : adapter.dns.join(', '),
    );
    final servers = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('设置静态 DNS'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('适配器：${adapter.name}',
                style: TextStyle(fontSize: 12, color: context.textTertiary)),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                labelText: 'DNS 服务器',
                hintText: '例如 223.5.5.5, 119.29.29.29',
                helperText: '多个地址用逗号分隔，第一个为主 DNS',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final list = controller.text
                  .split(RegExp(r'[，,]'))
                  .map((item) => item.trim())
                  .where((item) => item.isNotEmpty)
                  .toList();
              Navigator.pop(context, list);
            },
            child: const Text('应用'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (servers == null || servers.isEmpty) return;
    setState(() => _busy = true);
    final error = await WindowsNetworkService.setDns(adapter.name, servers);
    if (!mounted) return;
    setState(() => _busy = false);
    _showSnack(error ?? '已把 ${adapter.name} 的 DNS 设为 ${servers.join('、')}');
    if (error == null) await _load();
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final outbound = CampusNetworkEngine.outboundAdapterIp;
    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : AppTheme.backgroundColor,
      appBar: AppBar(
        title: const Text('网络适配器',
            style: TextStyle(fontWeight: FontWeight.w600)),
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        foregroundColor: isDark ? Colors.white : AppTheme.primaryColor,
        elevation: 0.5,
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            _infoCard(isDark, outbound),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              _card(
                isDark,
                child: Text(_error!,
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFFEF4444))),
              )
            else if (_adapters.isEmpty)
              _card(
                isDark,
                child: Text('没有找到可用网络适配器。',
                    style: TextStyle(
                        fontSize: 12, color: context.textTertiary)),
              )
            else
              ..._adapters.map((adapter) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _adapterCard(isDark, adapter, outbound),
                  )),
          ],
        ),
      ),
    );
  }

  Widget _infoCard(bool isDark, String? outbound) {
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hub_outlined, size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('出站网卡',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            outbound == null
                ? '当前跟随系统路由。双网卡（有线 + 无线）同时在线时，可指定校园网请求走哪一张网卡。'
                : '当前出站网卡：$outbound（校园网探测、登录、注销都绑定该地址）。',
            style: TextStyle(fontSize: 12, color: context.textTertiary),
          ),
          if (outbound != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy || _loading ? null : () => _setOutbound(null),
              icon: const Icon(Icons.alt_route_rounded, size: 18),
              label: const Text('恢复跟随系统路由'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _adapterCard(
    bool isDark,
    WindowsNetworkAdapter adapter,
    String? outbound,
  ) {
    final selected =
        outbound != null && outbound.isNotEmpty && outbound == adapter.ipv4;
    final upColor = adapter.up
        ? const Color(0xFF10B981)
        : const Color(0xFF9CA3AF);
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                adapter.wireless
                    ? Icons.wifi_rounded
                    : Icons.settings_ethernet_rounded,
                size: 20,
                color: context.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(adapter.name,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary)),
              ),
              if (selected)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('出站中',
                      style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primaryColor)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(adapter.description,
              style: TextStyle(fontSize: 11, color: context.textTertiary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _tag('${adapter.typeLabel} · ${adapter.statusLabel}', upColor),
              if (adapter.ipv4.isNotEmpty) _tag(adapter.ipv4, null),
              if (adapter.gateway.isNotEmpty)
                _tag('网关 ${adapter.gateway}', null),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            adapter.dns.isEmpty ? 'DNS：自动（DHCP）' : 'DNS：${adapter.dns.join('、')}',
            style: TextStyle(fontSize: 11.5, color: context.textSecondary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy || adapter.ipv4.isEmpty
                    ? null
                    : () => _setOutbound(adapter.ipv4),
                child: Text(selected ? '已设为出站' : '设为出站网卡'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _setDnsDhcp(adapter),
                child: const Text('DNS 自动'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _setDnsStatic(adapter),
                child: const Text('DNS 静态'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tag(String text, Color? color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: (color ?? const Color(0xFF9CA3AF)).withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text,
          style: TextStyle(
              fontSize: 10.5,
              color: color ?? context.textSecondary,
              fontWeight: FontWeight.w500)),
    );
  }

  Widget _card(bool isDark, {required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: child,
    );
  }
}