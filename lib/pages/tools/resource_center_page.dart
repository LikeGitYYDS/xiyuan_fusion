import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/resources/resource_library.dart';
import '../../services/resources/resource_models.dart';
import 'resource_file_page.dart';
import 'resource_records_page.dart';
import 'resource_upload_page.dart';

class ResourceCenterPage extends StatefulWidget {
  const ResourceCenterPage({super.key, this.library});

  final ResourceLibrary? library;

  @override
  State<ResourceCenterPage> createState() => _ResourceCenterPageState();
}

class _ResourceCenterPageState extends State<ResourceCenterPage> {
  ResourceLibrary get _library => widget.library ?? ResourceLibrary.shared;
  final _search = TextEditingController();
  List<ResourceCourse> _courses = [];
  ResourceKind? _kind;
  bool _byDate = true;
  bool _loading = true;
  String? _error;
  int? _remaining;

  @override
  void initState() {
    super.initState();
    unawaited(_load(initial: true));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({bool initial = false}) async {
    if (_loading && !initial) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cached = await _library.courses();
      if (!mounted) return;
      setState(() => _courses = cached);
      final courses = await _library.courses(refresh: true);
      if (!mounted) return;
      setState(() => _courses = courses);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = resourceError(error, '无法读取资源目录，请重试'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    unawaited(_loadQuota());
  }

  Future<void> _loadQuota() async {
    try {
      final quota = await _library.client.quota();
      if (!mounted) return;
      final limit = quota['limit'];
      final used = quota['used'];
      if (limit is int && used is int && limit >= 0 && used >= 0) {
        setState(() => _remaining = (limit - used).clamp(0, limit));
      }
    } catch (_) {
      if (mounted) setState(() => _remaining = null);
    }
  }

  Future<void> _upload() async {
    final submitted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
          builder: (_) => ResourceUploadPage(
                library: _library,
                courses: _courses,
              )),
    );
    if (submitted == true && mounted) _records(ResourceRecordTab.uploads);
  }

  void _records(ResourceRecordTab tab) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ResourceRecordsPage(library: _library, initialTab: tab),
    ));
  }

  List<ResourceCourse> get _visibleCourses {
    final query = ResourceCourse.searchKey(_search.text);
    final result = <ResourceCourse>[];
    for (final course in _courses) {
      final matchingCourse = course.matches(query);
      final files = course.files
          .where(
            (file) =>
                (_kind == null || file.kind == _kind) &&
                (matchingCourse ||
                    ResourceCourse.searchKey(file.name).contains(query)),
          )
          .toList();
      if (files.isNotEmpty ||
          (matchingCourse && _kind == null && course.files.isEmpty)) {
        result.add(ResourceCourse(course.course, course.book, files));
      }
    }
    return result
      ..sort((a, b) {
        if (_byDate) {
          final byDate = b.latest.compareTo(a.latest);
          if (byDate != 0) return byDate;
        }
        final byName = a.course.compareTo(b.course);
        return byName != 0 ? byName : a.book.compareTo(b.book);
      });
  }

  @override
  Widget build(BuildContext context) {
    final courses = _visibleCourses;
    return Scaffold(
      appBar: AppBar(
        title: const Text('资源中心'),
        actions: [
          IconButton(
            tooltip: '刷新资源',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh, semanticLabel: '刷新资源'),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                sliver: SliverList.list(children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _upload,
                        icon: const Icon(Icons.upload_outlined),
                        label: const Text('上传资源'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _records(ResourceRecordTab.downloads),
                        icon: const Icon(Icons.folder_outlined),
                        label: const Text('我的记录'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      labelText: '搜索课程、教材或文件',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              onPressed: () => setState(_search.clear),
                              icon: const Icon(Icons.close,
                                  semanticLabel: '清空搜索'),
                            ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final kind in <ResourceKind?>[
                        null,
                        ...ResourceKind.values
                      ])
                        ChoiceChip(
                          label: Text(kind?.label ?? '全部'),
                          selected: _kind == kind,
                          onSelected: (_) => setState(() => _kind = kind),
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: () => setState(() => _byDate = !_byDate),
                        icon: const Icon(Icons.sort),
                        label: Text(_byDate ? '最近更新' : '课程名称'),
                      ),
                      if (_remaining case final remaining?)
                        Text('今日可下载 $remaining 份'),
                    ],
                  ),
                  if (_loading)
                    const LinearProgressIndicator(semanticsLabel: '正在同步资源'),
                  if (_error case final error?)
                    Semantics(
                      liveRegion: true,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.info_outline),
                        title: Text(error),
                        subtitle: Text(_courses.isEmpty
                            ? '已下载的文件可在「我的记录」中打开。'
                            : '正在显示本地目录。'),
                        trailing: TextButton(
                          onPressed: _load,
                          child: const Text('重试'),
                        ),
                      ),
                    ),
                  if (courses.isEmpty && !_loading && _error == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 36),
                      child: Center(
                          child: Text(_search.text.isEmpty && _kind == null
                              ? '资源目录暂无内容'
                              : '没有匹配的资源，试试其他关键词或分类')),
                    ),
                ]),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                sliver: SliverList.builder(
                  itemCount: courses.length,
                  itemBuilder: (context, index) {
                    final course = courses[index];
                    return Card.outlined(
                      child: ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(course.course),
                        subtitle: Text([
                          if (course.book.isNotEmpty) course.book,
                          '${course.files.length} 份资料',
                        ].join(' · ')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await Navigator.of(context)
                              .push(MaterialPageRoute<void>(
                            builder: (_) => _ResourceCoursePage(
                              course: course,
                              library: _library,
                            ),
                          ));
                          if (mounted) unawaited(_loadQuota());
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResourceCoursePage extends StatelessWidget {
  const _ResourceCoursePage({required this.course, required this.library});

  final ResourceCourse course;
  final ResourceLibrary library;

  @override
  Widget build(BuildContext context) {
    final papers =
        course.files.where((file) => file.kind == ResourceKind.exam).toList();
    final paperIds = papers.map((file) => file.id).toSet();
    final answers =
        course.files.where((file) => file.kind == ResourceKind.answer);
    final rows = [
      ...course.files.where((file) => file.kind == ResourceKind.textbook),
      for (final paper in papers) ...[
        paper,
        ...answers.where((file) => file.parentId == paper.id),
      ],
      ...answers.where((file) => !paperIds.contains(file.parentId)),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(course.course)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          children: [
            if (course.book.isNotEmpty)
              ListTile(
                  leading: const Icon(Icons.menu_book_outlined),
                  title: Text(course.book)),
            if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('这门课暂无共享资源，你可以上传资料。'),
              ),
            for (final file in rows)
              Card.outlined(
                child: ListTile(
                  leading: Icon(file.extension == 'pdf'
                      ? Icons.picture_as_pdf_outlined
                      : Icons.description_outlined),
                  title: Text(file.name),
                  subtitle: Text([
                    file.kind.label,
                    if (file.size > 0) resourceSize(file.size),
                    '下载 ${file.downloads} 次',
                    if (file.contributor.isNotEmpty) file.contributor,
                  ].join(' · ')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ResourceFilePage(
                      library: library,
                      course: course.course,
                      file: file,
                    ),
                  )),
                ),
              ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: '为本课程上传资源',
        onPressed: () async {
          final submitted = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
                builder: (_) => ResourceUploadPage(
                      library: library,
                      courses: [course],
                      initialCourse: course,
                    )),
          );
          if (submitted != true || !context.mounted) return;
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ResourceRecordsPage(
              library: library,
              initialTab: ResourceRecordTab.uploads,
            ),
          ));
        },
        child: const Icon(Icons.upload_outlined),
      ),
    );
  }
}
