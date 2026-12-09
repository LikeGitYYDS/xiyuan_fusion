import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/models/course_table.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';

/// PDF 导入落库的那一层：**追加语义** + **来源标记**。
///
/// 这两件事看起来不起眼，但错一个就是数据事故：
///   · 追加写成了「整份替换」→ 用户原来手动加的课全没了；
///   · 来源没标 `imported` → 下次教务同步会把这些课当成本人课表的一部分
///     去重写，导入的课（甚至别人的整份课表）直接消失。
Course _c({
  required String id,
  required String name,
  String teacher = '张老师',
  int weekday = 1,
  int startSlot = 1,
  int endSlot = 2,
  String weeks = '1-16周',
  CourseSource source = CourseSource.imported,
}) =>
    Course(
      id: id,
      name: name,
      teacher: teacher,
      classroom: 'A101',
      weekday: weekday,
      startSlot: startSlot,
      endSlot: endSlot,
      weeks: weeks,
      colorValue: 0xFFD2E5F8, // 浅色调色板，避免触发颜色迁移写盘
      source: source,
      weekType: CourseWeekTypeX.fromOldText(weeks),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('appendImportedCourses', () {
    test('保留原有课程，只追加新的（追加语义，不是替换）', () async {
      await CourseStorage.saveCourses([_c(id: 'own', name: '高等数学')]);
      final added = await CourseStorage.appendImportedCourses([
        _c(id: 'pdf1', name: '模拟电子技术基础'),
        _c(id: 'pdf2', name: '大学物理'),
      ]);

      expect(added, 2);
      final courses = await CourseStorage.loadCourses();
      expect(courses.map((c) => c.name),
          ['高等数学', '模拟电子技术基础', '大学物理']);
    });

    test('同一门课重复导入 → 返回 0，且不会出现两份', () async {
      await CourseStorage.saveCourses([_c(id: 'x', name: '高等数学')]);
      final added = await CourseStorage.appendImportedCourses([
        _c(id: 'y', name: '高等数学'), // id 不同，但业务字段全同
      ]);

      expect(added, 0);
      expect((await CourseStorage.loadCourses()).length, 1);
    });

    test('🔴 同一门课不同周次段必须都能进来（1-7周 + 8周）', () async {
      final added = await CourseStorage.appendImportedCourses([
        _c(id: 'a', name: '形势与政策', weeks: '1-7周'),
        _c(id: 'b', name: '形势与政策', weeks: '8周', teacher: '喻小勇'),
      ]);

      expect(added, 2, reason: '去重键必须含周次/教师，否则后一段会被吃掉');
      expect((await CourseStorage.loadCourses()).length, 2);
    });

    test('空列表什么都不做（不能把课表清空）', () async {
      await CourseStorage.saveCourses([_c(id: 'a', name: '高等数学')]);
      expect(await CourseStorage.appendImportedCourses([]), 0);
      expect((await CourseStorage.loadCourses()).length, 1);
    });

    test('导入的课不会被「教务同步」删掉（同步只摘 server 来源）', () async {
      await CourseStorage.saveCourses([
        _c(id: 's', name: '旧教务课', source: CourseSource.server),
        _c(id: 'i', name: 'PDF 实验课'),
      ]);
      // 同步下发一份全新的教务课
      await CourseStorage.mergeServerCourses([
        _c(id: 's2', name: '新教务课', source: CourseSource.server),
      ]);

      final names = (await CourseStorage.loadCourses()).map((c) => c.name);
      expect(names, contains('PDF 实验课'), reason: 'imported 来源必须保住');
      expect(names, contains('新教务课'));
      expect(names, isNot(contains('旧教务课')), reason: 'server 来源要被替换');
    });
  });

  group('导入成独立方案', () {
    test('以 imported 建表 → 立刻成为当前表，且不能被「我的教务」写入', () async {
      await CourseStorage.saveCourses([_c(id: 'own', name: '我的课')]);
      final ownId = await CourseStorage.activeTableId();

      final newId = await CourseStorage.createTable(
        name: '车雷的课表',
        courses: [_c(id: 'p1', name: '别人的课')],
        kind: CourseTable.kindImported,
        semesterStart: DateTime(2026, 9, 7),
        semesterStartSource: CourseTable.srcAuto,
      );

      final tables = await CourseStorage.loadTables();
      expect(tables.length, 2);
      expect(await CourseStorage.activeTableId(), newId);

      final imported = tables.firstWhere((t) => t.id == newId);
      expect(imported.kind, CourseTable.kindImported);
      expect(imported.syncableByMyCampus, isFalse);
      expect(imported.courses.single.name, '别人的课');

      // 同步目标仍然指向自己的那份，绝不能被导入表顶掉
      expect(await CourseStorage.resolveSyncTargetId(), ownId);
    });

    test('导入表带上当前表的开学日（同一学期，教学周要对得上）', () async {
      final snap = await CourseStorage.loadActiveSnapshot();
      final newId = await CourseStorage.createTable(
        name: '导入的课表',
        courses: [_c(id: 'p1', name: '课')],
        kind: CourseTable.kindImported,
        semesterStart: DateTime(2026, 9, 7),
        semesterStartSource: snap.active.semesterStartSource,
      );

      final t = (await CourseStorage.loadTables())
          .firstWhere((x) => x.id == newId);
      expect(t.semesterStart, DateTime(2026, 9, 7));
      // 机器填的不算用户定过 → 该提醒时还是要提醒（不要冒充用户确认）
      expect(t.semesterStartSource, CourseTable.srcAuto);
    });

    test('只有一份空占位时，导入直接复用那份，不多造一张空表', () async {
      // 全新安装：只有一份空「我的课表」
      await CourseStorage.loadTables();
      final before = await CourseStorage.loadTables();
      expect(before.single.courses, isEmpty);

      final id = await CourseStorage.createTable(
        name: '车雷的课表',
        courses: [_c(id: 'p1', name: '别人的课')],
        kind: CourseTable.kindImported,
      );

      final tables = await CourseStorage.loadTables();
      expect(tables.length, 1, reason: '空占位应被复用，否则用户看到两张表');
      expect(tables.single.id, id);
      expect(tables.single.name, '车雷的课表');
      expect(tables.single.kind, CourseTable.kindImported);
    });
  });
}
