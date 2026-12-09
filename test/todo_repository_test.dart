import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show DateTimeComponents;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/todo.dart';
import 'package:xiyuan_pocket/repositories/todo_repository.dart';

/// 待办仓库的重复规则与「按天完成」语义。
///
/// 这两件事一旦出错，表现都很隐蔽：
///   · 重复规则存成实体 → 首页被同一件事刷屏；
///   · 完成态不按天隔离 → 今天划掉的「每日背单词」，明天打开就已经是完成态，
///     用户以为程序丢了待办。
/// 所以每条断言都落在「另一天有没有被牵连」上。
void main() {
  final repo = TodoRepository.instance;

  DateTime day(int d) => DateTime(2026, 11, d);

  Todo daily({String id = 'r1'}) => Todo(
        id: id,
        title: '背单词',
        date: day(20),
        repeatType: 'daily',
      );

  Todo weekly({String id = 'w1'}) => Todo(
        id: id,
        title: '周会',
        date: day(20), // 周五
        repeatType: 'weekly',
        repeatDays: const [5],
      );

  Todo once({String id = 'o1'}) => Todo(
        id: id,
        title: '交作业',
        date: day(20),
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('重复规则只存一条', () {
    test('每天重复在库里只有一行，但每天都出现', () async {
      await repo.add(daily());
      expect((await repo.getAll()).length, 1);

      for (final d in [20, 21, 25, 30]) {
        final list = await repo.getByDate(day(d));
        expect(list.length, 1, reason: '11/$d 应该出现');
      }
    });

    test('起始日之前不出现（重复不是「往前追溯」）', () async {
      await repo.add(daily());
      expect(await repo.getByDate(day(19)), isEmpty);
    });

    test('每周重复只在指定星期出现', () async {
      await repo.add(weekly());
      // 2026-11-20 是周五，27 也是周五；26 是周四。
      expect((await repo.getByDate(day(27))).length, 1);
      expect(await repo.getByDate(day(26)), isEmpty);
    });
  });

  group('按天完成', () {
    test('标记明天完成，不影响今天', () async {
      await repo.add(daily());
      final t = (await repo.getAll()).single;

      final updated = await repo.toggleCompleteOn(t, day(21));
      expect(updated.isDoneOn(day(21)), isTrue);
      expect(updated.isDoneOn(day(20)), isFalse);
      // 库里也只有一条（按天记录，不是复制实体）
      expect((await repo.getAll()).length, 1);
    });

    test('再次切换能取消完成（clearCompletedDay 真的生效）', () async {
      await repo.add(daily());
      var t = (await repo.getAll()).single;

      t = await repo.toggleCompleteOn(t, day(21));
      expect(t.isDoneOn(day(21)), isTrue);

      t = await repo.toggleCompleteOn(t, day(21));
      expect(t.isDoneOn(day(21)), isFalse,
          reason: '取消完成必须清掉 completedDates，否则用户再也取消不掉');
      expect(t.completedDates, isEmpty);
    });

    test('一次性待办：完成明天不会把今天也标成完成', () async {
      await repo.add(once());
      final t = (await repo.getAll()).single;

      final updated = await repo.toggleCompleteOn(t, day(21));
      expect(updated.isDoneOn(day(21)), isTrue);
      expect(updated.isDoneOn(day(20)), isFalse);
    });

    test('批量完成按 (id, 日期) 命中，返回真实变更条数', () async {
      await repo.add(once(id: 'a'));
      await repo.add(once(id: 'b'));

      final n = await repo.completeManyWithDays([
        (id: 'a', day: day(20)),
        (id: 'b', day: day(20)),
        (id: '不存在', day: day(20)), // 不该让整批失败
      ]);
      expect(n, 2);

      // 全部已完成 → 再跑一次没有变更
      expect(await repo.completeManyWithDays([(id: 'a', day: day(20))]), 0);
    });
  });

  group('删除按天隔离', () {
    test('同 id 不同日期的两行，只删指定那天', () async {
      // 课程待办历史上会撞 id，这里显式造出「同 id 不同日期」
      await repo.add(Todo(id: 'course_5_2026112', title: '高数', date: day(20)));
      await repo.add(Todo(id: 'course_5_2026112', title: '高数', date: day(21)));
      expect((await repo.getAll()).length, 2);

      final target = (await repo.getAll()).firstWhere((t) => t.date.day == 20);
      await repo.deleteOn(target);

      final left = await repo.getAll();
      expect(left.length, 1);
      expect(left.single.date.day, 21, reason: '删除今天不该带走明天那行');
    });

    test('删除不存在的记录不写盘、不抛异常', () async {
      await repo.add(once());
      await repo.deleteOn(Todo(id: 'o1', title: '交作业', date: day(22)));
      expect((await repo.getAll()).length, 1);
    });
  });

  test('add 同 (id, 日期) 覆盖而不是追加', () async {
    await repo.add(once());
    await repo.add(once().copyWith(title: '交作业（改）'));
    final all = await repo.getAll();
    expect(all.length, 1);
    expect(all.single.title, '交作业（改）');
  });

  // 提醒排程是纯函数，不碰原生通知 —— 单独一组，覆盖「系统重复组件」的三条规矩。
  group('重复提醒排程', () {
    final now = DateTime(2026, 11, 21, 10, 0); // 周六

    Todo reminded({
      String? repeat,
      List<int> days = const [],
      int hour = 8,
      int minute = 0,
      DateTime? dueAt,
      int lead = 0,
      List<String> doneDates = const [],
    }) =>
        Todo(
          id: 'p1',
          title: '背单词',
          date: DateTime(2026, 11, 22),
          reminderTime: DateTime(2026, 11, 22, hour, minute),
          repeatType: repeat,
          repeatDays: days,
          dueAt: dueAt,
          remindLeadMinutes: lead,
          completedDates: doneDates,
        );

    test('非重复 → 一条一次性计划', () {
      final p = repo.planReminders(reminded(), now);
      expect(p.length, 1);
      expect(p.single.match, isNull);
      expect(p.single.when.isAfter(now), isTrue);
    });

    test('每天 → 一条，交给系统按 time 推进', () {
      final p = repo.planReminders(reminded(repeat: 'daily'), now);
      expect(p.length, 1);
      expect(p.single.match, DateTimeComponents.time);
      expect(p.single.when.hour, 8);
    });

    test('每周一/三 → 两条，id 按星期错开且与取消集合一致', () {
      final todo = reminded(repeat: 'weekly', days: [1, 3]);
      final p = repo.planReminders(todo, now);
      expect(p.length, 2);
      expect(p.every((x) => x.match == DateTimeComponents.dayOfWeekAndTime), isTrue);

      final ids = p.map((x) => x.id).toSet();
      expect(ids, {todo.notifyId + 1000, todo.notifyId + 3000});
      // 排上的 id 必须都在「会去取消」的集合里，否则旧闹钟清不掉
      expect(repo.reminderIdsFor(todo).toSet().containsAll(ids), isTrue);
    });

    test('今天已勾完成 → 不再用系统重复，避免今天照样响一次', () {
      final p = repo.planReminders(
        reminded(repeat: 'daily', doneDates: ['2026-11-21']),
        now,
      );
      expect(p.single.match, isNull, reason: '系统重复组件只认时分，会忽略「今天已完成」');
      expect(p.single.when.isAfter(now), isTrue);
    });

    test('提前量跨过零点 → 退回一次性（系统重复表达不了跨日偏移）', () {
      final p = repo.planReminders(
        reminded(
          repeat: 'daily',
          hour: 23,
          minute: 50,
          dueAt: DateTime(2026, 11, 21, 0, 20),
          lead: 30,
        ),
        now,
      );
      expect(p.single.match, isNull);
    });

    test('没设提醒 / 已完成 → 不排', () {
      expect(repo.planReminders(reminded().copyWith(clearReminder: true), now),
          isEmpty);
      expect(
          repo.planReminders(
              reminded(repeat: 'daily').copyWith(completed: true), now),
          isEmpty);
    });
  });
}
