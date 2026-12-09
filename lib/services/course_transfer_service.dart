import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../models/course_table.dart';
import 'academic_session.dart';
import 'course_storage.dart';

class CourseTransferService {
  static const _schema = 'xiyuan.course.tables';
  static const _bundleSchema = 'xiyuan.full.bundle';
  static const _maxBytes = 2 * 1024 * 1024;

  static String encodeTables(List<CourseTable> tables) => jsonEncode({
        'schema': _schema,
        'version': 1,
        'tables': tables.map((table) => table.toJson()).toList(),
      });

  static List<CourseTable> decodeTables(String input) {
    final Object? parsed = jsonDecode(input);
    if (parsed is! Map ||
        !{_schema, _bundleSchema}.contains(parsed['schema']) ||
        parsed['version'] != 1) {
      throw const FormatException('文件不是受支持的掌上锡院课表方案');
    }
    final raw = parsed['tables'];
    if (raw is! List || raw.isEmpty || raw.length > 20) {
      throw const FormatException('方案需要包含 1 至 20 份课表');
    }
    final tables = <CourseTable>[];
    var total = 0;
    for (final entry in raw) {
      final table = CourseTable.fromJson(entry);
      if (table == null) throw const FormatException('课表格式无效');
      total += table.courses.length;
      if (total > 2000) throw const FormatException('课程数量超过上限');
      tables.add(table);
    }
    if (total == 0) throw const FormatException('方案中没有课程');
    return tables;
  }

  static Future<int?> importTables() async {
    final account = AcademicSession();
    final selection = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (selection == null) return null;
    final file = selection.files.single;
    if (file.size > _maxBytes || file.path == null) {
      throw const FormatException('文件不可读，或大小超过 2 MB');
    }
    final content = await File(file.path!).readAsBytes();
    if (content.length > _maxBytes) throw const FormatException('文件大小超过 2 MB');
    final tables = decodeTables(utf8.decode(content));
    account.check();
    return CourseStorage.importTableCopies(tables);
  }

  static Future<void> shareTables() async {
    if (!Platform.isAndroid) throw UnsupportedError('仅手机版可分享课表');
    final account = AcademicSession();
    final tables = await CourseStorage.loadTables();
    if (!tables.any((table) => table.courses.isNotEmpty)) {
      throw const FormatException('本机还没有可导出的课程');
    }
    final name = 'xiyuan_courses_${DateTime.now().microsecondsSinceEpoch}.json';
    final bytes = utf8.encode(encodeTables(tables));
    if (bytes.length > _maxBytes) {
      throw const FormatException('课表文件大小超过 2 MB');
    }
    account.check();
    await Share.shareXFiles(
      [XFile.fromData(bytes, mimeType: 'application/json')],
      fileNameOverrides: [name],
    );
  }
}
