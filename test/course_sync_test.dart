import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/models/course_table.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';

/// 🔴 回归守卫：**教务同步只能写「本人的课表」，且不能碰导入的课**。
///
/// 两个曾经的 bug（都是静默丢数据，用户只会看到「课少了」）：
///  ① PDF / 实验课导入的课标成 server，合并时「先删 server 再放入本次结果」
///    → 一登录，那批课被删光。现在它们标 imported，合并时必须原样保留。
///  ② createTable 漏传 kind，导入的他人课表也被存成 own
///    → resolveSyncTargetId 认为它就是「我的课表」→ 我的教务课灌进别人的表。
Course _c(
  String id,
  String name,
  CourseSource src, {
  int weekday = 1,
  int startSlot = 1,
  int endSlot = 2,
  String weeks = '1-16周',
}) =>
    Course(
      id: id,
      name: name,
      weekday: weekday,
      startSlot: startSlot,
      endSlot: endSlot,
      weeks: weeks,
      colorValue: 0xFFD2E5F8,
      source: src,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('来源保留（imported 不被同步删掉）', () {
    test('教务同步保留 imported / manual，只替换 server', () async {
      final tableId = await CourseStorage.createTable(name: '本学期');
      await CourseStorage.mergeServerCoursesInto(tableId, [
        _c('old_server', '旧的教务课', CourseSource.server),
        _c('pdf_1', 'PDF 导入的实验课', CourseSource.imported),
        _c('manual_1', '手动加的课', CourseSource.manual),
      ]);

      final r = await CourseStorage.mergeServerCoursesInto(tableId, [
        _c('new_server', '新的教务课', CourseSource.server),
      ]);

      final names = r.merged.map((c) => c.name).toSet();
      expect(names, contains('新的教务课'), reason: '本次教务结果必须进来');
      expect(names, isNot(contains('旧的教务课')), reason: '上一轮 server 课要被替换');
      expect(names, contains('PDF 导入的实验课'),
          reason: 'imported 的课不能被教务同步删掉 —— 这正是本测试要钉住的回归');
      expect(names, contains('手动加的课'), reason: 'manual 的课本来就要保留');
    });

    test('教务这次返回空（解析失败/断网）→ 课表原样，不清空', () async {
      final tableId = await CourseStorage.createTable(
        name: '本学期',
        courses: [_c('s1', '原教务课', CourseSource.server)],
      );
      final r = await CourseStorage.mergeServerCoursesInto(tableId, const []);
      expect(r.merged.map((c) => c.name), ['原教务课']);
    });

    test('用户删过的冲突课不会在下次同步时复活', () async {
      final tableId = await CourseStorage.createTable(name: '本学期');
      final dropped = _c('s2', '被删的教务课', CourseSource.server, weekday: 3);
      await CourseStorage.mergeServerCoursesInto(tableId, [dropped]);

      // 模拟冲突弹窗里用户选择删除：记下业务签名（不重置存储，否则表也没了）
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
          'dropped_course_keys', [CourseStorage.courseConflictKey(dropped)]);

      final r = await CourseStorage.mergeServerCoursesInto(
        tableId,
        [dropped, _c('s3', '该进来的课', CourseSource.server, weekday: 4)],
      );
      final names = r.merged.map((c) => c.name).toSet();
      expect(names, isNot(contains('被删的教务课')));
      expect(names, contains('该进来的课'));
    });

    test('指定表不存在 → 合并返回空，不抛异常也不乱写', () async {
      final r = await CourseStorage.mergeServerCoursesInto(
        '不存在的表',
        [_c('x', '课', CourseSource.server)],
      );
      expect(r.merged, isEmpty);
      expect(r.conflicts, isEmpty);
    });
  });

  group('同步目标表（不能覆盖别人的课表）', () {
    test('激活的是 own → 写 own', () async {
      final ownId = await CourseStorage.createTable(
        name: '我的课表',
        courses: [_c('m1', '我的课', CourseSource.manual)],
        kind: CourseTable.kindOwn,
      );
      expect(await CourseStorage.resolveSyncTargetId(), ownId);
    });

    test('🔴 激活的是 imported → 仍写回 own，imported 表一字不动', () async {
      final ownId = await CourseStorage.createTable(
        name: '我的课表',
        courses: [_c('m1', '我的手动课', CourseSource.manual)],
        kind: CourseTable.kindOwn,
      );
      final importedId = await CourseStorage.createTable(
        name: '别人的课表',
        courses: [_c('o1', '别人的课', CourseSource.imported, weekday: 2)],
        kind: CourseTable.kindImported,
      );
      expect(await CourseStorage.activeTableId(), importedId,
          reason: 'createTable 会立刻切到新表');

      final target = await CourseStorage.resolveSyncTargetId();
      expect(target, ownId, reason: '刷新必须写回自己的那份');

      await CourseStorage.mergeServerCoursesInto(
          target!, [_c('s9', '教务新课', CourseSource.server, weekday: 5)]);

      final tables = await CourseStorage.loadTables();
      final imported = tables.firstWhere((t) => t.id == importedId);
      expect(imported.courses.map((c) => c.name), ['别人的课'],
          reason: '🔴 别人的课表绝不能被我的教务覆盖');
      final own = tables.firstWhere((t) => t.id == ownId);
      expect(own.courses.map((c) => c.name), contains('教务新课'));
    });

    test('一份 own 都没有 → 返回 null（调用方提示，不写任何表）', () async {
      await CourseStorage.createTable(
        name: '别人的课表',
        courses: [_c('o1', '别人的课', CourseSource.imported)],
        kind: CourseTable.kindImported,
      );
      expect(await CourseStorage.resolveSyncTargetId(), isNull);
    });
  });

  group('冲突检测', () {
    test('同一天同一节 + 周次重叠 → 报冲突', () {
      final list = CourseStorage.detectConflicts(
        [_c('l1', '手动课', CourseSource.manual, weekday: 2)],
        [_c('s1', '教务课', CourseSource.server, weekday: 2)],
      );
      expect(list.length, 1);
      expect(list.first.server.name, '教务课');
      expect(list.first.local.name, '手动课');
      expect(list.first.timeLabel, '周二 第 1-2 节');
    });

    test('节次不重叠 → 不报', () {
      final list = CourseStorage.detectConflicts(
        [_c('l1', '手动课', CourseSource.manual, weekday: 2, startSlot: 1, endSlot: 2)],
        [_c('s1', '教务课', CourseSource.server, weekday: 2, startSlot: 3, endSlot: 4)],
      );
      expect(list, isEmpty);
    });

    test('周次完全错开 → 不报', () {
      final list = CourseStorage.detectConflicts(
        [_c('l1', '手动课', CourseSource.manual, weekday: 2, weeks: '1-8周')],
        [_c('s1', '教务课', CourseSource.server, weekday: 2, weeks: '10-16周')],
      );
      expect(list, isEmpty);
    });

    test('🔴「每天」的课与「周一」的课同节 → 必须报（pattern 不能直接比 weekday）', () {
      final daily = Course(
        id: 'd1',
        name: '每天早读',
        weekday: 0,
        startSlot: 1,
        endSlot: 2,
        weeks: '1-16周',
        colorValue: 0xFFD2E5F8,
        pattern: CoursePattern.daily,
      );
      final list = CourseStorage.detectConflicts(
        [_c('l1', '周一课', CourseSource.manual, weekday: 1)],
        [daily],
      );
      expect(list.length, 1);
    });
  });
}
