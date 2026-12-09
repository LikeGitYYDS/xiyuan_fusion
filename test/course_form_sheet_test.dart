import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/pages/course/course_form_sheet.dart';

void main() {
  for (final (type, originalWeeks, savedWeeks) in [
    (CourseWeekType.odd, '5-11周（单）', '5-11周（单）'),
    (CourseWeekType.even, '18-24周（双）', '18-24周（双）'),
    (CourseWeekType.odd, '', '1-$kMaxCourseWeeks周(单)'),
    (CourseWeekType.even, '  ', '1-$kMaxCourseWeeks周(双)'),
  ]) {
    testWidgets('编辑${type.label}课程「$originalWeeks」时保存 $savedWeeks', (tester) async {
      final course = Course(
        id: 'course-1',
        name: '大学物理',
        weekday: 3,
        startSlot: 1,
        endSlot: 2,
        weeks: originalWeeks,
        weekType: type,
        colorValue: 0xFFD2E5F8,
      );
      Course? saved;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) {
            return TextButton(
              onPressed: () => showCourseFormSheet(
                context,
                course: course,
                onSave: (value) => saved = value,
                onDelete: (_) {},
              ),
              child: const Text('编辑'),
            );
          }),
        ),
      ));

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('上课周数：$savedWeeks'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '大学物理实验');
      final save = find.widgetWithText(ElevatedButton, '保存');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));

      expect(saved?.name, '大学物理实验');
      expect(saved?.weeks, savedWeeks);
      for (var week = 1; week <= kMaxCourseWeeks; week++) {
        expect(saved!.isActiveOnWeek(week), course.isActiveOnWeek(week));
      }
      expect(saved?.weekType, type);
    });
  }
}
