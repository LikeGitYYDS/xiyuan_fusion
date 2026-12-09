import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../textbook_storage.dart';
import 'resource_client.dart';
import 'resource_models.dart';

class ResourceDownload {
  const ResourceDownload(this.file, this.course, this.path, this.savedAt);

  final ResourceFile file;
  final String course, path, savedAt;
}

class ResourceLibrary {
  ResourceLibrary({
    ResourceClient? client,
    Future<Directory> Function()? documents,
    Future<Directory> Function()? cache,
  })  : client = client ?? ResourceClient.shared,
        _documents = documents ?? getApplicationDocumentsDirectory,
        _cache = cache ?? getTemporaryDirectory;

  static final shared = ResourceLibrary();
  static const _catalogKey = 'resource_center_cache_v1';
  static const contributorKey = 'resource_contributor_v1';

  final ResourceClient client;
  final Future<Directory> Function() _documents, _cache;
  final _inFlight = <(int, bool), Future<File>>{};

  Future<List<ResourceCourse>> courses({bool refresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    Map? catalog;
    if (refresh) {
      catalog = await client.catalog();
      if (catalog['courses'] is! List) {
        throw const ResourceException('资源目录格式异常');
      }
      await prefs.setString(_catalogKey, jsonEncode(catalog));
    } else {
      final raw = prefs.getString(_catalogKey);
      if (raw != null) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) catalog = decoded;
        } on FormatException {
          // A corrupt cache can be replaced by a successful refresh.
        }
      }
    }

    final groups = <String, ResourceCourse>{};
    ResourceCourse? group(Object? courseName, Object? bookName) {
      final course = resourceString(courseName);
      if (course.isEmpty) return null;
      final item = ResourceCourse(course, resourceString(bookName));
      return groups.putIfAbsent(item.key, () => item);
    }

    final items = catalog?['courses'];
    if (items is List) {
      for (final item in items.whereType<Map>()) {
        final course = group(item['courseName'], item['bookName']);
        final files = item['files'];
        if (course == null || files is! List) continue;
        final ids = course.files.map((file) => file.id).toSet();
        for (final raw in files.whereType<Map>()) {
          final file = ResourceFile.parse(raw);
          if (file != null && ids.add(file.id)) course.files.add(file);
        }
      }
    }
    for (final book in await TextbookStorage.loadBooks()) {
      group(book['name'], book['book']);
    }
    return groups.values.toList();
  }

  Future<Directory> _root(bool preview) async {
    final directory = preview ? await _cache() : await _documents();
    return Directory(p.join(directory.path,
        preview ? 'resource_previews' : 'resource_center/downloads'));
  }

  static String safeName(ResourceFile file) {
    final clean = file.name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), '_')
        .replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
    final extension = p.extension(clean);
    final name = clean.runes.length > 60
        ? '${String.fromCharCodes(clean.runes.take(55))}'
            '${extension.length <= 5 ? extension : ''}'
        : clean;
    return name.isEmpty || name.toLowerCase() == 'record.json'
        ? 'resource_${file.id}'
        : name;
  }

  Future<File?> local(ResourceFile file, {bool preview = false}) async {
    final root = await _root(preview);
    final path = File(p.join(root.path, '${file.id}', safeName(file)));
    return await path.exists() && await path.length() > 0 ? path : null;
  }

  Future<File> fetch(
    ResourceFile file,
    String course, {
    required bool preview,
    required CancelToken cancel,
    required ProgressCallback onProgress,
  }) {
    final key = (file.id, preview);
    return _inFlight.putIfAbsent(
      key,
      () => _fetch(file, course, preview, cancel, onProgress)
          .whenComplete(() {
        _inFlight.remove(key);
      }),
    );
  }

  Future<File> _fetch(ResourceFile file, String course, bool preview,
      CancelToken cancel, ProgressCallback progress) async {
    if (file.id <= 0) throw const ResourceException('资源编号无效');
    final downloaded = await local(file);
    if (downloaded != null) return downloaded;
    if (preview) {
      final cached = await local(file, preview: true);
      if (cached != null) return cached;
    }

    final root = await _root(preview);
    await root.create(recursive: true);
    final staging = await root.createTemp('.partial-');
    try {
      final fileName = safeName(file);
      final data = File(p.join(staging.path, fileName));
      await client.download(file, data,
          preview: preview, cancel: cancel, onProgress: progress);
      if (!preview) {
        await File(p.join(staging.path, 'record.json')).writeAsString(
          jsonEncode({
            'file': file.toJson(),
            'course': course,
            'savedAt': DateTime.now().toIso8601String(),
          }),
          flush: true,
        );
      }
      if (cancel.isCancelled) throw const ResourceException('已取消');
      final destination = Directory(p.join(root.path, '${file.id}'));
      if (await destination.exists()) await destination.delete(recursive: true);
      await staging.rename(destination.path);
      return File(p.join(destination.path, fileName));
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<List<ResourceDownload>> downloads() async {
    final root = await _root(false);
    if (!await root.exists()) return [];
    final result = <ResourceDownload>[];
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final id = int.tryParse(p.basename(entry.path));
      if (id == null) continue;
      try {
        final value = jsonDecode(
            await File(p.join(entry.path, 'record.json')).readAsString());
        if (value is! Map || value['file'] is! Map) continue;
        final file = ResourceFile.parse(value['file'] as Map);
        if (file == null || file.id != id) continue;
        final saved = await local(file);
        if (saved == null) continue;
        result.add(ResourceDownload(file, resourceString(value['course']),
            saved.path, resourceString(value['savedAt'])));
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    return result..sort((a, b) => b.savedAt.compareTo(a.savedAt));
  }

  Future<void> remove(ResourceDownload item) async {
    final pending = _inFlight[(item.file.id, false)];
    if (pending != null) await pending;
    final root = await _root(false);
    final directory = Directory(p.join(root.path, '${item.file.id}'));
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}
