import 'package:flutter/material.dart';

import '../../services/resources/resource_library.dart';
import '../../services/resources/resource_models.dart';
import 'resource_file_page.dart';

enum ResourceRecordTab { downloads, uploads }

class ResourceRecordsPage extends StatelessWidget {
  const ResourceRecordsPage(
      {super.key, required this.library, required this.initialTab});

  final ResourceLibrary library;
  final ResourceRecordTab initialTab;

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: ResourceRecordTab.values.length,
        initialIndex: initialTab.index,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('我的资源记录'),
            bottom: const TabBar(tabs: [Tab(text: '我的下载'), Tab(text: '我的上传')]),
          ),
          body: SafeArea(
            child: TabBarView(children: [
              _DownloadRecords(library: library),
              _UploadRecords(library: library),
            ]),
          ),
        ),
      );
}

class _DownloadRecords extends StatefulWidget {
  const _DownloadRecords({required this.library});
  final ResourceLibrary library;

  @override
  State<_DownloadRecords> createState() => _DownloadRecordsState();
}

class _DownloadRecordsState extends State<_DownloadRecords> {
  late Future<List<ResourceDownload>> _downloads = widget.library.downloads();

  Future<void> _refresh() async {
    setState(() => _downloads = widget.library.downloads());
    await _downloads.then<void>((_) {}, onError: (Object _) {});
  }

  Future<void> _remove(ResourceDownload item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本机下载'),
        content: Text(item.file.name),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.library.remove(item);
      if (mounted) await _refresh();
    } catch (_) {
      if (mounted) resourceNotice(context, '文件删除失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ResourceDownload>>(
        future: _downloads,
        builder: (_, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
                child: CircularProgressIndicator(semanticsLabel: '正在读取下载记录'));
          }
          if (snapshot.hasError) {
            return _RecordError(text: '无法读取本地下载记录', retry: _refresh);
          }
          final items = snapshot.data!;
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
              itemCount: items.isEmpty ? 1 : items.length,
              itemBuilder: (context, index) {
                if (items.isEmpty) {
                  return const ListTile(
                      title: Text('暂无下载'), subtitle: Text('下载的文件可以在这里离线打开。'));
                }
                final item = items[index];
                return Card.outlined(
                  child: ListTile(
                    title: Text(item.file.name),
                    subtitle: Text([
                      item.course,
                      item.file.kind.label,
                      if (item.savedAt.isNotEmpty)
                        item.savedAt.split('T').first,
                    ].join(' · ')),
                    leading: const Icon(Icons.description_outlined),
                    onTap: () =>
                        openResourceFile(context, item.file, item.path),
                    trailing: PopupMenuButton<String>(
                      tooltip: '文件操作',
                      icon: const Icon(Icons.more_vert, semanticLabel: '文件操作'),
                      onSelected: (action) {
                        if (action == 'share') {
                          shareResourceFile(context, item.path);
                        } else {
                          _remove(item);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'share', child: Text('分享文件')),
                        PopupMenuItem(value: 'delete', child: Text('删除本机下载')),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      );
}

class _UploadRecords extends StatefulWidget {
  const _UploadRecords({required this.library});
  final ResourceLibrary library;

  @override
  State<_UploadRecords> createState() => _UploadRecordsState();
}

class _UploadRecordsState extends State<_UploadRecords> {
  late Future<Map<String, dynamic>> _uploads = widget.library.client.uploads();

  Future<void> _refresh() async {
    setState(() => _uploads = widget.library.client.uploads());
    await _uploads.then<void>((_) {}, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
        future: _uploads,
        builder: (_, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
                child: CircularProgressIndicator(semanticsLabel: '正在查询上传记录'));
          }
          if (snapshot.hasError) {
            return _RecordError(
              text: resourceError(snapshot.error!, '无法读取上传记录'),
              retry: _refresh,
            );
          }
          final data = snapshot.data!;
          final items = data['items'];
          final stats = data['stats'];
          final records =
              items is List ? items.whereType<Map>().toList() : const <Map>[];
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
              children: [
                if (stats is Map)
                  ListTile(
                    leading: const Icon(Icons.insights_outlined),
                    title: Text(
                        '贡献 ${resourceInt(stats['contributions'])} 份 · 获得 ${resourceInt(stats['downloads'])} 次下载'),
                  ),
                if (records.isEmpty)
                  const ListTile(
                      title: Text('暂无上传'), subtitle: Text('提交后可在这里查看审核进度。')),
                for (final record in records) _uploadCard(record),
              ],
            ),
          );
        },
      );

  Widget _uploadCard(Map record) {
    final book = resourceString(record['bookName']);
    final review = resourceString(record['reviewNote']);
    final time = resourceString(record['createdAt']).split('T').first;
    final status = switch (record['status']) {
      'approved' => '已通过',
      'rejected' => '已拒绝',
      'removed' => '已下架',
      'pending' => '待审核',
      _ => '状态待更新',
    };
    final files = record['files'];
    return Card.outlined(
      child: ListTile(
        leading: const Icon(Icons.upload_file_outlined),
        title: Text(resourceString(record['courseName'])),
        subtitle: Text([
          [status, if (time.isNotEmpty) time].join(' · '),
          if (book.isNotEmpty) book,
          if (files is List)
            ...files
                .whereType<Map>()
                .map((file) => resourceString(file['name']))
                .where((name) => name.isNotEmpty),
          if (review.isNotEmpty) '审核说明  $review',
        ].join('\n')),
      ),
    );
  }
}

class _RecordError extends StatelessWidget {
  const _RecordError({required this.text, required this.retry});

  final String text;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                  liveRegion: true,
                  child: Text(text, textAlign: TextAlign.center)),
              TextButton(onPressed: retry, child: const Text('重试')),
            ],
          ),
        ),
      );
}
