import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/campus_network/campus_account_store.dart';
import '../../services/campus_network/campus_auto_reconnect.dart';
import '../../services/campus_network/campus_monitor_windows.dart';
import '../../services/campus_network/campus_network_engine.dart';
import '../../services/campus_network/campus_network_quality.dart';
import '../../services/campus_network/campus_network_types.dart';
import '../../services/campus_network/campus_rules_backup.dart';
import '../../services/campus_network/campus_schedule.dart';
import '../../services/campus_network/campus_self_service.dart';
import '../../services/campus_network/campus_webvpn.dart';
import '../../services/user_verification_service.dart';
import '../../theme/app_theme.dart';
import 'android_private_dns_tile.dart';
import 'campus_monitor_toggle.dart';
import 'network_adapters_page.dart';

/// 「服务 → 校园网」页面（阶段 2）。
///
/// 数据全部来自 [CampusNetworkEngine]：Windows 走 Rust 原生核心，
/// 原生核心不可用时降级为 Dart 兼容探测（只报状态，不提供登录）。
/// 首页的校园网小字与本页共用同一个 [CampusNetworkEngine.snapshotNotifier]。
class CampusNetworkPage extends StatefulWidget {
  const CampusNetworkPage({super.key});

  @override
  State<CampusNetworkPage> createState() => _CampusNetworkPageState();
}

class _CampusNetworkPageState extends State<CampusNetworkPage> {
  final TextEditingController _usernameCtl = TextEditingController();
  final TextEditingController _passwordCtl = TextEditingController();

  bool _obscure = true;
  bool _remember = true;
  bool _detecting = true;
  bool _busy = false;
  String _operator = '';
  String _note = '';
  bool _noteError = false;

  CampusNetworkSnapshot? _snapshot;
  List<CampusNetAccount> _accounts = <CampusNetAccount>[];
  String? _activeUsername;
  AutoReconnectSettings _autoSettings = const AutoReconnectSettings();
  AutoReconnectState _autoState = const AutoReconnectState();
  bool _autoBusy = false;
  List<CampusScheduleRule> _rules = const <CampusScheduleRule>[];
  bool _rulesTransferBusy = false;
  CampusScheduleRun? _lastRun;
  CampusQualitySettings _qualitySettings = const CampusQualitySettings();
  CampusQualityReport? _quality;
  List<CampusQualityHistoryEntry> _qualityHistory = const <CampusQualityHistoryEntry>[];
  CampusSpeedResult? _speed;
  bool _qualityBusy = false;
  bool _speedBusy = false;
  final TextEditingController _selfAccountCtl = TextEditingController();
  final TextEditingController _selfPasswordCtl = TextEditingController();
  bool _selfObscure = true;
  bool _selfRemember = true;
  bool _selfBusy = false;
  String _selfNote = '';
  bool _selfNoteError = false;
  List<CampusSelfOperator>? _selfOperators;
  List<CampusSelfSession>? _selfSessions;
  List<CampusSelfHistoryRow>? _selfHistory;
  CampusSelfBillSummary? _selfBill;
  final TextEditingController _vpnUserCtl = TextEditingController();
  final TextEditingController _vpnPasswordCtl = TextEditingController();
  final TextEditingController _vpnUrlCtl = TextEditingController();
  bool _vpnObscure = true;
  bool _vpnRemember = true;
  bool _vpnBusy = false;
  CampusWebVpnStatus _vpnStatus = CampusWebVpnStatus.unknown;
  String _vpnNote = '';
  bool _vpnNoteError = false;
  String _vpnWrapped = '';

  @override
  void initState() {
    super.initState();
    CampusNetworkEngine.snapshotNotifier.addListener(_onSnapshot);
    CampusAutoReconnect.stateNotifier.addListener(_onAutoState);
    CampusScheduleService.rulesNotifier.addListener(_onRules);
    CampusScheduleService.lastRunNotifier.addListener(_onLastRun);
    CampusNetworkQualityService.latestNotifier.addListener(_onQuality);
    CampusNetworkQualityService.historyNotifier.addListener(_onQualityHistory);
    _snapshot = CampusNetworkEngine.lastSnapshot;
    _quality = CampusNetworkQualityService.latest;
    _qualityHistory = CampusNetworkQualityService.history;
    _qualitySettings = CampusNetworkQualityService.settings;
    _autoSettings = CampusAutoReconnect.settings;
    _autoState = CampusAutoReconnect.state;
    _rules = CampusScheduleService.rules;
    _lastRun = CampusScheduleService.lastRun;
    _bootstrap();
  }

  @override
  void dispose() {
    CampusNetworkEngine.snapshotNotifier.removeListener(_onSnapshot);
    CampusAutoReconnect.stateNotifier.removeListener(_onAutoState);
    CampusScheduleService.rulesNotifier.removeListener(_onRules);
    CampusScheduleService.lastRunNotifier.removeListener(_onLastRun);
    CampusNetworkQualityService.latestNotifier.removeListener(_onQuality);
    CampusNetworkQualityService.historyNotifier.removeListener(_onQualityHistory);
    _usernameCtl.dispose();
    _passwordCtl.dispose();
    _selfAccountCtl.dispose();
    _selfPasswordCtl.dispose();
    _vpnUserCtl.dispose();
    _vpnPasswordCtl.dispose();
    _vpnUrlCtl.dispose();
    super.dispose();
  }

  void _onSnapshot() {
    if (!mounted) return;
    setState(() => _snapshot = CampusNetworkEngine.lastSnapshot);
  }

  void _onAutoState() {
    if (!mounted) return;
    setState(() => _autoState = CampusAutoReconnect.state);
  }

  void _onRules() {
    if (!mounted) return;
    setState(() => _rules = CampusScheduleService.rules);
  }

  void _onLastRun() {
    if (!mounted) return;
    setState(() => _lastRun = CampusScheduleService.lastRun);
  }

  void _onQuality() {
    if (!mounted) return;
    setState(() => _quality = CampusNetworkQualityService.latest);
  }

  void _onQualityHistory() {
    if (!mounted) return;
    setState(() => _qualityHistory = CampusNetworkQualityService.history);
  }

  Future<void> _bootstrap() async {
    _autoSettings = await CampusAutoReconnect.load();
    await CampusScheduleService.load();
    _qualitySettings = await CampusNetworkQualityService.load();
    // 定时轮询由应用启动时统一开启（main.dart），页面只负责读取与展示规则。
    if (mounted) {
      setState(() {
        _autoSettings = _autoSettings;
        _qualitySettings = _qualitySettings;
      });
    }
    await CampusNetworkEngine.init();
    final accounts = await CampusAccountStore.loadAccounts();
    final activeName = await CampusAccountStore.loadActiveUsername();
    final lastOperator = await CampusAccountStore.loadLastOperator();

    CampusNetAccount? active;
    for (final account in accounts) {
      if (account.username == activeName) {
        active = account;
        break;
      }
    }
    String password = '';
    String selfPassword = '';
    final vpnUser = await CampusWebVpnService.loadUsername();
    final vpnPassword = await CampusWebVpnService.loadPassword();
    if (active != null) {
      password = await CampusAccountStore.loadPassword(active.username);
      selfPassword = await CampusSelfService.loadPassword(active.username);
    }
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _activeUsername = active?.username;
      _operator = active?.operator ?? lastOperator;
      if (active != null) {
        _usernameCtl.text = active.username;
        _passwordCtl.text = password;
        _remember = password.isNotEmpty;
        _selfAccountCtl.text = active.username;
        _selfPasswordCtl.text = selfPassword;
        _selfRemember = selfPassword.isNotEmpty;
      }
      if (vpnUser.isNotEmpty) {
        _vpnUserCtl.text = vpnUser;
        _vpnPasswordCtl.text = vpnPassword;
        _vpnRemember = vpnPassword.isNotEmpty;
      }
    });
    await _detect();
  }

  Future<void> _detect() async {
    if (!mounted) return;
    setState(() => _detecting = true);
    try {
      final snapshot = await CampusNetworkEngine.detect();
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _detecting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _detecting = false;
        _note = '检测失败：$e';
        _noteError = true;
      });
    }
  }

  Future<void> _login() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = '';
      _noteError = false;
    });
    final result = await CampusNetworkEngine.login(
      username: _usernameCtl.text,
      password: _passwordCtl.text,
      operator: _operator,
      rememberPassword: _remember,
    );
    if (!mounted) return;
    final accounts = await CampusAccountStore.loadAccounts();
    final activeName = await CampusAccountStore.loadActiveUsername();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = result.message;
      _noteError = !result.success;
      _accounts = accounts;
      _activeUsername = activeName;
    });
  }

  Future<void> _logout() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('注销校园网'),
        content: const Text('注销后本机将断开校园网认证，需要重新登录才能上网。\n'
            '（只影响校园网会话，不影响教务登录与本机数据）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('注销'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _busy = true;
      _note = '';
      _noteError = false;
    });
    final result = await CampusNetworkEngine.logout();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = result.message;
      _noteError = !result.success;
    });
  }

  Future<void> _pickAccount() async {
    if (_accounts.isEmpty) {
      _showSnack('还没有保存的账号，登录一次后会自动记住');
      return;
    }
    final selected = await showModalBottomSheet<CampusNetAccount>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Row(
                  children: [
                    Text('选择校园网账号',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: ctx.textPrimary)),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, CampusNetAccount(username: '')),
                      child: const Text('新账号'),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _accounts.length,
                  itemBuilder: (itemCtx, index) {
                    final account = _accounts[index];
                    final active = account.username == _activeUsername;
                    return ListTile(
                      leading: Icon(
                        active
                            ? Icons.check_circle_rounded
                            : Icons.account_circle_outlined,
                        color: active ? AppTheme.primaryColor : itemCtx.textTertiary,
                      ),
                      title: Text(account.username),
                      subtitle: Text(CampusOperators.label(account.operator)),
                      trailing: IconButton(
                        tooltip: '删除该账号',
                        icon: const Icon(Icons.delete_outline_rounded, size: 20),
                        onPressed: () async {
                          final removed = await _confirmDelete(account);
                          if (removed && itemCtx.mounted) Navigator.pop(itemCtx);
                        },
                      ),
                      onTap: () => Navigator.pop(ctx, account),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    if (selected.username.isEmpty) {
      setState(() {
        _usernameCtl.clear();
        _passwordCtl.clear();
        _activeUsername = null;
      });
      return;
    }
    final password = await CampusAccountStore.loadPassword(selected.username);
    if (!mounted) return;
    setState(() {
      _activeUsername = selected.username;
      _operator = selected.operator;
      _usernameCtl.text = selected.username;
      _passwordCtl.text = password;
      _remember = password.isNotEmpty;
    });
  }

  Future<bool> _confirmDelete(CampusNetAccount account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除账号'),
        content: Text('将删除本机保存的 ${account.username} 校园网账号与密码，'
            '不影响已登录的网络会话。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true) return false;
    final accounts = await CampusAccountStore.removeAccount(account.username);
    if (!mounted) return false;
    setState(() {
      _accounts = accounts;
      if (_activeUsername == account.username) {
        _activeUsername = null;
        _passwordCtl.clear();
      }
    });
    return true;
  }

  Future<void> _editPortalUrl() async {
    final controller = TextEditingController(text: CampusNetworkEngine.portalUrl);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Portal 地址'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            hintText: 'http://10.1.99.100',
            helperText: '仅允许内网地址或 localhost',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('保存')),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    final saved = await CampusNetworkEngine.setPortalUrl(result);
    if (!mounted) return;
    _showSnack(saved.message, isError: !saved.success);
    await _detect();
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? const Color(0xFFEF4444) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor:
          isDark ? const Color(0xFF121212) : AppTheme.backgroundColor,
      appBar: AppBar(
        title: const Text('校园网',
            style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        foregroundColor: isDark ? Colors.white : AppTheme.primaryColor,
        elevation: 0.5,
        actions: [
          IconButton(
            tooltip: '重新检测',
            onPressed: _detecting ? null : _detect,
            icon: _detecting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          _buildStatusCard(isDark),
          const SizedBox(height: 16),
          _buildAccountCard(isDark),
          const SizedBox(height: 16),
          _buildAutoReconnectCard(isDark),
          const SizedBox(height: 16),
          _buildScheduleCard(isDark),
          const SizedBox(height: 16),
          _buildQualityCard(isDark),
          if (!kIsWeb && Platform.isAndroid) ...[
            const SizedBox(height: 16),
            _card(isDark, child: const CampusMonitorToggle()),
            const SizedBox(height: 16),
            _card(isDark, child: const AndroidPrivateDnsTile()),
          ],
          const SizedBox(height: 16),
          _buildSelfServiceCard(isDark),
          const SizedBox(height: 16),
          _buildWebVpnCard(isDark),
          if (_isWindowsDesktop) _buildNetworkAdapterEntry(isDark),
          const SizedBox(height: 16),
          _buildInfoCard(isDark),
        ],
      ),
    );
  }

  Widget _buildStatusCard(bool isDark) {
    final snapshot = _snapshot;
    final status = snapshot?.status ?? CampusNetStatus.unknown;
    final color = Color(status.colorValue);

    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  status.label,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
              ),
              _sourceBadge(isDark),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            snapshot?.message.isNotEmpty == true
                ? snapshot!.message
                : '尚未检测，点击右上角刷新',
            style: TextStyle(fontSize: 12.5, color: context.textSecondary),
          ),
          if (snapshot?.uid != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.badge_outlined, size: 15, color: context.textTertiary),
                const SizedBox(width: 6),
                Text('在线账号 ${snapshot!.uid}',
                    style:
                        TextStyle(fontSize: 12, color: context.textTertiary)),
              ],
            ),
          ],
          if (snapshot?.errorKind != null) ...[
            const SizedBox(height: 6),
            Text('错误分类：${snapshot!.errorKind}',
                style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                _formatTime(snapshot?.checkedAt),
                style: TextStyle(fontSize: 11.5, color: context.textTertiary),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _detecting ? null : _detect,
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: Text(_detecting ? '检测中…' : '重新检测'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceBadge(bool isDark) {
    final native = CampusNetworkEngine.nativeAvailable;
    final label = native
        ? '原生核心 ${CampusNetworkEngine.nativeVersion ?? ''}'.trim()
        : '兼容模式';
    final color = native ? const Color(0xFF10B981) : const Color(0xFFF59E0B);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10.5, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildAccountCard(bool isDark) {
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('校园网账号',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: context.textPrimary)),
              ),
              TextButton.icon(
                onPressed: _pickAccount,
                icon: const Icon(Icons.people_outline_rounded, size: 18),
                label: Text(_accounts.isEmpty ? '账号' : '${_accounts.length} 个账号'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _usernameCtl,
            decoration: const InputDecoration(
              labelText: '学号 / 用户名',
              hintText: '例如 2023123456',
              prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordCtl,
            obscureText: _obscure,
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
              suffixIcon: IconButton(
                onPressed: _togglePasswordVisibility,
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _operator,
            decoration: const InputDecoration(
              labelText: '运营商',
              prefixIcon: Icon(Icons.router_outlined, size: 20),
            ),
            items: CampusOperators.presets
                .map((preset) => DropdownMenuItem<String>(
                      value: preset.$1,
                      child: Text(preset.$2),
                    ))
                .toList(),
            onChanged: (value) => setState(() => _operator = value ?? ''),
          ),
          const SizedBox(height: 6),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _remember,
            onChanged: (value) => setState(() => _remember = value),
            title: Text('记住密码',
                style: TextStyle(fontSize: 13.5, color: context.textPrimary)),
            subtitle: Text(
              '密码保存在系统安全存储（Windows DPAPI / Android Keystore）',
              style: TextStyle(fontSize: 11.5, color: context.textTertiary),
            ),
          ),
          if (_note.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _note,
              style: TextStyle(
                fontSize: 12.5,
                color: _noteError ? const Color(0xFFEF4444) : const Color(0xFF10B981),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _login,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.login_rounded, size: 18),
                  label: const Text('登录校园网'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _logout,
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('注销'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAutoReconnectCard(bool isDark) {
    final enabled = _autoSettings.enabled;
    const intervals = <int>[120, 300, 600, 1800];
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.autorenew_rounded,
                  size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('自动重连',
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
              const Spacer(),
              Switch.adaptive(
                value: enabled,
                onChanged: _autoBusy ? null : _toggleAuto,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '按间隔检测校园网；掉线或未认证时用保存的账号自动重新登录。',
            style:
                TextStyle(fontSize: 12, height: 1.5, color: context.textSecondary),
          ),
          if (enabled) ...[
            const SizedBox(height: 12),
            Text('检测间隔',
                style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final seconds in intervals)
                  ChoiceChip(
                    label: Text('${seconds ~/ 60} 分钟'),
                    selected:
                        _autoSettings.effectiveIntervalSeconds == seconds,
                    onSelected:
                        _autoBusy ? null : (_) => _setAutoInterval(seconds),
                  ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text('仅在「校园网未认证」时尝试登录',
                      style: TextStyle(
                          fontSize: 12.5, color: context.textSecondary)),
                ),
                Switch.adaptive(
                  value: _autoSettings.onlyWhenCaptive,
                  onChanged: _autoBusy ? null : _toggleOnlyCaptive,
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _autoState.summary,
                    style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: _autoState.lastSuccess
                            ? const Color(0xFF10B981)
                            : context.textTertiary),
                  ),
                ),
                TextButton(
                  onPressed: _autoBusy ? null : _checkAutoNow,
                  child: Text(_autoBusy ? '检查中…' : '立即检查'),
                ),
              ],
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _autoState.lastAttemptAt == null
                    ? '未启用：开启后校园网掉线会自动重新认证。'
                    : _autoState.summary,
                style: TextStyle(fontSize: 11.5, color: context.textTertiary),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _saveAuto(AutoReconnectSettings next) async {
    setState(() => _autoBusy = true);
    await CampusAutoReconnect.apply(next);
    if (!mounted) return;
    setState(() {
      _autoBusy = false;
      _autoSettings = next;
      _autoState = CampusAutoReconnect.state;
    });
  }

  Future<void> _toggleAuto(bool value) =>
      _saveAuto(_autoSettings.copyWith(enabled: value));

  Future<void> _setAutoInterval(int seconds) =>
      _saveAuto(_autoSettings.copyWith(intervalSeconds: seconds));

  Future<void> _toggleOnlyCaptive(bool value) =>
      _saveAuto(_autoSettings.copyWith(onlyWhenCaptive: value));

  Future<void> _checkAutoNow() async {
    setState(() => _autoBusy = true);
    final state = await CampusAutoReconnect.runOnce(manual: true);
    if (!mounted) return;
    setState(() {
      _autoBusy = false;
      _autoState = state;
    });
  }

  Widget _buildScheduleCard(bool isDark) {
    final rules = _rules;
    final lastRun = _lastRun;
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.schedule_rounded,
                  size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('定时任务',
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
              const Spacer(),
              TextButton.icon(
                onPressed: _addSchedule,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('添加'),
              ),
            ],
          ),
          Text(
            '到点自动登录或注销；规则保存在本机，应用运行期间生效。',
            style: TextStyle(
                fontSize: 12, height: 1.5, color: context.textSecondary),
          ),
          if (!kIsWeb && Platform.isAndroid)
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _rulesTransferBusy
                      ? null
                      : () => _transferSchedules(importing: true),
                  child: const Text('导入规则'),
                ),
                TextButton(
                  onPressed: _rulesTransferBusy
                      ? null
                      : () => _transferSchedules(importing: false),
                  child: const Text('导出规则'),
                ),
              ],
            ),
          if (rules.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('还没有定时任务。',
                  style: TextStyle(
                      fontSize: 11.5, color: context.textTertiary)),
            )
          else
            for (final rule in rules)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        rule.summary,
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: context.textPrimary),
                      ),
                    ),
                    Switch.adaptive(
                      value: rule.enabled,
                      onChanged: (value) => _toggleRule(rule, value),
                    ),
                    IconButton(
                      tooltip: '删除',
                      iconSize: 18,
                      onPressed: () => _deleteRule(rule),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
              ),
          if (lastRun != null) ...[
            const SizedBox(height: 8),
            Text(
              '${_two(lastRun.at.hour)}:${_two(lastRun.at.minute)} ${lastRun.success ? '成功' : '失败'}：${lastRun.message}',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: lastRun.success
                    ? const Color(0xFF10B981)
                    : const Color(0xFFEF4444),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  Future<void> _transferSchedules({required bool importing}) async {
    setState(() => _rulesTransferBusy = true);
    try {
      if (importing) {
        final imported = await CampusRulesBackup.readImport();
        if (!mounted || imported == null) return;
        final count = await CampusRulesBackup.addDisabledRules(imported.rules);
        final windows = imported.windows;
        final monitorRules = imported.monitorRules;
        if (!mounted) return;
        if (windows != null || monitorRules != null) {
          final replace = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('导入后台监测配置'),
              content: Text([
                if (windows != null) '替换为文件中的 ${windows.length} 组巡检时段。',
                if (monitorRules != null) '替换 Wi-Fi 与运营商规则。导入后可手动启用。',
              ].join('\n')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('保留当前')),
                FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('替换')),
              ],
            ),
          );
          if (replace == true) {
            if (windows != null) await CampusMonitorWindows.save(windows);
            if (monitorRules != null) await monitorRules.save();
            _showSnack('已导入后台监测配置和 $count 条定时任务');
            return;
          }
        }
        _showSnack(count == 0 ? '没有新的定时任务' : '已导入 $count 条定时任务。确认账号后可逐条启用。');
      } else if (await CampusRulesBackup.export()) {
        _showSnack('定时规则已导出');
      }
    } on FormatException catch (error) {
      _showSnack(error.message, isError: true);
    } catch (_) {
      _showSnack(importing ? '读取规则文件失败' : '保存规则文件失败', isError: true);
    } finally {
      if (mounted) setState(() => _rulesTransferBusy = false);
    }
  }

  Future<void> _toggleRule(CampusScheduleRule rule, bool enabled) async {
    await CampusScheduleService.setEnabled(rule.id, enabled);
  }

  Future<void> _deleteRule(CampusScheduleRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除定时任务'),
        content: Text('确定删除「${rule.summary}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await CampusScheduleService.remove(rule.id);
    }
  }

  Future<void> _addSchedule() async {
    var action = CampusScheduleAction.login;
    var time = const TimeOfDay(hour: 7, minute: 30);
    final days = <int>{1, 2, 3, 4, 5};
    var operator = '';
    final rule = await showDialog<CampusScheduleRule>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('添加定时任务'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('自动登录'),
                      selected: action == CampusScheduleAction.login,
                      onSelected: (_) => setDialogState(
                          () => action = CampusScheduleAction.login),
                    ),
                    ChoiceChip(
                      label: const Text('自动注销'),
                      selected: action == CampusScheduleAction.logout,
                      onSelected: (_) => setDialogState(
                          () => action = CampusScheduleAction.logout),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showTimePicker(
                      context: dialogContext,
                      initialTime: time,
                    );
                    if (picked != null) {
                      setDialogState(() => time = picked);
                    }
                  },
                  icon: const Icon(Icons.access_time_rounded, size: 18),
                  label: Text('时间 ${_two(time.hour)}:${_two(time.minute)}'),
                ),
                const SizedBox(height: 12),
                Text('生效星期',
                    style: TextStyle(
                        fontSize: 12.5, color: context.textSecondary)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var d = 1; d <= 7; d++)
                      FilterChip(
                        label: Text('周${'一二三四五六日'[d - 1]}'),
                        selected: days.contains(d),
                        onSelected: (value) => setDialogState(() {
                          if (value) {
                            days.add(d);
                          } else {
                            days.remove(d);
                          }
                        }),
                      ),
                  ],
                ),
                if (action == CampusScheduleAction.login) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: operator,
                    decoration: const InputDecoration(labelText: '运营商'),
                    items: [
                      for (final preset in CampusOperators.presets)
                        DropdownMenuItem(
                          value: preset.$1,
                          child: Text(preset.$2),
                        ),
                    ],
                    onChanged: (value) =>
                        setDialogState(() => operator = value ?? ''),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: days.isEmpty
                  ? null
                  : () => Navigator.pop(
                        dialogContext,
                        CampusScheduleRule(
                          id: DateTime.now()
                              .microsecondsSinceEpoch
                              .toString(),
                          action: action,
                          hour: time.hour,
                          minute: time.minute,
                          weekdays: Set<int>.from(days),
                          operator: operator,
                        ),
                      ),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (rule != null) {
      await CampusScheduleService.upsert(rule);
    }
  }
  Widget _buildQualityCard(bool isDark) {
    final report = _quality;
    final history = _qualityHistory;
    final averageDns = report?.averageDnsMs;
    final averageHttps = report?.averageHttpsMs;
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed_rounded, size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('网络质量',
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
              const Spacer(),
              if (_qualityBusy)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                TextButton.icon(
                  onPressed: _measureQuality,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('立即测量'),
                ),
            ],
          ),
          Text(
            '检测 Portal 延迟、DNS 解析与常用 HTTPS 站点响应；可周期采样并保留最近 50 条记录。',
            style: TextStyle(
                fontSize: 12, height: 1.5, color: context.textSecondary),
          ),
          if (report == null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('还没有测量记录，点右上角『立即测量』。',
                  style: TextStyle(
                      fontSize: 11.5, color: context.textTertiary)),
            )
          else ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Color(report.grade.colorValue)
                        .withOpacity(isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    report.grade.label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Color(report.grade.colorValue),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    report.summary,
                    style: TextStyle(
                        fontSize: 12, color: context.textPrimary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _qualityRow(
              'Portal 延迟',
              report.portalLatencyMs == null
                  ? (report.portalReachable ? '已连接' : '不可达')
                  : '${report.portalLatencyMs} ms',
            ),
            if (report.gateway case final gateway?)
              _qualityRow('Wi-Fi 网关', gateway.ok ? '${gateway.ms} ms' : '未应答'),
            if (report.doh case final doh?)
              _qualityRow('DoH 测试', doh.ok ? '${doh.ms} ms' : '未取得解析结果'),
            if (report.congestionConfirmed case final confirmed?)
              _qualityRow('HTTPS 高延迟复核', confirmed ? '连续两次高延迟' : '复测已恢复'),
            _qualityRow(
              'DNS 解析',
              averageDns == null
                  ? '${report.okDnsCount}/${report.dns.length} 可用'
                  : '${report.okDnsCount}/${report.dns.length} 可用 · 平均 ${averageDns.round()} ms',
            ),
            _qualityRow(
              'HTTPS 响应',
              averageHttps == null
                  ? '${report.okHttpsCount}/${report.https.length} 可用'
                  : '${report.okHttpsCount}/${report.https.length} 可用 · 平均 ${averageHttps.round()} ms',
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _speed == null
                      ? (_speedBusy ? '测速中…' : '测速：未测速')
                      : '测速：${_speed!.summary}',
                  style: TextStyle(
                      fontSize: 12, height: 1.4, color: context.textSecondary),
                ),
              ),
              TextButton.icon(
                onPressed: _speedBusy ? null : _runSpeedTest,
                icon: const Icon(Icons.download_rounded, size: 17),
                label: const Text('测速'),
              ),
            ],
          ),
          const Divider(height: 22),
          Row(
            children: [
              Expanded(
                child: Text(
                  _qualitySettings.enabled
                      ? '周期采样（每 ${_qualityIntervalLabel(_qualitySettings.effectiveIntervalSeconds)}）'
                      : '周期采样（已关闭）',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: context.textPrimary),
                ),
              ),
              Switch.adaptive(
                value: _qualitySettings.enabled,
                onChanged: _setQualityEnabled,
              ),
            ],
          ),
          if (_qualitySettings.enabled)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final seconds in const <int>[60, 300, 600, 1800])
                  ChoiceChip(
                    label: Text(_qualityIntervalLabel(seconds)),
                    selected: _qualitySettings.effectiveIntervalSeconds ==
                        seconds,
                    onSelected: (_) => _setQualityInterval(seconds),
                  ),
              ],
            ),
          if (history.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('最近记录',
                style: TextStyle(
                    fontSize: 11.5, color: context.textTertiary)),
            for (final entry in history.take(5))
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  entry.summary,
                  style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: context.textSecondary),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _qualityRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SizedBox(
            width: 78,
            child: Text(label,
                style: TextStyle(
                    fontSize: 12, color: context.textSecondary)),
          ),
          Expanded(
            child: Text(value,
                style: TextStyle(
                    fontSize: 12, color: context.textPrimary)),
          ),
        ],
      ),
    );
  }

  static String _qualityIntervalLabel(int seconds) {
    if (seconds < 120) return '1 分钟';
    if (seconds < 600) return '5 分钟';
    if (seconds < 1800) return '10 分钟';
    return '30 分钟';
  }

  Future<void> _measureQuality() async {
    if (_qualityBusy) return;
    setState(() => _qualityBusy = true);
    try {
      await CampusNetworkQualityService.measureNow();
    } catch (error) {
      _showSnack('测量失败：$error');
    } finally {
      if (mounted) setState(() => _qualityBusy = false);
    }
  }

  Future<void> _runSpeedTest() async {
    if (_speedBusy) return;
    setState(() => _speedBusy = true);
    try {
      final result = await CampusNetworkQualityService.speedTest();
      if (!mounted) return;
      setState(() => _speed = result);
    } catch (error) {
      _showSnack('测速失败：$error');
    } finally {
      if (mounted) setState(() => _speedBusy = false);
    }
  }

  Future<void> _setQualityEnabled(bool enabled) async {
    final next = _qualitySettings.copyWith(enabled: enabled);
    await CampusNetworkQualityService.apply(next);
    if (mounted) setState(() => _qualitySettings = next);
  }

  Future<void> _setQualityInterval(int seconds) async {
    final next = _qualitySettings.copyWith(intervalSeconds: seconds);
    await CampusNetworkQualityService.apply(next);
    if (mounted) setState(() => _qualitySettings = next);
  }

  Widget _buildSelfServiceCard(bool isDark) {
    final operators = _selfOperators;
    final sessions = _selfSessions;
    final history = _selfHistory;
    final bill = _selfBill;

    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.build_circle_outlined, size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('自助服务',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
              const Spacer(),
              Text('Dr.COM Self',
                  style: TextStyle(fontSize: 11, color: context.textTertiary)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '查询运营商绑定、在线设备与上网记录，可强制下线本人在线会话；需要连接校园网。',
            style: TextStyle(fontSize: 12, height: 1.5, color: context.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _selfAccountCtl,
            decoration: const InputDecoration(
              labelText: '学号',
              hintText: '自助服务登录学号',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _selfPasswordCtl,
            obscureText: _selfObscure,
            decoration: InputDecoration(
              labelText: '自助服务密码',
              hintText: '默认为身份证后 6 位',
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _selfObscure ? '显示密码' : '隐藏密码',
                icon: Icon(_selfObscure
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                    size: 18),
                onPressed: _toggleSelfPasswordVisibility,
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text('记住密码',
                    style: TextStyle(fontSize: 13, color: context.textPrimary)),
              ),
              Switch.adaptive(
                value: _selfRemember,
                onChanged: (value) => setState(() => _selfRemember = value),
              ),
              TextButton(
                onPressed: _openSelfPortal,
                child: const Text('打开自助门户'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _selfActionButton('绑定状态', Icons.link_rounded, _querySelfBind),
              _selfActionButton('在线设备', Icons.devices_rounded, _querySelfOnline),
              _selfActionButton('上网记录', Icons.history_rounded, _querySelfHistory),
              _selfActionButton('账单汇总', Icons.receipt_long_rounded, _querySelfBill),
            ],
          ),
          if (_selfBusy) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(_selfNote,
                    style: TextStyle(fontSize: 12, color: context.textSecondary)),
              ],
            ),
          ] else if (_selfNote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_selfNote,
                style: TextStyle(
                    fontSize: 12,
                    color: _selfNoteError
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF10B981))),
          ],
          if (operators != null && operators.isNotEmpty) ...[
            const Divider(height: 24),
            Text('运营商绑定',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary)),
            const SizedBox(height: 6),
            for (final item in operators)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 76,
                      child: Text(item.label,
                          style: TextStyle(
                              fontSize: 12, color: context.textSecondary)),
                    ),
                    Expanded(
                      child: Text(
                        item.bound ? item.maskedAccount : '未绑定',
                        style: TextStyle(
                            fontSize: 12,
                            color: item.bound
                                ? context.textPrimary
                                : context.textTertiary),
                      ),
                    ),
                    Text(item.bound ? '已绑定' : '—',
                        style: TextStyle(
                            fontSize: 11,
                            color: item.bound
                                ? const Color(0xFF10B981)
                                : context.textTertiary)),
                  ],
                ),
              ),
          ],
          if (sessions != null) ...[
            const Divider(height: 24),
            Row(
              children: [
                Text('在线设备',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary)),
                const SizedBox(width: 6),
                Text('${sessions.length} 台',
                    style: TextStyle(
                        fontSize: 11, color: context.textTertiary)),
              ],
            ),
            if (sessions.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('当前没有在线设备',
                    style: TextStyle(
                        fontSize: 12, color: context.textTertiary)),
              )
            else
              for (final session in sessions)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        session.terminalLabel == '电脑'
                            ? Icons.computer_rounded
                            : Icons.smartphone_rounded,
                        size: 18,
                        color: context.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${session.terminalLabel} · ${session.ip.isEmpty ? '未知 IP' : session.ip}',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: context.textPrimary),
                            ),
                            Text(
                              '${session.useTimeText} · ${session.trafficText}',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: context.textTertiary),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: _selfBusy
                            ? null
                            : () => _kickSelfSession(session),
                        child: const Text('下线'),
                      ),
                    ],
                  ),
                ),
          ],
          if (history != null) ...[
            const Divider(height: 24),
            Text('最近上网记录',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary)),
            const SizedBox(height: 6),
            if (history.isEmpty)
              Text('暂无上网记录',
                  style: TextStyle(
                      fontSize: 12, color: context.textTertiary))
            else
              for (final row in history.take(10))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 92,
                        child: Text(row.loginTimeText,
                            style: TextStyle(
                                fontSize: 11,
                                color: context.textSecondary)),
                      ),
                      Expanded(
                        child: Text(
                          '${row.durationText} · ${row.flowText}',
                          style: TextStyle(
                              fontSize: 11, color: context.textPrimary),
                        ),
                      ),
                      Text(row.ip,
                          style: TextStyle(
                              fontSize: 11,
                              color: context.textTertiary)),
                    ],
                  ),
                ),
          ],
          if (bill != null) ...[
            const Divider(height: 24),
            Text('账单汇总',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary)),
            const SizedBox(height: 6),
            Text(bill.summaryText,
                style: TextStyle(
                    fontSize: 12, height: 1.5, color: context.textSecondary)),
          ],
        ],
      ),
    );
  }

  Widget _selfActionButton(String label, IconData icon, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: _selfBusy ? null : onTap,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  Future<void> _runSelfQuery(String label, Future<void> Function(String account, String password) query) async {
    if (_selfBusy) return;
    final account = _selfAccountCtl.text.trim();
    final password = _selfPasswordCtl.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() {
        _selfNote = account.isEmpty
            ? '请先填写学号'
            : '请填写自助服务密码（默认为身份证后 6 位）';
        _selfNoteError = true;
      });
      return;
    }
    setState(() {
      _selfBusy = true;
      _selfNote = '正在查询$label…';
      _selfNoteError = false;
    });
    try {
      await query(account, password);
      if (_selfRemember) {
        await CampusSelfService.savePassword(account, password);
      }
      if (mounted) setState(() => _selfNote = '$label完成');
    } catch (error) {
      if (mounted) {
        setState(() {
          _selfNote =
              '$label失败：${error is StateError ? error.message : error}';
          _selfNoteError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _selfBusy = false);
    }
  }

  Future<void> _querySelfBind() {
    return _runSelfQuery('绑定状态查询', (account, password) async {
      final operators = await CampusSelfService.queryBindStatus(
          account: account, password: password);
      if (mounted) setState(() => _selfOperators = operators);
    });
  }

  Future<void> _querySelfOnline() {
    return _runSelfQuery('在线设备查询', (account, password) async {
      final sessions = await CampusSelfService.onlineSessions(
          account: account, password: password);
      if (mounted) setState(() => _selfSessions = sessions);
    });
  }

  Future<void> _querySelfHistory() {
    return _runSelfQuery('上网记录查询', (account, password) async {
      final rows = await CampusSelfService.loginHistory(
          account: account, password: password);
      if (mounted) setState(() => _selfHistory = rows);
    });
  }

  Future<void> _querySelfBill() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, 1);
    return _runSelfQuery('账单汇总查询', (account, password) async {
      final summary = await CampusSelfService.billSummary(
          account: account,
          password: password,
          start: start,
          end: now);
      if (mounted) setState(() => _selfBill = summary);
    });
  }

  /// 敏感操作验证：Windows Hello（可用时）或输入已保存的校园网密码。
  Future<bool> _verifySensitiveAction(String reason) async {
    if (UserVerificationService.supported) {
      final result = await UserVerificationService.verify(reason: reason);
      if (result.verified) return true;
      if (result.available) {
        _showSnack(result.message.isEmpty ? '身份验证未通过' : result.message);
        return false;
      }
      // 系统验证不可用（未设置 Windows Hello 等）→ 回退到账户密码确认。
    }
    return _verifyWithAccountPassword(reason);
  }

  Future<bool> _verifyWithAccountPassword(String reason) async {
    final username = await CampusAccountStore.loadActiveUsername();
    final stored = username == null || username.isEmpty
        ? null
        : await CampusAccountStore.loadPassword(username);
    if (stored == null || stored.isEmpty) {
      _showSnack('需要验证身份：请先在校园网页面保存账户与密码');
      return false;
    }
    if (!mounted) return false;
    final input = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _AccountPasswordVerifyDialog(reason: reason),
    );
    if (input == null) return false;
    if (stored == input) return true;
    _showSnack('密码不正确');
    return false;
  }

  Future<void> _togglePasswordVisibility() async {
    if (!_obscure) {
      setState(() => _obscure = true);
      return;
    }
    if (_passwordCtl.text.isNotEmpty &&
        !await _verifySensitiveAction('查看已保存的校园网密码')) {
      return;
    }
    if (!mounted) return;
    setState(() => _obscure = false);
  }

  Future<void> _toggleSelfPasswordVisibility() async {
    if (!_selfObscure) {
      setState(() => _selfObscure = true);
      return;
    }
    if (_selfPasswordCtl.text.isNotEmpty &&
        !await _verifySensitiveAction('查看已保存的自助服务密码')) {
      return;
    }
    if (!mounted) return;
    setState(() => _selfObscure = false);
  }

  Future<void> _toggleVpnPasswordVisibility() async {
    if (!_vpnObscure) {
      setState(() => _vpnObscure = true);
      return;
    }
    if (_vpnPasswordCtl.text.isNotEmpty &&
        !await _verifySensitiveAction('查看已保存的 WebVPN 密码')) {
      return;
    }
    if (!mounted) return;
    setState(() => _vpnObscure = false);
  }

  Future<void> _kickSelfSession(CampusSelfSession session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('强制下线'),
        content: Text(
          '确定让「${session.terminalLabel} · ${session.ip}」下线吗？'
          '该设备需要重新认证才能上网。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('下线'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final verified = await _verifySensitiveAction('管理校园网在线设备');
    if (!verified) return;

    final account = _selfAccountCtl.text.trim();
    final password = _selfPasswordCtl.text;
    setState(() => _selfBusy = true);
    try {
      final ok = await CampusSelfService.kickSession(
          account: account, password: password, sessionId: session.sessionId);
      if (!mounted) return;
      setState(() {
        _selfNote = ok ? '已通知该设备下线' : '下线请求未被服务器接受';
        _selfNoteError = !ok;
      });
      if (ok) {
        final sessions = await CampusSelfService.onlineSessions(
            account: account, password: password);
        if (mounted) setState(() => _selfSessions = sessions);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _selfNote = '下线失败：$error';
          _selfNoteError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _selfBusy = false);
    }
  }

  Future<void> _openSelfPortal() async {
    final uri = Uri.parse('${CampusSelfService.selfBaseUrl}/login/');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) _showSnack('无法打开浏览器');
    } catch (error) {
      _showSnack('打开自助门户失败：$error');
    }
  }
  Widget _buildInfoCard(bool isDark) {
    final nativeAvailable = CampusNetworkEngine.nativeAvailable;
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                nativeAvailable ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
                size: 18,
                color: nativeAvailable
                    ? const Color(0xFF10B981)
                    : const Color(0xFFF59E0B),
              ),
              const SizedBox(width: 8),
              Text(
                nativeAvailable ? '原生校园网核心已接入' : 'Dart 兼容模式',
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            nativeAvailable
                ? 'Windows / Android 均由同一份 Rust 核心负责 Portal 探测、登录、注销与运营商处理'
                    '（Windows: campus_network_ffi.dll，Android: libcampus_network_ffi.so）。'
                    '校园网会话与教务登录、WebVPN 会话相互独立。'
                : '当前只能检测校园网状态。登录 / 注销需要原生核心：Windows 执行 '
                    'scripts/build_rust_windows.ps1，Android 执行 scripts/build_rust_android.ps1，'
                    '重新构建后生效。',
            style: TextStyle(fontSize: 12, height: 1.5, color: context.textSecondary),
          ),
          if (!nativeAvailable && CampusNetworkEngine.nativeError != null) ...[
            const SizedBox(height: 8),
            Text(
              CampusNetworkEngine.nativeError!,
              style: TextStyle(fontSize: 11, color: context.textTertiary),
            ),
          ],
          const Divider(height: 24),
          InkWell(
            onTap: _editPortalUrl,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.dns_outlined, size: 18, color: context.textTertiary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Portal 地址',
                        style:
                            TextStyle(fontSize: 13, color: context.textPrimary)),
                  ),
                  Text(
                    CampusNetworkEngine.portalUrl,
                    style: TextStyle(fontSize: 12, color: context.textTertiary),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: context.textTertiary),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ WebVPN

  Future<void> _refreshVpnStatus() async {
    setState(() => _vpnBusy = true);
    try {
      final status = await CampusWebVpnService.status();
      if (!mounted) return;
      setState(() {
        _vpnStatus = status;
        _vpnBusy = false;
        _vpnNote = status.message;
        _vpnNoteError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _vpnBusy = false;
        _vpnNote = 'WebVPN 状态查询失败：$e';
        _vpnNoteError = true;
      });
    }
  }

  Future<void> _vpnLogin() async {
    setState(() => _vpnBusy = true);
    final result = await CampusWebVpnService.login(
      username: _vpnUserCtl.text,
      password: _vpnPasswordCtl.text,
      remember: _vpnRemember,
    );
    if (!mounted) return;
    setState(() {
      _vpnBusy = false;
      _vpnNote = result.message;
      _vpnNoteError = !result.success;
      if (result.success) {
        _vpnStatus = CampusWebVpnStatus(
          loggedIn: true,
          gateway: CampusWebVpnService.gateway,
          message: result.message,
        );
      }
    });
  }

  Future<void> _vpnLogout() async {
    setState(() => _vpnBusy = true);
    try {
      final done = await CampusWebVpnService.logout();
      if (!mounted) return;
      setState(() {
        _vpnBusy = false;
        _vpnNote = done ? '已退出 WebVPN 会话' : 'WebVPN 注销失败';
        _vpnNoteError = !done;
        if (done) {
          _vpnStatus = CampusWebVpnStatus.unknown;
          _vpnWrapped = '';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _vpnBusy = false;
        _vpnNote = 'WebVPN 注销失败：$e';
        _vpnNoteError = true;
      });
    }
  }

  Future<void> _vpnWrapAndOpen() async {
    setState(() => _vpnBusy = true);
    try {
      final wrapped = await CampusWebVpnService.wrapUrl(_vpnUrlCtl.text);
      if (!mounted) return;
      setState(() {
        _vpnBusy = false;
        _vpnWrapped = wrapped;
        _vpnNote = '已生成 WebVPN 访问链接';
        _vpnNoteError = false;
      });
      final uri = Uri.tryParse(wrapped);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _vpnBusy = false;
        _vpnNote = '生成 WebVPN 链接失败：$e';
        _vpnNoteError = true;
      });
    }
  }

  Widget _vpnStatusChip(CampusWebVpnStatus status) {
    final color = status.loggedIn ? const Color(0xFF10B981) : const Color(0xFF9CA3AF);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(status.loggedIn ? 'WebVPN 会话有效' : status.label,
              style: TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }

  Widget _buildWebVpnCard(bool isDark) {
    return _card(
      isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.vpn_key_outlined,
                  size: 18, color: context.textSecondary),
              const SizedBox(width: 8),
              Text('校外访问',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary)),
              const Spacer(),
              Text('WebVPN',
                  style: TextStyle(
                      fontSize: 11.5, color: context.textTertiary)),
            ],
          ),
          const SizedBox(height: 6),
          Text('通过 WebVPN 网关访问校内资源；会话独立于校园网认证与教务登录。',
              style: TextStyle(fontSize: 12, color: context.textTertiary)),
          const SizedBox(height: 10),
          Row(
            children: [
              _vpnStatusChip(_vpnStatus),
              const Spacer(),
              TextButton.icon(
                onPressed: _vpnBusy ? null : _refreshVpnStatus,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('刷新状态'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _vpnUserCtl,
            decoration: const InputDecoration(
              labelText: 'WebVPN 账号',
              hintText: '通常为学号',
              prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _vpnPasswordCtl,
            obscureText: _vpnObscure,
            decoration: InputDecoration(
              labelText: 'WebVPN 密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
              suffixIcon: IconButton(
                onPressed: _toggleVpnPasswordVisibility,
                icon: Icon(
                  _vpnObscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                ),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _vpnRemember,
                  onChanged: (value) => setState(() => _vpnRemember = value),
                  title: const Text('记住密码',
                      style: TextStyle(fontSize: 13)),
                  subtitle: Text('密码保存在系统安全存储（DPAPI / Keystore）',
                      style: TextStyle(
                          fontSize: 11, color: context.textTertiary)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _vpnBusy ? null : _vpnLogin,
                  icon: _vpnBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.login_rounded, size: 18),
                  label: const Text('登录 WebVPN'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _vpnBusy ? null : _vpnLogout,
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('注销'),
                ),
              ),
            ],
          ),
          if (_vpnNote.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_vpnNote,
                style: TextStyle(
                    fontSize: 11.5,
                    color: _vpnNoteError
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF10B981))),
          ],
          const Divider(height: 24),
          Text('访问校内地址',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary)),
          const SizedBox(height: 6),
          TextField(
            controller: _vpnUrlCtl,
            decoration: const InputDecoration(
              hintText: 'http://10.1.80.200:8080/Self',
              labelText: '校内地址',
              prefixIcon: Icon(Icons.link_rounded, size: 20),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _vpnBusy ? null : _vpnWrapAndOpen,
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('转换为 WebVPN 链接并打开'),
            ),
          ),
          if (_vpnWrapped.isNotEmpty) ...[
            const SizedBox(height: 8),
            SelectableText(_vpnWrapped,
                style: TextStyle(
                    fontSize: 11, color: context.textTertiary)),
          ],
        ],
      ),
    );
  }

  bool get _isWindowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Widget _buildNetworkAdapterEntry(bool isDark) {
    final outbound = CampusNetworkEngine.outboundAdapterIp;
    return _card(
      isDark,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const NetworkAdaptersPage(),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Icon(Icons.settings_ethernet_rounded,
                    size: 20, color: context.textSecondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('网络适配器',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: context.textPrimary)),
                      const SizedBox(height: 3),
                      Text(
                        outbound == null
                            ? '查看有线/无线适配器、切换系统 DNS；双网卡时可指定出站网卡。'
                            : '出站网卡：$outbound（只影响校园网请求）',
                        style: TextStyle(
                            fontSize: 11.5, color: context.textTertiary),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded,
                    size: 20, color: context.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(bool isDark, {required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: child,
    );
  }

  String _formatTime(DateTime? time) {
    if (time == null) return '尚未检测';
    String two(int v) => v.toString().padLeft(2, '0');
    return '检测于 ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

/// 系统身份验证不可用时的回退：输入当前校园网账户密码确认身份。
class _AccountPasswordVerifyDialog extends StatefulWidget {
  const _AccountPasswordVerifyDialog({required this.reason});

  final String reason;

  @override
  State<_AccountPasswordVerifyDialog> createState() =>
      _AccountPasswordVerifyDialogState();
}

class _AccountPasswordVerifyDialogState
    extends State<_AccountPasswordVerifyDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('身份验证'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.reason,
            style: TextStyle(
              fontSize: 13,
              color: context.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '请输入当前校园网密码',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (value) => Navigator.of(context).pop(value),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('验证'),
        ),
      ],
    );
  }
}
