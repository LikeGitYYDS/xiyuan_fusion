import 'package:flutter_test/flutter_test.dart';

import 'package:xiyuan_pocket/models/course_model.dart';

/// 课表核心判定测试（v2.3.7）。
/// 背景：v2.3.1 把「某天有没有这节课」的判定从三处拷贝收敛为 Course.occursOn，
/// 这里覆盖固定/每天/工作日三种模式 + 单双周 + 周次范围 + 边界，保证收敛等价。
Course _c({
  int weekday = 1,
  String weeks = '1-16周',
  CourseWeekType weekType = CourseWeekType.every,
  CoursePattern pattern = CoursePattern.fixed,
}) =>
    Course(
      id: 't',
      name: '测试课',
      weekday: weekday,
      startSlot: 1,
      endSlot: 2,
      weeks: weeks,
      colorValue: 0xFF000000,
      weekType: weekType,
      pattern: pattern,
    );

void main() {
  group('Course.occursOn 固定周几', () {
    test('周一课程：仅周一命中', () {
      final c = _c(weekday: 1);
      expect(c.occursOn(1, 3), isTrue);
      expect(c.occursOn(2, 3), isFalse);
      expect(c.occursOn(7, 3), isFalse);
    });

    test('周日课程：仅周日命中', () {
      final c = _c(weekday: 7);
      expect(c.occursOn(7, 3), isTrue);
      expect(c.occursOn(6, 3), isFalse);
    });
  });

  group('Course.occursOn 每天 / 工作日', () {
    test('每天：一周七天都命中', () {
      final c = _c(pattern: CoursePattern.daily);
      for (var d = 1; d <= 7; d++) {
        expect(c.occursOn(d, 3), isTrue, reason: '周$d 应命中');
      }
    });

    test('工作日：仅周一到周五命中', () {
      final c = _c(pattern: CoursePattern.workday);
      for (var d = 1; d <= 5; d++) {
        expect(c.occursOn(d, 3), isTrue, reason: '周$d 应命中');
      }
      expect(c.occursOn(6, 3), isFalse);
      expect(c.occursOn(7, 3), isFalse);
    });
  });

  group('Course.occursOn 周次过滤', () {
    test('周次范围外不命中（1-7 周课程第 8 周不上课）', () {
      final c = _c(weeks: '1-7周');
      expect(c.occursOn(1, 7), isTrue);
      expect(c.occursOn(1, 8), isFalse);
    });

    test('单周：偶数周不命中', () {
      final c = _c(weeks: '1-15周(单)', weekType: CourseWeekType.odd);
      expect(c.occursOn(1, 1), isTrue);
      expect(c.occursOn(1, 3), isTrue);
      expect(c.occursOn(1, 2), isFalse, reason: '双周不该上课');
      expect(c.occursOn(1, 4), isFalse);
    });

    test('双周：奇数周不命中', () {
      final c = _c(weeks: '2-16周(双)', weekType: CourseWeekType.even);
      expect(c.occursOn(1, 2), isTrue);
      expect(c.occursOn(1, 4), isTrue);
      expect(c.occursOn(1, 1), isFalse);
    });

    test('开学前（第 0 周及负数）不命中', () {
      final c = _c();
      expect(c.occursOn(1, 0), isFalse);
      expect(c.occursOn(1, -1), isFalse);
    });
  });

  group('isActiveOnWeek 与 occursOn 一致性', () {
    test('occursOn = isActiveOnWeek ∩ 星期匹配', () {
      final c = _c(weekday: 3, weeks: '3-16周');
      for (var week = 1; week <= 20; week++) {
        final expectMatch = c.isActiveOnWeek(week) && week >= 3;
        expect(c.occursOn(3, week), expectMatch, reason: '第$week周');
      }
    });
  });

  group('周次文本归一化（教务下发格式）', () {
    test('🔴 全角括号「（单）」也要认单周，不能退化成每周都上', () {
      // 曾经的 bug：只认半角 (单)，`1-16周（单）` 整段解析失败 → 返回 null
      // → null 的语义是「每周都上」→ 一周凭空多出一倍的课。
      final weeks = parseWeeks('1-16周（单）');
      expect(weeks, isNotNull);
      expect(weeks!.containsAll(<int>[1, 3, 15]), isTrue);
      expect(weeks.contains(2), isFalse, reason: '双周不该出现');
      expect(_c(weeks: '1-16周（单）').occursOn(1, 2), isFalse);
    });

    test('前缀「第」、全角破折号、波浪号都能解析', () {
      expect(parseWeeks('第1—8周'), containsAll(<int>[1, 8]));
      expect(parseWeeks('1~8周'), containsAll(<int>[1, 8]));
    });

    test('脏周次（0 周 / 超出上限）被夹掉，不会造出永不命中的课', () {
      expect(parseWeeks('0周'), isNull, reason: '整段无效 → 视为不限制周次');
      final far = parseWeeks('20-40周');
      expect(far, isNotNull);
      expect(far!.reduce((a, b) => a > b ? a : b), kMaxCourseWeeks);
      expect(far.contains(30), isFalse);
    });

    test('formatWeeks / parseWeeks 互逆', () {
      final text = formatWeeks(<int>{1, 2, 3, 5, 7});
      expect(text, '1-3周,5周,7周');
      expect(parseWeeks(text), <int>{1, 2, 3, 5, 7});
    });
  });

  group('Course JSON 兼容（老数据 + 三种来源）', () {
    test('source 三值往返：imported 读回来仍是 imported', () {
      for (final src in CourseSource.values) {
        final back = Course.fromJson(Course(
          id: 'x',
          name: '课',
          weekday: 1,
          startSlot: 1,
          endSlot: 2,
          colorValue: 0xFFD2E5F8,
          source: src,
        ).toJson());
        expect(back.source, src, reason: '${src.name} 必须能存能读');
      }
    });

    test('老数据没有 source 字段 → 按 manual 处理（不会被同步删掉）', () {
      final back = Course.fromJson(<String, dynamic>{
        'id': 'legacy',
        'name': '旧课',
        'weekday': 1,
        'startSlot': 1,
        'endSlot': 2,
        'weeks': '1-16周',
      });
      expect(back.source, CourseSource.manual);
    });

    test('🔴 脏节次（0 / 13）夹到 1..12，且 end >= start', () {
      final back = Course.fromJson(<String, dynamic>{
        'id': 'dirty',
        'name': '脏课',
        'weekday': 1,
        'startSlot': 0,
        'endSlot': 99,
        'weeks': '1-16周',
      });
      expect(back.startSlot, 1);
      expect(back.endSlot, 12);
    });

    test('课表按姓名分色落在暖色组（2/3 概率），且颜色取自调色板', () {
      expect(courseWarmColors.length, 12);
      expect(courseCoolColors.length, 12);
      for (final name in ['高等数学', '大学物理', '线性代数', '数据结构']) {
        final v = colorForName(name);
        expect(courseWarmColors.contains(v) || courseCoolColors.contains(v),
            isTrue,
            reason: '$name 分到的颜色必须在调色板里');
      }
    });
  });
}
