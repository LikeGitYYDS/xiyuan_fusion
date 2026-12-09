import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/resources/resource_client.dart';
import '../../services/resources/resource_library.dart';
import '../../services/resources/resource_models.dart';

String resourceError(Object error, String fallback) =>
    error is ResourceException ? error.message : fallback;

void resourceNotice(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class ResourceFilePage extends StatefulWidget {
  const ResourceFilePage({
    super.key,
    required this.library,
    required this.course,
    required this.file,
  });

  final ResourceLibrary library;
  final String course;
  final ResourceFile file;

  @override
  State<ResourceFilePage> createState() => _ResourceFilePageState();
}

class _ResourceFilePageState extends State<ResourceFilePage> {
  ResourceFile get _file => widget.file;
  ResourceLibrary get _library => widget.library;
  File? _saved;
  bool _reporting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLocal());
  }

  Future<void> _loadLocal() async {
    try {
      final file = await _library.local(_file);
      if (mounted) setState(() => _saved = file);
    } catch (_) {
      if (mounted) resourceNotice(context, '无法读取本地文件');
    }
  }

  Future<File?> _transfer({required bool preview}) async {
    final navigator = Navigator.of(context);
    final cancel = CancelToken();
    final progress = ValueNotifier<double?>(null);
    final label = preview ? '正在准备预览' : '正在下载';
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(label),
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (_, value, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: value, semanticsLabel: label),
                if (value != null) Text('${(value * 100).round()}%'),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: cancel.cancel, child: const Text('取消')),
          ],
        ),
      ),
    );
    unawaited(navigator.push(route));
    unawaited(route.completed.whenComplete(progress.dispose));
    try {
      return await _library.fetch(
        _file,
        widget.course,
        preview: preview,
        cancel: cancel,
        onProgress: (done, total) =>
            progress.value = total > 0 ? (done / total).clamp(0.0, 1.0) : null,
      );
    } catch (error) {
      if (mounted && !cancel.isCancelled) {
        resourceNotice(context, resourceError(error, '无法保存文件，请检查可用空间'));
      }
      return null;
    } finally {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    }
  }

  Future<void> _download() async {
    final file = await _transfer(preview: false);
    if (file == null || !mounted) return;
    setState(() => _saved = file);
    resourceNotice(context, '已下载，可在「我的记录」中离线打开');
  }

  Future<void> _preview() async {
    if (_file.extension == 'docx') {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => _WordPreview(library: _library, file: _file),
      ));
      return;
    }
    final file = await _transfer(preview: true);
    if (file == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ResourcePdfPage(path: file.path, name: _file.name),
    ));
  }

  Future<void> _report() async {
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _ResourceReportDialog(),
    );
    if (result == null || !mounted) return;
    setState(() => _reporting = true);
    try {
      await _library.client.report(_file, result.$1, result.$2);
      if (mounted) resourceNotice(context, '已提交资源反馈');
    } catch (error) {
      if (mounted) resourceNotice(context, resourceError(error, '反馈提交失败'));
    } finally {
      if (mounted) setState(() => _reporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    final canPreview = _file.extension == 'pdf' || _file.extension == 'docx';
    return Scaffold(
      appBar: AppBar(title: const Text('资源详情')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(_file.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text([
              widget.course,
              _file.kind.label,
              if (_file.size > 0) resourceSize(_file.size),
            ].join(' · ')),
            if (_file.contributor.isNotEmpty) Text('贡献者  ${_file.contributor}'),
            if (_file.createdAt.isNotEmpty)
              Text('更新于  ${_file.createdAt.split('T').first}'),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                if (canPreview)
                  FilledButton.tonalIcon(
                    onPressed: _preview,
                    icon: const Icon(Icons.visibility_outlined),
                    label: Text(_file.extension == 'docx' ? '预览文本' : '预览 PDF'),
                  ),
                if (saved == null)
                  FilledButton.icon(
                    onPressed: _download,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('下载'),
                  )
                else ...[
                  OutlinedButton.icon(
                    onPressed: () =>
                        openResourceFile(context, _file, saved.path),
                    icon: const Icon(Icons.folder_open_outlined),
                    label: const Text('打开文件'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => shareResourceFile(context, saved.path),
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('分享文件'),
                  ),
                ],
              ],
            ),
            if (!canPreview && saved == null) const Text('下载后可用手机上的文档应用打开。'),
            if (_file.uploadId > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _reporting ? null : _report,
                  icon: const Icon(Icons.flag_outlined),
                  label: Text(_reporting ? '正在提交' : '反馈此资源'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

const _filesChannel = MethodChannel('xiyuan_pocket/resource_files');

Future<void> openResourceFile(
    BuildContext context, ResourceFile file, String path) async {
  if (file.extension == 'pdf') {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ResourcePdfPage(path: path, name: file.name),
    ));
  } else {
    try {
      await _filesChannel.invokeMethod<void>('open', {'path': path});
    } on PlatformException catch (error) {
      if (context.mounted) resourceNotice(context, error.message ?? '无法打开文件');
    }
  }
}

Future<void> shareResourceFile(BuildContext context, String path) async {
  try {
    await Share.shareXFiles([XFile(path)]);
  } catch (_) {
    if (context.mounted) resourceNotice(context, '文件无法分享');
  }
}

class ResourcePdfPage extends StatefulWidget {
  const ResourcePdfPage({super.key, required this.path, required this.name});

  final String path, name;

  @override
  State<ResourcePdfPage> createState() => _ResourcePdfPageState();
}

class _ResourcePdfPageState extends State<ResourcePdfPage> {
  int _page = 0;
  int _total = 0;
  Uint8List? _image;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load(0));
  }

  Future<void> _load(int page) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _filesChannel.invokeMapMethod<String, dynamic>(
        'pdfPage',
        {'path': widget.path, 'page': page},
      );
      if (!mounted) return;
      setState(() {
        _image = data!['image'] as Uint8List;
        _total = data['pages'] as int;
        _page = page;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法预览此 PDF，可分享文件后用其他应用打开');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.name, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: '分享 PDF',
              onPressed: () => shareResourceFile(context, widget.path),
              icon: const Icon(Icons.share_outlined, semanticLabel: '分享 PDF'),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: _loading
                      ? const CircularProgressIndicator(
                          semanticsLabel: '正在渲染 PDF')
                      : _error != null
                          ? Padding(
                              padding: const EdgeInsets.all(20),
                              child: Text(_error!, textAlign: TextAlign.center),
                            )
                          : InteractiveViewer(
                              key: ValueKey(_page),
                              minScale: 1,
                              maxScale: 5,
                              child: Image.memory(_image!,
                                  semanticLabel: '第 ${_page + 1} 页'),
                            ),
                ),
              ),
              if (_total > 0)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: '上一页',
                      onPressed: !_loading && _page > 0
                          ? () => _load(_page - 1)
                          : null,
                      icon:
                          const Icon(Icons.chevron_left, semanticLabel: '上一页'),
                    ),
                    Text('${_page + 1} / $_total'),
                    IconButton(
                      tooltip: '下一页',
                      onPressed: !_loading && _page + 1 < _total
                          ? () => _load(_page + 1)
                          : null,
                      icon:
                          const Icon(Icons.chevron_right, semanticLabel: '下一页'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      );
}

class _WordPreview extends StatefulWidget {
  const _WordPreview({required this.library, required this.file});
  final ResourceLibrary library;
  final ResourceFile file;

  @override
  State<_WordPreview> createState() => _WordPreviewState();
}

class _WordPreviewState extends State<_WordPreview> {
  late Future<Map<String, dynamic>> _text =
      widget.library.client.previewText(widget.file.id);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('DOCX 文本预览')),
        body: SafeArea(
          child: FutureBuilder<Map<String, dynamic>>(
            future: _text,
            builder: (_, result) {
              if (result.connectionState != ConnectionState.done) {
                return const Center(
                    child: CircularProgressIndicator(semanticsLabel: '正在加载预览'));
              }
              if (result.hasError) {
                return Center(
                    child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(resourceError(result.error!, '无法预览，返回后可下载文件。')),
                      TextButton(
                        onPressed: () => setState(() {
                          _text =
                              widget.library.client.previewText(widget.file.id);
                        }),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ));
              }
              final data = result.data!;
              final text = resourceString(data['text']);
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (data['truncated'] == true)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('这里显示部分文本，下载后可查看全文。'),
                    ),
                  SelectableText(text.isEmpty ? '此文档没有可预览的文本。' : text),
                ],
              );
            },
          ),
        ),
      );
}

class _ResourceReportDialog extends StatefulWidget {
  const _ResourceReportDialog();
  @override
  State<_ResourceReportDialog> createState() => _ResourceReportDialogState();
}

class _ResourceReportDialogState extends State<_ResourceReportDialog> {
  static const _reasons = {
    'broken': '文件损坏',
    'mismatch': '内容不符',
    'duplicate': '内容重复',
    'copyright': '版权问题',
    'other': '其他问题',
  };

  final _detail = TextEditingController();
  String _reason = 'broken';

  @override
  void dispose() {
    _detail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('反馈资源'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField(
                value: _reason,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '反馈原因'),
                items: [
                  for (final entry in _reasons.entries)
                    DropdownMenuItem(
                        value: entry.key, child: Text(entry.value)),
                ],
                onChanged: (reason) => setState(() => _reason = reason!),
              ),
              TextField(
                controller: _detail,
                maxLines: 2,
                maxLength: 200,
                decoration: const InputDecoration(labelText: '补充说明（选填）'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, (_reason, _detail.text.trim())),
            child: const Text('提交反馈'),
          ),
        ],
      );
}
