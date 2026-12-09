import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/services/campus/sygl_client.dart';
import 'package:xiyuan_pocket/services/lab_course_mapper.dart';
import 'package:xiyuan_pocket/widgets/lab_import_dialog.dart';

/// 实验课导入：条目 → 课程 的映射，以及勾选面板的交互。
///
/// 站点连不通也能测的部分全在这里 —— 真机验收只需确认「有没有读到数据」，
/// 不该顺带重新验证「读到了之后画得对不对」。
void main() {
  SyglLab lab({
    String name = '大学物理实验',
    String place = '基础物理实验室',
    String teacher = '王老师',
    int weekday = 3,
    int startSlot = 5,
    int endSlot = 0,
    String weeks = '3-16周',
    String time = '5-6节',
  }) =>
      SyglLab(
        name: name,
        place: place,
        teacher: teacher,
        weekday: weekday,
        startSlot: startSlot,
        endSlot: endSlot,
        weeks: weeks,
        time: time,
      );

  group('SyglLab → Course', () {
    test('标 imported，教务同步不会把它当上一轮教务课删掉', () {
      final c = LabCourseMapper.toCourse(lab());
      expect(c.source, CourseSource.imported);
      expect(c.weekday, 3);
      expect(c.startSlot, 5);
      expect(c.classroom, '基础物理实验室');
      expect(c.teacher, '王老师');
    });

    test('缺结束节按 1 节处理，课程不会从网格上消失', () {
      final c = LabCourseMapper.toCourse(lab(endSlot: 0));
      expect(c.endSlot, 5);
    });

    test('缺周次时按整学期算', () {
      final c = LabCourseMapper.toCourse(lab(weeks: ''));
      expect(c.weeks, '1-20周');
    });

    test('同一条实验重复转换，id 稳定（跨启动去重靠它）', () {
      final a = LabCourseMapper.toCourse(lab());
      final b = LabCourseMapper.toCourse(lab());
      expect(a.id, b.id);
      expect(a.id.startsWith('lab_'), isTrue);
    });

    test('改了教室 → id 跟着变，避免被「按 id 去重」吞掉', () {
      final a = LabCourseMapper.toCourse(lab());
      final b = LabCourseMapper.toCourse(lab(place: '勤学楼 301'));
      expect(a.id, isNot(b.id));
    });

    test('批量转换按 id 去重', () {
      final list = LabCourseMapper.toCourses([lab(), lab(), lab(name: '电路实验')]);
      expect(list.length, 2);
    });
  });

  group('勾选面板', () {
    Future<List<SyglLab>?> open(
      WidgetTester tester,
      List<SyglLab> labs,
    ) async {
      List<SyglLab>? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                result = await showDialog<List<SyglLab>>(
                  context: ctx,
                  builder: (_) => LabImportDialog(labs: labs),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('默认不勾选，核对后仍可一键全选', (tester) async {
      await open(tester, [
        lab(),
        lab(name: '电路实验', weekday: 4),
      ]);

      final importButton = find.widgetWithText(FilledButton, '导入');
      expect(find.text('0 / 2 门'), findsOneWidget);
      expect(find.textContaining('请核对星期、节次、周次和教室'), findsOneWidget);
      expect(tester.widget<FilledButton>(importButton).onPressed, isNull);

      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2 门'), findsOneWidget);
      await tester.tap(importButton);
      await tester.pumpAndSettle();

      // 结果通过 Navigator.pop 交回，这里断言面板已关闭即可；
      // 「交回了什么」由下一个用例验证勾选与取消。
      expect(find.text('导入实验课'), findsNothing);
    });

    testWidgets('只勾选一门 → 只导入这一门', (tester) async {
      List<SyglLab>? got;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                got = await showDialog<List<SyglLab>>(
                  context: ctx,
                  builder: (_) => LabImportDialog(labs: [
                    lab(),
                    lab(name: '电路实验', weekday: 4),
                  ]),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('大学物理实验'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2 门'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '导入'));
      await tester.pumpAndSettle();

      expect(got, isNotNull);
      expect(got!.length, 1);
      expect(got!.single.name, '大学物理实验');
    });

    testWidgets('统一改教室：条目全改，且周次/节次等字段不丢', (tester) async {
      List<SyglLab>? got;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                got = await showDialog<List<SyglLab>>(
                  context: ctx,
                  builder: (_) => LabImportDialog(labs: [
                    lab(),
                    lab(name: '电路实验', weekday: 4),
                  ]),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 点实验室 chip → 输入新教室 → 应用到全部
      await tester.tap(find.textContaining('基础物理实验室').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '勤学楼 301');
      await tester.tap(find.widgetWithText(FilledButton, '应用到全部'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '导入'));
      await tester.pumpAndSettle();

      expect(got, isNotNull);
      expect(got!.every((l) => l.place == '勤学楼 301'), isTrue);
      // 漏抄字段是这块最容易犯的错：周次丢了会变成整学期都上
      expect(got!.first.weeks, '3-16周');
      expect(got!.first.startSlot, 5);
      expect(got!.first.teacher, '王老师');
    });
  });
}
