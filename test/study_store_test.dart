import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/study_models.dart';
import 'package:xiyuan_pocket/services/study_store.dart';

/// 「我的学业」本地缓存的三条规矩（每条都对应一个真实踩过的坑）：
///
/// 1. 空档案不写 —— 教务维护时返回空结构，照写就会把已有数据抹掉；
/// 2. 「暂未配置」可以写 —— 那是确定结论，值得缓存免得每次白等；
/// 3. 但**降级态不许覆盖已有完整档案** —— 一次瞬时失败不该让 135 门课消失。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  StudyArchive fullArchive() => StudyArchive(
        mode: StudyMode.full,
        blocks: [
          StudyBlock(
            id: 'b1',
            name: '通识（必）',
            requiredCredits: 165,
            earnedCredits: 40,
            courses: const [
              StudyCourse(
                courseNo: 'K001',
                name: '高等数学',
                credits: 6,
                hours: '讲课(6.0)',
                nature: '必修',
                category: '通识（必）',
                state: StudyState.passed,
                score: '92',
              ),
            ],
          ),
        ],
        studentName: '丁禹文',
        major: '2025交通运输',
        gradeYear: '2025',
        gpa: 3.04,
        totalCourses: 135,
        passedCourses: 18,
        requiredCredits: 165,
        earnedCredits: 40,
        fetchedAt: DateTime(2026, 11, 20, 10, 30),
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('空档案不写缓存', () async {
    final empty = StudyArchive(mode: StudyMode.full, blocks: const []);
    expect(await StudyStore.save(empty), isFalse);
    expect(await StudyStore.load(), isNull);
  });

  test('完整档案能写能读，字段往返不丢', () async {
    expect(await StudyStore.save(fullArchive()), isTrue);

    final loaded = await StudyStore.load();
    expect(loaded, isNotNull);
    expect(loaded!.gpa, 3.04);
    expect(loaded.studentName, '丁禹文');
    expect(loaded.blocks.single.name, '通识（必）');
    expect(loaded.blocks.single.courses.single.name, '高等数学');
    expect(loaded.blocks.single.courses.single.state, StudyState.passed);

    final at = await StudyStore.loadUpdatedAt();
    expect(at, isNotNull);
    expect(await StudyStore.isFresh(), isTrue);
  });

  test('「教务暂未配置」可以写（没有完整档案时）', () async {
    expect(await StudyStore.save(StudyArchive.unconfigured()), isTrue);
    final loaded = await StudyStore.load();
    expect(loaded!.isUnconfigured, isTrue);
    expect(loaded.notice, isNotEmpty);
  });

  test('降级态不覆盖已有的完整档案，只记一次失败时刻', () async {
    await StudyStore.save(fullArchive());
    expect(await StudyStore.save(StudyArchive.unconfigured()), isFalse);

    final loaded = await StudyStore.load();
    expect(loaded!.mode, StudyMode.full, reason: '一次抓取失败不该抹掉已有档案');
    expect(loaded.blocks, isNotEmpty);
    expect(await StudyStore.loadLastFailedAt(), isNotNull);
  });

  test('缓存超过 24 小时不再新鲜', () async {
    await StudyStore.save(fullArchive());
    final stale = DateTime.now().subtract(const Duration(hours: 25));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('study_archive_at_v1', stale.toIso8601String());
    expect(await StudyStore.isFresh(), isFalse);
  });

  test('坏数据不抛异常，按「没有缓存」处理', () async {
    SharedPreferences.setMockInitialValues({'study_archive_v1': '{not json'});
    expect(await StudyStore.load(), isNull);
    expect(await StudyStore.isFresh(), isFalse);
  });

  test('clear 清掉档案与时间戳', () async {
    await StudyStore.save(fullArchive());
    await StudyStore.clear();
    expect(await StudyStore.load(), isNull);
    expect(await StudyStore.loadUpdatedAt(), isNull);
  });

  test('缓存体积可控：JSON 里只留展示必需的 15 个课程字段', () async {
    await StudyStore.save(fullArchive());
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('study_archive_v1')!;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final block = (map['blocks'] as List).first as Map<String, dynamic>;
    final course = (block['courses'] as List).first as Map<String, dynamic>;
    expect(course.keys.length, 15);
    expect(course['name'], '高等数学');
  });
}
