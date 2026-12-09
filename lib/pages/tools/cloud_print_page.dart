import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/campus/campus_access_route.dart';
import '../../services/campus_network/campus_webvpn.dart';

import '../../services/campus/cloud_print.dart';
import '../../services/storage_service.dart';

enum _Section {
  upload('上传'),
  jobs('打印任务'),
  scans('扫描件'),
  records('使用记录');

  const _Section(this.label);
  final String label;
}

enum _ConnectionMode {
  automatic('自动选择'),
  direct('校园网直连'),
  webVpn('校外 WebVPN');

  const _ConnectionMode(this.label);
  final String label;
}

class CloudPrintPage extends StatefulWidget {
  const CloudPrintPage({required this.openWebsite, super.key});

  final Future<void> Function(BuildContext context,
      {required bool scans, required bool vpn}) openWebsite;

  @override
  State<CloudPrintPage> createState() => _CloudPrintPageState();
}

class _CloudPrintPageState extends State<CloudPrintPage> {
  final _client = CloudPrint();
  final _downloads = <String, String>{};
  _Section _section = _Section.jobs;
  _ConnectionMode _mode = _ConnectionMode.automatic;
  bool? _usingVpn;
  bool _ready = false;
  bool _busy = false;
  bool _color = false;
  int _paper = -1;
  int _duplex = 1;
  int _copies = 1;
  int _recordType = 1;
  int _page = 1;
  int _total = 0;
  List<Map<String, dynamic>> _rows = [];
  String? _error;
  PlatformFile? _file;

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? '操作未完成');
    } catch (_) {
      if (mounted) setState(() => _error = '操作未完成，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<({String user, String password})?> _credentials() async {
    final config = await StorageService.loadUserConfig();
    if (!mounted) return null;
    if (config.username.isNotEmpty && config.password.isNotEmpty) {
      return (user: config.username, password: config.password);
    }
    return showDialog<({String user, String password})>(
      context: context,
      builder: (dialog) => _CredentialsDialog(username: config.username),
    );
  }

  Future<void> _connect() => _run(() async {
        final vpn = await _selectVpn(refresh: true);
        if (!mounted) return;
        setState(() {
          _ready = false;
          _usingVpn = vpn;
          _rows = [];
          _downloads.clear();
        });
        if (vpn) {
          final config = await StorageService.loadUserConfig();
          if (!mounted) return;
          await CampusWebVpnService.ensureForAccount(
              config.username.trim(), config.password);
        }
        final credentials = vpn ? null : await _credentials();
        if (!mounted || (!vpn && credentials == null)) return;
        await _client.connect(
          vpn: vpn,
          username: credentials?.user,
          password: credentials?.password,
        );
        if (!mounted) return;
        setState(() => _ready = true);
        await _load();
      });

  Future<bool> _selectVpn({bool refresh = false}) async => switch (_mode) {
        _ConnectionMode.direct => false,
        _ConnectionMode.webVpn => true,
        _ConnectionMode.automatic => await CampusAccess.choose(
                CampusServiceTarget.printing,
                refresh: refresh) ==
            CampusAccessRoute.webVpn,
      };

  Future<void> _load({int page = 1}) async {
    if (!_ready || _section == _Section.upload) return;
    final today = DateTime.now();
    String date(DateTime day) =>
        '${day.year}${day.month.toString().padLeft(2, '0')}${day.day.toString().padLeft(2, '0')}';
    final data = await _client.request(_section.name, {
      if (_section == _Section.records) ...{
        'begin': date(DateTime(today.year, today.month, today.day - 30)),
        'end': date(today),
        'type': _recordType,
        'page': page,
      },
    });
    if (!mounted) return;
    final rows = data['result'];
    if (rows != null && rows is! List) throw StateError('列表格式无法识别');
    setState(() {
      _rows = [
        for (final row in (rows as List? ?? const []))
          if (row is Map) Map<String, dynamic>.from(row),
      ];
      _page = page;
      _total = int.tryParse('${data['dwTotalPage']}') ?? 0;
    });
  }

  Future<void> _choose() => _run(() async {
        final picked = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const [
            'pdf',
            'doc',
            'docx',
            'xls',
            'xlsx',
            'ppt',
            'pptx',
            'txt',
            'png',
            'jpg',
            'jpeg',
            'bmp',
          ],
        );
        if (!mounted || picked == null) return;
        final file = picked.files.single;
        if (file.path == null ||
            file.size == 0 ||
            file.size > 25 * 1024 * 1024) {
          throw StateError('请选择不超过 25 MB 的非空文件');
        }
        setState(() => _file = file);
      });

  Future<void> _upload() => _run(() async {
        final file = _file;
        if (file == null) return;
        await _client.request('upload', {
          'name': file.name,
          'path': file.path,
          'copies': _copies,
          'color': _color,
          'paper': _paper,
          'duplex': _duplex,
        });
        if (!mounted) return;
        setState(() {
          _file = null;
          _section = _Section.jobs;
          _rows = [];
        });
        _notify('已提交，可在打印任务中查看');
        await _load();
      });

  Future<void> _scan(Map<String, dynamic> row, String action) => _run(() async {
        final id = '${row['dwJobId'] ?? ''}';
        if (id.isEmpty) throw StateError('扫描编号缺失');
        await _client.request('validate');
        final path = _downloads[id] ??= await _client.download(
          id,
          '${row['szDisplayName'] ?? '扫描件'}',
        );
        if (!mounted) return;
        final ok = await CloudPrint.channel.invokeMethod<bool>(action, path);
        if (action == 'saveScan' && ok == true) _notify('已保存扫描件');
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('图书馆云打印'),
          actions: [
            PopupMenuButton<bool>(
              enabled: !_busy,
              onSelected: (scans) => _run(() async {
                final vpn = await _selectVpn();
                if (context.mounted) {
                  await widget.openWebsite(context, scans: scans, vpn: vpn);
                }
              }),
              itemBuilder: (_) => const [
                PopupMenuItem(value: false, child: Text('打开打印网页')),
                PopupMenuItem(value: true, child: Text('打开扫描网页')),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<_ConnectionMode>(
                    value: _mode,
                    items: [
                      for (final mode in _ConnectionMode.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                              _mode = value!;
                              _usingVpn = null;
                              _ready = false;
                              _error = null;
                              _rows = [];
                              _downloads.clear();
                            }),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : _connect,
                    child: Text(_ready ? '重新连接' : '连接云打印'),
                  ),
                ],
              ),
              if (_mode == _ConnectionMode.automatic && _usingVpn != null)
                Text(_usingVpn! ? '当前经 WebVPN 访问' : '当前经校园网直连'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final section in _Section.values)
                    ChoiceChip(
                      label: Text(section.label),
                      selected: _section == section,
                      onSelected: _busy
                          ? null
                          : (_) {
                              if (section == _section) return;
                              setState(() {
                                _section = section;
                                _rows = [];
                              });
                              _run(_load);
                            },
                    ),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              if (_ready && _section == _Section.upload) ..._uploadControls(),
              if (_ready && _section != _Section.upload) ..._listControls(),
            ],
          ),
        ),
      );

  List<Widget> _uploadControls() => [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_file?.name ?? '选择要打印的文件'),
          subtitle: const Text('单个文件最多 25 MB'),
          trailing: const Icon(Icons.attach_file),
          onTap: _busy ? null : _choose,
        ),
        Wrap(
          spacing: 16,
          children: [
            _options('纸张', _paper, const [(-1, '自动'), (9, 'A4'), (8, 'A3')],
                (value) => setState(() => _paper = value)),
            _options(
                '单双面',
                _duplex,
                const [(1, '单面'), (2, '双面短边'), (3, '双面长边')],
                (value) => setState(() => _duplex = value)),
            _options('份数', _copies, [for (int i = 1; i <= 20; i++) (i, '$i 份')],
                (value) => setState(() => _copies = value)),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('彩色打印'),
          value: _color,
          onChanged: _busy ? null : (value) => setState(() => _color = value),
        ),
        FilledButton.icon(
          onPressed: _busy || _file == null ? null : _upload,
          icon: const Icon(Icons.upload_file),
          label: const Text('提交打印任务'),
        ),
      ];

  Widget _options(String label, int value, List<(int, String)> choices,
          ValueChanged<int> write) =>
      DropdownButton<int>(
        value: value,
        selectedItemBuilder: (_) => [
          for (final choice in choices)
            Center(child: Text('$label · ${choice.$2}')),
        ],
        items: [
          for (final choice in choices)
            DropdownMenuItem(value: choice.$1, child: Text(choice.$2)),
        ],
        onChanged: _busy
            ? null
            : (value) {
                if (value != null) write(value);
              },
      );

  List<Widget> _listControls() => [
        Row(
          children: [
            if (_section == _Section.records)
              Expanded(
                child: _options('近 30 天', _recordType,
                    const [(1, '打印'), (4, '扫描'), (2, '复印')], (value) {
                  setState(() {
                    _recordType = value;
                    _rows = [];
                  });
                  _run(_load);
                }),
              )
            else
              const Spacer(),
            IconButton(
              onPressed: _busy ? null : () => _run(() => _load(page: _page)),
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (!_busy && _rows.isEmpty && _error == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('暂无记录'),
          ),
        for (final row in _rows) _item(row),
        if (_section == _Section.records && _total > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: '上一页',
                onPressed: _busy || _page <= 1
                    ? null
                    : () => _run(() => _load(page: _page - 1)),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('$_page / $_total'),
              IconButton(
                tooltip: '下一页',
                onPressed: _busy || _page >= _total
                    ? null
                    : () => _run(() => _load(page: _page + 1)),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
      ];

  Widget _item(Map<String, dynamic> row) {
    if (_section == _Section.scans) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('${row['szDisplayName'] ?? '扫描件'}'),
        subtitle:
            Text('${row['dwSubmitDate'] ?? ''} ${row['dwSubmitTime'] ?? ''}'),
        onTap: _busy ? null : () => _scan(row, 'viewScan'),
        trailing: IconButton(
          icon: const Icon(Icons.download_outlined),
          tooltip: '下载扫描件',
          onPressed: _busy ? null : () => _scan(row, 'saveScan'),
        ),
      );
    }
    final jobs = _section == _Section.jobs;
    final date = row[jobs ? 'dwCreateDate' : 'dwDate'] ?? '';
    final time = row[jobs ? 'dwCreateTime' : 'dwTime'] ?? '';
    final status = switch ('${row['dwStatus']}') {
      '0' => '等待释放',
      '1' => '处理中',
      _ => '',
    };
    final fee = int.tryParse('${row['dwUsedCardMoney']}');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(jobs ? '${row['szJobName'] ?? '打印任务'}' : '$date $time'),
      subtitle: Text(jobs
          ? [date, time, status].where((text) => '$text'.isNotEmpty).join(' · ')
          : '${row['dwPageNo'] ?? '—'} 页'
              '${fee == null ? '' : ' · ¥${(fee / 100).toStringAsFixed(2)}'}'),
    );
  }
}

class _CredentialsDialog extends StatefulWidget {
  const _CredentialsDialog({required this.username});

  final String username;

  @override
  State<_CredentialsDialog> createState() => _CredentialsDialogState();
}

class _CredentialsDialogState extends State<_CredentialsDialog> {
  late final _user = TextEditingController(text: widget.username);
  final _password = TextEditingController();
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('统一身份认证'),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _user,
                decoration: const InputDecoration(labelText: '账号'),
                validator: (value) => value!.trim().isEmpty ? '请输入账号' : null,
              ),
              TextFormField(
                controller: _password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: '密码'),
                validator: (value) => value!.isEmpty ? '请输入密码' : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (_form.currentState!.validate()) {
                Navigator.pop(context,
                    (user: _user.text.trim(), password: _password.text));
              }
            },
            child: const Text('连接'),
          ),
        ],
      );
}
