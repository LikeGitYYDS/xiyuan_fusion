import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/models/course_model.dart';
import 'package:xiyuan_pocket/models/study_models.dart';
import 'package:xiyuan_pocket/services/academic_session.dart';
import 'package:xiyuan_pocket/services/campus/campus_store.dart';
import 'package:xiyuan_pocket/services/campus/campus_wallet.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';
import 'package:xiyuan_pocket/services/data_wipe.dart';
import 'package:xiyuan_pocket/services/exam_storage.dart';
import 'package:xiyuan_pocket/services/storage_service.dart';
import 'package:xiyuan_pocket/services/study_store.dart';
import 'package:xiyuan_pocket/services/textbook_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const archive = StudyArchive(
    mode: StudyMode.full,
    studentName: '测试同学 A',
    blocks: [StudyBlock(id: 'demo', name: '测试课程组', courses: [])],
  );
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'campus_net_active_account': 'network-profile',
      'school_notice_list_cache': 'public-news',
    });
    FlutterSecureStorage.setMockInitialValues({});
    // 退出账号会顺带清掉当前空间的 OCS 数据，需要 path_provider 的目录。
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
  });

  test('退出 A 后重新绑定 B，课表、备份、学业档案和会话均不可见', () async {
    await StorageService.saveUserConfig(
        const UserConfig(username: 'A', password: 'demo-a'));
    const course = Course(
        id: 'demo-a',
        name: 'A 的课',
        weekday: 1,
        startSlot: 1,
        endSlot: 2,
        colorValue: 0xFFD2E5F8);
    await CourseStorage.saveCourses([course]);
    await CourseStorage.saveCourses([course.copyWith(name: 'A 的新课')]);
    await StudyStore.save(archive);
    await ExamStorage.saveExams([
      {'name': 'A 的考试'}
    ], semester: 'test');
    await TextbookStorage.saveBooks([
      {'name': 'A 的教材'}
    ], semester: 'test');
    await CampusStore.saveSession('A', {'session': 'offline-test'});
    await StorageService.saveCardBalanceCache(42.5);
    final dorm = DormRoom(CampusWallet.buildings.first, '301');
    await dorm.save();
    await CampusWallet.saveElectricityCache(
        dorm, const DormElectricity(yuan: 8.5, kwh: null));
    expect(DormRoom.current.value, dorm);
    expect((await CampusWallet.loadElectricityCache(dorm))?.info.yuan, 8.5);
    expect((await StorageService.loadCardBalanceCache())?.balance, 42.5);
    expect(
        await CampusStore.loadFreshSession('A'), {'session': 'offline-test'});
    expect(await CampusStore.loadFreshSession('B'), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('course_tables_v2_bak'), isTrue);
    expect((await StudyStore.load())?.studentName, '测试同学 A');
    await expectLater(
        StorageService.saveUserConfig(const UserConfig(username: 'B')),
        throwsStateError);
    expect((await StorageService.loadUserConfig()).username, 'A');

    await DataWipe.wipeAll();
    expect(DormRoom.current.value, isNull);
    expect(
        prefs
            .getKeys()
            .any((key) => key.startsWith(CampusWallet.electricityCachePrefix)),
        isFalse);
    expect((await StorageService.loadUserConfig()).username, isEmpty);
    expect(
        await const FlutterSecureStorage().read(key: 'secure_school_password'),
        isNull);
    await StorageService.saveUserConfig(
        const UserConfig(username: 'B', password: 'demo-b'));
    expect(await CourseStorage.loadCourses(), isEmpty);
    expect(await StorageService.loadCardBalanceCache(), isNull);
    expect(prefs.containsKey('course_tables_v2_bak'), isFalse);
    expect(await StudyStore.load(), isNull);
    expect(await ExamStorage.loadExams(), isEmpty);
    expect(await TextbookStorage.loadBooks(), isEmpty);
    expect(await CampusStore.loadFreshSession('A'), isNull);
    expect(await CampusStore.loadFreshSession('B'), isNull);
    expect(prefs.getString('campus_net_active_account'), 'network-profile');
    expect(prefs.getString('school_notice_list_cache'), 'public-news');
  });

  test('退出后到达的请求结果不能覆盖 B 的本地数据', () async {
    final response = Completer<StudyArchive>();
    final fromA =
        AcademicSession().run(() => response.future).then(StudyStore.save);
    await DataWipe.wipeAll();
    await StorageService.saveUserConfig(const UserConfig(username: 'B'));
    final rejected = expectLater(fromA, throwsStateError);
    response.complete(archive);
    await rejected;
    expect(await StudyStore.load(), isNull);
    expect(await StudyStore.save(archive), isTrue);
  });

  test('清理会等待已开始的本地写入', () async {
    final prefs = await SharedPreferences.getInstance();
    final finish = Completer<void>();
    final write = AcademicSession.write(() async {
      await finish.future;
      await prefs.setString('study_archive_v1', 'partial');
    });
    final logout = DataWipe.wipeAll();
    await expectLater(AcademicSession().run(() async => 1), throwsStateError);
    finish.complete();
    await write;
    await logout;
    expect(prefs.containsKey('study_archive_v1'), isFalse);
  });

  test('系统凭据存储删除失败时保留绑定，恢复后可以再次退出', () async {
    await StorageService.saveUserConfig(const UserConfig(username: 'A'));
    final vault = {'secure_school_password': 'demo-a'};
    FlutterSecureStorage.setMockInitialValues(Map.unmodifiable(vault));
    await expectLater(DataWipe.wipeAll(), throwsUnsupportedError);
    expect((await StorageService.loadUserConfig()).username, 'A');
    FlutterSecureStorage.setMockInitialValues(vault);
    await DataWipe.wipeAll();
    expect((await StorageService.loadUserConfig()).username, isEmpty);
    expect(vault, isEmpty);
    expect(AcademicSession().isCurrent, isTrue);
  });
}
