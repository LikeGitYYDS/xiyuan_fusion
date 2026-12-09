import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../services/academic_session.dart';
import '../../services/campus/campus_wallet.dart';
import '../../services/campus_network/campus_webvpn.dart';

class CampusWalletPage extends StatefulWidget {
  const CampusWalletPage({super.key, this.showElectricity = false});

  final bool showElectricity;

  @override
  State<CampusWalletPage> createState() => _CampusWalletPageState();
}

class _CampusWalletPageState extends State<CampusWalletPage> {
  final _wallet = CampusWallet();

  @override
  void dispose() {
    _wallet.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        initialIndex: widget.showElectricity ? 1 : 0,
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('一卡通与电费'),
            bottom: const TabBar(
              tabs: [Tab(text: '消费明细'), Tab(text: '宿舍电费')],
            ),
          ),
          body: TabBarView(
            children: [
              _TurnoverTab(wallet: _wallet),
              _DormTab(wallet: _wallet)
            ],
          ),
        ),
      );
}

class _TurnoverTab extends StatefulWidget {
  const _TurnoverTab({required this.wallet});

  final CampusWallet wallet;

  @override
  State<_TurnoverTab> createState() => _TurnoverTabState();
}

class _TurnoverTabState extends State<_TurnoverTab>
    with AutomaticKeepAliveClientMixin {
  final _academic = AcademicSession();
  List<CardTransaction> _rows = [];
  int _page = 0;
  int _lastPage = 0;
  bool? _income;
  bool _loading = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load(refresh: true);
  }

  Future<void> _load({required bool refresh}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.wallet.transactions(refresh ? 1 : _page + 1);
      if (!mounted || !_academic.isCurrent) return;
      setState(() {
        _rows = refresh ? result.items : [..._rows, ...result.items];
        _page = result.page;
        _lastPage = result.lastPage;
      });
    } on StateError catch (error) {
      if (mounted && _academic.isCurrent) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted && _academic.isCurrent) {
        setState(() => _error = '查询失败，请检查网络后重试。');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final rows = _academic.isCurrent ? _rows : const <CardTransaction>[];
    final shown =
        rows.where((row) => _income == null || row.income == _income).toList();
    final income =
        rows.where((row) => row.income).fold(0, (int a, b) => a + b.cents);
    final expense =
        rows.where((row) => !row.income).fold(0, (int a, b) => a + b.cents);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _loading ? null : () => _load(refresh: true),
                icon: const Icon(Icons.refresh),
                label: const Text('刷新'),
              ),
              TextButton(
                onPressed: () => _recharge(context, widget.wallet),
                child: const Text('官方充值'),
              ),
            ],
          ),
        ),
        if (_loading) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            itemCount: shown.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        '已加载 ${rows.length} 笔 · 支出 ${_yuan(expense)} · 收入 ${_yuan(income)}'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final (value, title) in [
                          (null, '全部'),
                          (false, '消费'),
                          (true, '收入'),
                        ])
                          ChoiceChip(
                            label: Text(title),
                            selected: _income == value,
                            onSelected: (_) => setState(() => _income = value),
                          ),
                      ],
                    ),
                  ],
                );
              }
              if (index > shown.length) {
                return Column(
                  children: [
                    if (_error != null) Text(_error!),
                    if (!_loading && _error == null && shown.isEmpty)
                      const Text('暂无符合条件的记录'),
                    if (_page < _lastPage)
                      TextButton(
                        onPressed:
                            _loading ? null : () => _load(refresh: false),
                        child: const Text('加载更多'),
                      ),
                  ],
                );
              }
              final row = shown[index - 1];
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                    row.label.isEmpty ? (row.income ? '收入' : '消费') : row.label),
                subtitle: Text([row.time, row.place]
                    .where((text) => text.isNotEmpty)
                    .join(' · ')),
                trailing: Text('${row.income ? '+' : '−'}${_yuan(row.cents)}'),
              );
            },
          ),
        ),
      ],
    );
  }

  static String _yuan(int cents) => '¥ ${(cents / 100).toStringAsFixed(2)}';
}

class _DormTab extends StatefulWidget {
  const _DormTab({required this.wallet});

  final CampusWallet wallet;

  @override
  State<_DormTab> createState() => _DormTabState();
}

class _DormTabState extends State<_DormTab> with AutomaticKeepAliveClientMixin {
  final _academic = AcademicSession();
  DormRoom? _room;
  DormElectricity? _info;
  bool _loading = false;
  bool _kwh = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadBinding();
  }

  Future<void> _loadBinding() async {
    try {
      final room = await DormRoom.load();
      if (!mounted || !_academic.isCurrent || room == null || _room != null) {
        return;
      }
      final cached = await CampusWallet.loadElectricityCache(room);
      if (!mounted || !_academic.isCurrent || _room != null) return;
      setState(() {
        _room = room;
        _info = cached?.info;
      });
      await _query();
    } catch (_) {
      if (mounted) setState(() => _error = '读取宿舍绑定失败');
    }
  }

  Future<void> _query() async {
    final room = _room;
    if (_loading || room == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await widget.wallet.electricity(room);
      if (mounted && _academic.isCurrent) setState(() => _info = info);
    } on StateError catch (error) {
      if (mounted && _academic.isCurrent) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted && _academic.isCurrent) {
        setState(() => _error = '查询失败，请检查网络及楼栋、房号。');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _bind() async {
    final form = GlobalKey<FormState>();
    var building = _room?.building ?? CampusWallet.buildings.first;
    var number = _room?.number ?? '';
    final room = await showDialog<DormRoom>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('绑定宿舍'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<DormBuilding>(
                decoration: const InputDecoration(labelText: '楼栋'),
                value: building,
                isExpanded: true,
                items: [
                  for (final item in CampusWallet.buildings)
                    DropdownMenuItem(value: item, child: Text(item.name)),
                ],
                onChanged: (value) => building = value ?? building,
              ),
              TextFormField(
                initialValue: number,
                decoration: const InputDecoration(labelText: '房号'),
                validator: (input) =>
                    DormRoom.isValidNumber(input?.trim() ?? '')
                        ? null
                        : '请输入有效房号',
                onChanged: (value) => number = value.trim(),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (form.currentState?.validate() == true) {
                Navigator.pop(dialogContext, DormRoom(building, number));
              }
            },
            child: const Text('绑定'),
          ),
        ],
      ),
    );
    if (room == null || !mounted || !_academic.isCurrent) return;
    setState(() => _loading = true);
    try {
      await room.save();
      final cached = await CampusWallet.loadElectricityCache(room);
      if (!mounted || !_academic.isCurrent) return;
      setState(() {
        _room = room;
        _info = cached?.info;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '保存宿舍绑定失败');
      return;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    await _query();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final room = _academic.isCurrent ? _room : null;
    final info = room == null ? null : _info;
    final amount = _kwh ? info?.kwh : info?.yuan;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(room == null
            ? '绑定宿舍后可查询电费'
            : '${room.building.name} · ${room.number}'),
        const SizedBox(height: 12),
        if (_loading) const LinearProgressIndicator(),
        if (room != null) ...[
          Text(
            amount == null
                ? '暂无余额'
                : '${amount.toStringAsFixed(2)} ${_kwh ? '度' : '元'}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (info?.yuan != null && info?.kwh != null)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('显示剩余电量'),
              value: _kwh,
              onChanged: (value) => setState(() => _kwh = value),
            ),
        ],
        if (_error != null) Text(_error!),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _loading ? null : _bind,
              child: Text(room == null ? '绑定宿舍' : '更改宿舍'),
            ),
            if (room != null)
              TextButton(
                  onPressed: _loading ? null : _query,
                  child: const Text('刷新电费')),
            if (room != null)
              TextButton(
                onPressed: () => _recharge(context, widget.wallet, room: room),
                child: const Text('官方充值'),
              ),
          ],
        ),
      ],
    );
  }
}

Future<void> _recharge(BuildContext context, CampusWallet wallet,
    {DormRoom? room}) async {
  if (!Platform.isAndroid) {
    if (room == null) await _openBrowser(context, CampusWallet.cardRecharge);
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => _RechargePage(wallet: wallet, room: room),
  ));
}

Future<void> _openBrowser(BuildContext context, Uri uri) async {
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } catch (_) {
    // Devices without an enabled browser still show feedback below.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('无法打开浏览器')));
  }
}

class _RechargePage extends StatefulWidget {
  const _RechargePage({required this.wallet, this.room});

  final CampusWallet wallet;
  final DormRoom? room;

  @override
  State<_RechargePage> createState() => _RechargePageState();
}

class _RechargePageState extends State<_RechargePage> {
  static int _nextOwner = 0;
  final _cookieOwner = ++_nextOwner;
  late final WebViewController _controller;
  final _account = AcademicSession();
  bool _loading = true;
  bool _warming = false;
  bool _handoff = false;
  Timer? _loadingTimeout;
  Uri? _page;
  WalletRecharge? _plan;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    CampusWebVpnService.sessionRevision.addListener(_onVpnChanged);
    _configure();
  }

  @override
  void dispose() {
    _loadingTimeout?.cancel();
    CampusWebVpnService.sessionRevision.removeListener(_onVpnChanged);
    unawaited(_releaseCookie());
    super.dispose();
  }

  Future<void> _releaseCookie() =>
      CampusWebVpnService.releaseWalletWebView(_cookieOwner);

  void _onVpnChanged() {
    if (_plan?.gateway == null) return;
    unawaited(_releaseCookie());
    _fail('WebVPN 会话已变更，请重新连接充值');
  }

  Future<void> _configure() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) async {
          final uri = Uri.tryParse(request.url);
          if (!_account.isCurrent || uri == null) {
            return NavigationDecision.prevent;
          }
          if (CampusWallet.isRechargePaymentApp(uri)) {
            final source = _page;
            if (request.isMainFrame &&
                !_warming &&
                source != null &&
                _allowPage(source) &&
                !_handoff) {
              _handoff = true;
              try {
                if (!await launchUrl(uri,
                    mode: LaunchMode.externalApplication)) {
                  _fail('未能打开支付应用，请确认微信或支付宝已安装。');
                }
              } catch (_) {
                _fail('未能打开支付应用，请确认微信或支付宝已安装。');
              } finally {
                _handoff = false;
              }
            }
            return NavigationDecision.prevent;
          }
          if (request.isMainFrame &&
              ((uri.host == 'wxcas.cwxu.edu.cn' &&
                      uri.path.toLowerCase().contains('/login')) ||
                  (uri.host == 'webvpn.cwxu.edu.cn' && uri.path == '/login'))) {
            _fail('充值页重新要求统一认证，自动登录未完成。');
            return NavigationDecision.prevent;
          }
          final gateway = _plan?.gateway;
          if (gateway != null &&
              request.isMainFrame &&
              CampusWallet.isWalletPage(uri)) {
            await _controller.loadRequest(gateway.wrap(uri));
            return NavigationDecision.prevent;
          }
          if (_allowPage(uri)) {
            return NavigationDecision.navigate;
          }
          if (request.isMainFrame) _fail('充值页面跳转到未识别的地址。');
          return NavigationDecision.prevent;
        },
        onPageStarted: (location) {
          if (mounted && _account.isCurrent) {
            _page = Uri.tryParse(location);
            setState(() {
              _loading = true;
              _error = null;
            });
          }
        },
        onPageFinished: (location) async {
          if (!mounted || !_account.isCurrent || _error != null) return;
          if (_warming) {
            final page = Uri.tryParse(location);
            if (page == null) return;
            final plan = _plan;
            final target = plan?.destination;
            if (target == null) return;
            final gateway = plan?.gateway;
            final original = gateway == null ? page : gateway.unwrap(page);
            if (original == null) return;
            final landed = CampusWallet.canOpenRechargePage(original) &&
                original.origin == target.origin &&
                original.path == target.path;
            if (!landed && !CampusWallet.isRechargeTransit(original)) return;
            if (await _controller.currentUrl() != location ||
                !mounted ||
                !_account.isCurrent ||
                !_warming) return;
            _warming = false;
            if (!landed) {
              try {
                await _controller.loadRequest(gateway?.wrap(target) ?? target);
              } catch (_) {
                _fail('无法加载充值页面，请重试。');
              }
              return;
            }
          }
          _loadingTimeout?.cancel();
          if (mounted) setState(() => _loading = false);
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame != false) {
            _fail('页面加载失败，请检查网络。');
          }
        },
      ));
      await _start();
    } catch (_) {
      _fail('无法打开校方页面。');
    }
  }

  bool _allowPage(Uri uri) {
    final gateway = _plan?.gateway;
    if (gateway == null) return CampusWallet.canOpenRechargePage(uri);
    if (uri.host == gateway.prefix.host) return gateway.unwrap(uri) != null;
    return uri.scheme == 'https' && CampusWallet.canOpenRechargePage(uri);
  }

  Future<void> _start({bool retry = false}) async {
    if (!mounted) return;
    final room = widget.room;
    setState(() {
      _loading = true;
      _error = null;
      _warming = room == null;
    });
    _page = null;
    try {
      await _releaseCookie();
      final plan = await _account.run(() => room == null
          ? widget.wallet.prepareCardRecharge(refresh: retry)
          : widget.wallet.prepareElectricityRecharge(room, refresh: retry));
      if (!mounted) return;
      _plan = plan;
      final gateway = plan.gateway;
      if (gateway != null) {
        await _account.run(() => CampusWebVpnService.bindWalletWebView(
            _cookieOwner, gateway.cookie));
      }
      if (!mounted) return;
      _loadingTimeout?.cancel();
      _loadingTimeout =
          Timer(const Duration(seconds: 30), () => _fail('充值页面加载超时，请检查网络后重试。'));
      await _controller
          .loadRequest(gateway?.wrap(plan.initial) ?? plan.initial);
    } on StateError catch (error) {
      _fail(error.message);
    } catch (_) {
      _fail('充值登录失败，请检查网络与教务登录状态后重试。');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    _loadingTimeout?.cancel();
    setState(() {
      _warming = false;
      _loading = false;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.room == null ? '一卡通充值' : '电费充值')),
        body: SafeArea(
          child: Column(
            children: [
              if (_loading) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.all(12), child: Text(_error!)),
              Expanded(child: WebViewWidget(controller: _controller)),
              if (_error != null)
                TextButton(
                  onPressed: () => _start(retry: true),
                  child: const Text('重新登录充值'),
                ),
              if (widget.room == null && _plan?.gateway == null)
                TextButton(
                  onPressed: () =>
                      _openBrowser(context, CampusWallet.cardRecharge),
                  child: const Text('在外部浏览器打开'),
                ),
            ],
          ),
        ),
      );
}
