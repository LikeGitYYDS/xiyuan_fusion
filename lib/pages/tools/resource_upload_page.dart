import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/resources/resource_client.dart';
import '../../services/resources/resource_library.dart';
import '../../services/resources/resource_models.dart';
import 'resource_file_page.dart';

class ResourceUploadPage extends StatefulWidget {
  const ResourceUploadPage({
    super.key,
    required this.library,
    required this.courses,
    this.initialCourse,
  });

  final ResourceLibrary library;
  final List<ResourceCourse> courses;
  final ResourceCourse? initialCourse;

  @override
  State<ResourceUploadPage> createState() => _ResourceUploadPageState();
}

class _ResourceUploadPageState extends State<ResourceUploadPage> {
  final _form = GlobalKey<FormState>();
  late final _course =
      TextEditingController(text: widget.initialCourse?.course);
  late final _book = TextEditingController(text: widget.initialCourse?.book);
  final _contributor = TextEditingController();
  final _note = TextEditingController();
  final _files = <PlatformFile>[];
  final _answers = <PlatformFile>[];
  bool _exam = false;
  bool _picking = false;
  CancelToken? _cancel;
  double? _progress;
  String? _error;

  int get _size =>
      [..._files, ..._answers].fold(0, (sum, file) => sum + file.size);

  @override
  void initState() {
    super.initState();
    unawaited(_loadContributor());
  }

  Future<void> _loadContributor() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _contributor.text.isNotEmpty) return;
    _contributor.text = prefs.getString(ResourceLibrary.contributorKey) ?? '';
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _course.dispose();
    _book.dispose();
    _contributor.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _chooseCourse() async {
    var query = '';
    final selected = await showDialog<ResourceCourse>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, update) {
          final courses =
              widget.courses.where((course) => course.matches(query)).toList();
          return AlertDialog(
            title: const Text('选择课程与教材'),
            content: SizedBox(
              width: 360,
              height: 340,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      labelText: '搜索课程或教材',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) =>
                        update(() => query = ResourceCourse.searchKey(value)),
                  ),
                  Expanded(
                    child: courses.isEmpty
                        ? const Center(child: Text('没有匹配项，可返回手动填写。'))
                        : ListView.builder(
                            itemCount: courses.length,
                            itemBuilder: (_, index) {
                              final item = courses[index];
                              return ListTile(
                                title: Text(item.course),
                                subtitle:
                                    item.book.isEmpty ? null : Text(item.book),
                                onTap: () => Navigator.pop(context, item),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              )
            ],
          );
        },
      ),
    );
    if (!mounted || selected == null) return;
    _course.text = selected.course;
    _book.text = selected.book;
  }

  Future<void> _pick(bool answer) async {
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: _exam ? ['pdf', 'doc', 'docx'] : ['pdf'],
        allowMultiple: !_exam || answer,
      );
      if (result == null || !mounted) return;
      final valid =
          result.files.where((file) => file.path != null && file.size > 0);
      setState(() {
        final target = answer ? _answers : _files;
        if (_exam && !answer && valid.isNotEmpty) target.clear();
        for (final file in valid) {
          if (!target.any((item) => item.path == file.path)) target.add(file);
        }
        _error = valid.isEmpty ? '未选到可读取的文件' : null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法打开文件选择器');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) return;
    if (_files.isEmpty || _size > ResourceClient.maxUploadBytes) {
      setState(() => _error = _files.isEmpty ? '请选择要上传的文件' : '文件总大小超过 80 MB');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('提交资源审核'),
        content:
            const Text('所选文件、课程信息和署名会发送至资源服务。审核通过后，资料可供其他用户下载。请确认你有权分享这些文件。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('返回')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('提交审核')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final cancel = CancelToken();
    setState(() {
      _cancel = cancel;
      _error = null;
      _progress = null;
    });
    try {
      await widget.library.client.upload(
        course: _course.text,
        book: _book.text,
        exam: _exam,
        files: _files,
        answers: _answers,
        contributor: _contributor.text,
        note: _note.text,
        cancel: cancel,
        onProgress: (sent, total) {
          if (mounted && total > 0) {
            setState(() => _progress = (sent / total).clamp(0.0, 1.0));
          }
        },
      );
      if (!mounted) return;
      final contributor = _contributor.text.trim();
      unawaited(SharedPreferences.getInstance()
          .then((prefs) =>
              prefs.setString(ResourceLibrary.contributorKey, contributor))
          .then<void>((_) {}, onError: (Object _) {}));
      resourceNotice(context, '已提交审核');
      Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() => _error = cancel.isCancelled
            ? '已取消传输，可在上传记录中确认服务端是否收到。'
            : resourceError(error, '提交失败，请检查文件或查看上传记录'));
      }
    } finally {
      if (mounted) setState(() => _cancel = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _cancel != null || _picking;
    final overLimit = _size > ResourceClient.maxUploadBytes;
    return PopScope(
      canPop: _cancel == null,
      child: Scaffold(
        appBar: AppBar(title: const Text('上传资源')),
        body: SafeArea(
          child: Form(
            key: _form,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final exam in [false, true])
                      ChoiceChip(
                        label: Text(exam ? '试卷与答案' : '教材 PDF'),
                        selected: _exam == exam,
                        onSelected: busy
                            ? null
                            : (_) {
                                if (_exam == exam) return;
                                setState(() {
                                  _exam = exam;
                                  _files.clear();
                                  _answers.clear();
                                  _error = null;
                                });
                              },
                      ),
                  ],
                ),
                if (widget.courses.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: busy ? null : _chooseCourse,
                      icon: const Icon(Icons.menu_book_outlined),
                      label: const Text('从已有课程选择'),
                    ),
                  ),
                TextFormField(
                  controller: _course,
                  enabled: !busy,
                  maxLength: 100,
                  decoration: const InputDecoration(labelText: '课程名称'),
                  validator: (text) => text!.trim().isEmpty ? '请填写课程名称' : null,
                ),
                TextFormField(
                  controller: _book,
                  enabled: !busy,
                  maxLength: 100,
                  decoration: const InputDecoration(labelText: '教材名称'),
                  validator: (text) => text!.trim().isEmpty ? '请填写教材名称' : null,
                ),
                TextFormField(
                  controller: _contributor,
                  enabled: !busy,
                  maxLength: 32,
                  decoration: const InputDecoration(
                      labelText: '署名（选填）', hintText: '留空为匿名'),
                ),
                TextFormField(
                  controller: _note,
                  enabled: !busy,
                  maxLines: 2,
                  maxLength: 200,
                  decoration: const InputDecoration(labelText: '资源说明（选填）'),
                ),
                const SizedBox(height: 8),
                _filePicker(busy, false),
                if (_exam) _filePicker(busy, true),
                Text(
                  '总大小 ${resourceSize(_size)} / 80 MB',
                  style: overLimit
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(error,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                  ),
                const SizedBox(height: 16),
                if (_cancel != null) ...[
                  LinearProgressIndicator(
                      value: _progress, semanticsLabel: '正在上传'),
                  const SizedBox(height: 8),
                  Text(_progress == 1 ? '正在等待服务端确认' : '正在上传资源'),
                  OutlinedButton(
                      onPressed: _cancel!.cancel, child: const Text('取消上传')),
                ] else
                  FilledButton(
                    onPressed: busy || overLimit ? null : _submit,
                    child: const Text('提交审核'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filePicker(bool busy, bool answer) {
    final list = answer ? _answers : _files;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          onPressed: busy ? null : () => _pick(answer),
          icon: const Icon(Icons.attach_file),
          label: Text(answer
              ? '添加答案（选填）'
              : _exam
                  ? '选择试卷'
                  : '添加教材 PDF'),
        ),
        for (final file in list)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(file.name),
            subtitle: Text(resourceSize(file.size)),
            trailing: IconButton(
              tooltip: '移除 ${file.name}',
              onPressed: busy ? null : () => setState(() => list.remove(file)),
              icon: const Icon(Icons.close),
            ),
          ),
      ],
    );
  }
}
