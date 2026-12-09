import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/models/course_table.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';
import 'package:xiyuan_pocket/services/course_transfer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('保留当前手工课表，导入副本可重复执行', () async {
    SharedPreferences.setMockInitialValues({});
    const local = Course(
        id: 'manual',
        name: '我的课程',
        weekday: 1,
        startSlot: 1,
        endSlot: 2,
        colorValue: 0xFF112233);
    await CourseStorage.saveCourses([local]);
    final original = await CourseStorage.activeTable();
    final exported = CourseTable(
        id: 'other',
        name: '实验课表',
        createdAt: DateTime(2026),
        courses: [local.copyWith(name: '物理实验')],
        semesterStart: DateTime(2026, 9, 7));
    final content = CourseTransferService.encodeTables([exported]);
    final decoded = CourseTransferService.decodeTables(content);

    expect(await CourseStorage.importTableCopies(decoded), 1);
    expect(await CourseStorage.importTableCopies(decoded), 0);
    expect((await CourseStorage.activeTable()).id, original.id);
    expect((await CourseStorage.loadCourses()).single.name, local.name);
    final copy = (await CourseStorage.loadTables()).last;
    expect(copy.kind, CourseTable.kindImported);
    expect(copy.semesterStart, exported.semesterStart);
    expect(copy.courses.single.name, '物理实验');
  });

  test('空导入或错误版本不能写入课表', () {
    expect(
        () => CourseTransferService.decodeTables(
            '{"schema":"xiyuan.course.tables","version":1,"tables":[]}'),
        throwsFormatException);
    expect(
        () => CourseTransferService.decodeTables(
            '{"schema":"xiyuan.course.tables","version":7,"tables":[]}'),
        throwsFormatException);
  });
}
