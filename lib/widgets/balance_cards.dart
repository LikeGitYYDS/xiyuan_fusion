import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/user_config_provider.dart';
import '../services/academic_session.dart';
import '../services/api_service.dart';
import '../services/campus/campus_wallet.dart';
import '../services/campus/campus_access_route.dart';
import '../services/info_widget_sync.dart';
import '../services/storage_service.dart';
import '../services/tool_navigator.dart';
import '../theme/app_theme.dart';

class BalanceCardsSection extends ConsumerWidget {
  const BalanceCardsSection({super.key});

  @visibleForTesting
  static Future<Map<String, dynamic>> Function()? debugFetchCard;

  @visibleForTesting
  static Future<DormElectricity> Function(DormRoom)? debugFetchElectricity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final username = ref.watch(
      userConfigProvider.select((config) => config.username.trim()),
    );
    if (username.isNotEmpty) {
      return _AccountBalanceCards(key: ValueKey(username));
    }
    final android = defaultTargetPlatform == TargetPlatform.android;
    return _BalanceRow(
      cardHint: '登录后查看',
      electricHint: android ? '登录后填写宿舍号' : '待接入',
      onCard:
          android ? () => ToolNavigator.open(context, 'campus_wallet') : null,
      onElectricity: android
          ? () =>
              ToolNavigator.open(context, 'campus_wallet', query: 'electricity')
          : null,
    );
  }
}

class _AccountBalanceCards extends StatefulWidget {
  const _AccountBalanceCards({required super.key});

  @override
  State<_AccountBalanceCards> createState() => _AccountBalanceCardsState();
}

class _AccountBalanceCardsState extends State<_AccountBalanceCards> {
  static const _ttl = Duration(minutes: 30);
  final _session = AcademicSession();
  final _wallet = CampusWallet();
  Future<void> _pending = Future.value();
  double? _card;
  double? _electricity;
  DormRoom? _room;
  bool _refreshing = false;
  bool _cardFailed = false;
  bool _electricFailed = false;
  int _roomRevision = 0;

  bool get _current => mounted && _session.isCurrent;
  bool get _android => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    if (_android) DormRoom.current.addListener(_onRoomChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    DormRoom.current.removeListener(_onRoomChanged);
    _wallet.close();
    super.dispose();
  }

  Future<void> _load({bool refreshStale = true}) async {
    final revision = _roomRevision;
    try {
      final cachedCard = await StorageService.loadCardBalanceCache();
      if (!_current) return;
      setState(() => _card = cachedCard?.balance);
      final room = _android ? await DormRoom.load() : null;
      if (!_current) return;
      var electricityStale = false;
      if (_roomRevision == revision) {
        electricityStale = await _loadRoom(room, revision);
      }
      if (_current && refreshStale) {
        final cardStale = cachedCard == null ||
            DateTime.now().difference(cachedCard.savedAt) >= _ttl;
        if (cardStale || electricityStale) {
          await _refresh(card: cardStale, room: electricityStale ? room : null);
        }
      }
    } catch (_) {
      if (_current) setState(() => _cardFailed = true);
    }
  }

  Future<bool> _loadRoom(DormRoom? room, int revision) async {
    if (!_current || revision != _roomRevision) return false;
    if (_room != room) {
      setState(() {
        _room = room;
        _electricity = null;
        _electricFailed = false;
      });
    }
    if (room == null) return false;
    final cached = await CampusWallet.loadElectricityCache(room);
    if (!_current || revision != _roomRevision) return false;
    if (cached != null) setState(() => _electricity = cached.info.yuan);
    return cached == null || DateTime.now().difference(cached.savedAt) >= _ttl;
  }

  void _onRoomChanged() {
    final revision = ++_roomRevision;
    if (!mounted) return;
    if (!_session.isCurrent) {
      setState(() {
        _room = null;
        _electricity = null;
        _card = null;
      });
      return;
    }
    unawaited(_refreshRoom(DormRoom.current.value, revision));
  }

  Future<void> _refreshRoom(DormRoom? room, int revision) async {
    try {
      if (await _loadRoom(room, revision)) {
        await _refresh(card: false, room: room);
      }
    } catch (_) {
      if (_current && revision == _roomRevision) {
        setState(() => _electricFailed = true);
      }
    }
  }

  Future<void> _refresh({required bool card, required DormRoom? room}) {
    final task = _pending.then((_) async {
      if (!_current || (!card && room != _room)) return;
      setState(() {
        _refreshing = true;
        if (card) _cardFailed = false;
        if (room == _room) _electricFailed = false;
      });
      try {
        if (card) await _refreshCard();
        if (_current && room != null && room == _room) {
          await _refreshElectricity(room);
        }
      } finally {
        if (_current) setState(() => _refreshing = false);
      }
    });
    _pending = task;
    return task;
  }

  Future<void> _refreshCard() async {
    try {
      final mock = BalanceCardsSection.debugFetchCard;
      final route = mock == null && _android
          ? await CampusAccess.choose(CampusServiceTarget.wallet)
          : CampusAccessRoute.direct;
      final Object? value;
      if (route == CampusAccessRoute.webVpn) {
        value = await _session.run(_wallet.balanceViaWebVpn);
      } else {
        final response = await CampusWallet.serializeAuth(() =>
            _session.run(mock ?? () => ApiService.fetchCardBalance()));
        value = (response['data'] as Map?)?['balance'];
      }
      if (!_current) return;
      final balance = value is num ? value.toDouble() : null;
      if (balance == null) throw StateError('暂无一卡通数据');
      await _session.run(() => StorageService.saveCardBalanceCache(balance));
      if (!_current) return;
      setState(() => _card = balance);
      await InfoWidgetSync.card();
    } catch (_) {
      if (_current) setState(() => _cardFailed = true);
    }
  }

  Future<void> _refreshElectricity(DormRoom room) async {
    try {
      final fetch = BalanceCardsSection.debugFetchElectricity;
      final info =
          await _session.run(() => (fetch ?? _wallet.electricity)(room));
      if (_current && room == _room) setState(() => _electricity = info.yuan);
    } catch (_) {
      if (_current && room == _room) setState(() => _electricFailed = true);
    }
  }

  Future<void> _open({required bool electricity}) async {
    await ToolNavigator.open(context, 'campus_wallet',
        query: electricity ? 'electricity' : null);
    if (_current) await _load(refreshStale: false);
  }

  @override
  Widget build(BuildContext context) {
    final cardHint = _cardFailed
        ? (_card == null ? '余额刷新失败' : '刷新失败，显示的是上次数据')
        : _refreshing && _card == null
            ? '获取中…'
            : _android
                ? '点击查看明细与充值'
                : '点击刷新';
    final electricHint = switch (_room) {
      final room? when _electricFailed && _electricity != null =>
        '${room.label} · 上次余额',
      final room? when _electricFailed => '${room.label} · 查询失败',
      final room? => room.label,
      null => _android ? '填写宿舍号' : '待接入',
    };
    return _BalanceRow(
      card: _card,
      electricity: _electricity,
      cardHint: cardHint,
      electricHint: electricHint,
      refreshing: _refreshing,
      onRefresh: () => _refresh(card: true, room: _room),
      onCard: _android ? () => _open(electricity: false) : null,
      onElectricity: _android ? () => _open(electricity: true) : null,
    );
  }
}

class _BalanceRow extends StatelessWidget {
  const _BalanceRow({
    this.card,
    this.electricity,
    required this.cardHint,
    required this.electricHint,
    this.refreshing = false,
    this.onCard,
    this.onRefresh,
    this.onElectricity,
  });

  final double? card;
  final double? electricity;
  final String cardHint;
  final String electricHint;
  final bool refreshing;
  final VoidCallback? onCard;
  final VoidCallback? onRefresh;
  final VoidCallback? onElectricity;

  String _amount(double? balance) =>
      balance == null ? '¥ --' : '¥ ${balance.toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: _BalanceCard(
            isDark: dark,
            icon: Icons.credit_card_rounded,
            label: '一卡通余额',
            color: const Color(0xFF3B82F6),
            value: _amount(card),
            hint: cardHint,
            onTap: onCard ?? (!refreshing ? onRefresh : null),
            refresh: onRefresh == null
                ? null
                : IconButton(
                    tooltip: '刷新一卡通与电费余额',
                    onPressed: refreshing ? null : onRefresh,
                    icon: refreshing
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh, size: 17),
                  ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _BalanceCard(
            isDark: dark,
            icon: Icons.bolt_rounded,
            label: '电费余额',
            color: const Color(0xFFF59E0B),
            value: _amount(electricity),
            hint: electricHint,
            onTap: onElectricity,
          ),
        ),
      ],
    );
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.isDark,
    required this.icon,
    required this.label,
    required this.color,
    this.value = '¥ --',
    this.hint = '待接入',
    this.onTap,
    this.refresh,
  });

  final bool isDark;
  final IconData icon;
  final String label;
  final Color color;
  final String value;
  final String hint;
  final VoidCallback? onTap;
  final Widget? refresh;

  @override
  Widget build(BuildContext context) {
    final Widget content = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: context.borderColor),
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: AppTheme.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 17, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color:
                        isDark ? Colors.grey.shade300 : const Color(0xFF6B7280),
                  ),
                ),
              ),
              if (refresh != null) const SizedBox(width: 33),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: context.textPrimary,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hint,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: content,
        ),
        if (refresh != null) Positioned(top: 3, right: 3, child: refresh!),
      ],
    );
  }
}
