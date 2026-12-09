import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_types.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_schedule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    CampusScheduleService.resetForTest();
  });

  tearDown(() => CampusScheduleService.resetForTest());

  CampusScheduleRule rule({
    int hour = 7,
    int minute = 30,
    Set<int> weekdays = const {1, 2, 3, 4, 5},
    CampusScheduleAction action = CampusScheduleAction.login,
    bool enabled = true,
  }) =>
      CampusScheduleRule(
        id: 'r1',
        action: action,
        hour: hour,
        minute: minute,
        weekdays: weekdays,
        enabled: enabled,
      );

  test('到点判定：星期与时分同时匹配才触发', () {
    final r = rule(hour: 7, minute: 30, weekdays: const {4});
    // 2026-11-19 是周四
    expect(r.isDue(DateTime(2026, 11, 19, 7, 30)), isTrue);
    expect(r.isDue(DateTime(2026, 11, 19, 7, 31)), isFalse);
    expect(r.isDue(DateTime(2026, 11, 20, 7, 30)), isFalse);
    expect(rule(enabled: false, hour: 7, minute: 30).isDue(
            DateTime(2026, 11, 19, 7, 30)),
        isFalse);
  });

  test('星期文案与摘要', () {
    expect(rule(weekdays: const {1, 2, 3, 4, 5, 6, 7}).weekdayText, '每天');
    expect(rule(weekdays: const {1, 2, 3, 4, 5}).weekdayText, '工作日');
    expect(rule(weekdays: const {6, 7}).weekdayText, '周末');
    expect(rule(weekdays: const {1, 3}).weekdayText, '周一、周三');
    expect(rule().timeText, '07:30');
    expect(rule().summary, contains('自动登录'));
    expect(rule(action: CampusScheduleAction.logout).summary, contains('自动注销'));
  });

  test('JSON 往返保留字段，坏星期被忽略', () {
    final json = rule(weekdays: const {1, 3}, enabled: false).toJson();
    final back = CampusScheduleRule.fromJson(json);
    expect(back.id, 'r1');
    expect(back.weekdays, {1, 3});
    expect(back.enabled, isFalse);
    expect(back.action, CampusScheduleAction.login);
    final bad = CampusScheduleRule.fromJson(
        <String, dynamic>{'hour': 99, 'weekdays': <dynamic>[9, 2, 'x']});
    expect(bad.hour, 23);
    expect(bad.weekdays, {2});
  });

  test('规则可持久化、排序与删除', () async {
    await CampusScheduleService.upsert(rule(hour: 9, minute: 0));
    await CampusScheduleService.upsert(
        rule(hour: 7, minute: 15).copyWith(action: CampusScheduleAction.logout));
    // 同 id 视为更新而不是新增
    await CampusScheduleService.upsert(rule(hour: 7, minute: 15));
    expect(CampusScheduleService.rules.length, 1);

    final second = CampusScheduleRule(
      id: 'r2',
      action: CampusScheduleAction.login,
      hour: 9,
      minute: 0,
      weekdays: const {1, 2, 3, 4, 5},
    );
    await CampusScheduleService.upsert(second);
    expect(CampusScheduleService.rules.map((r) => r.id).toList(), ['r1', 'r2']);

    CampusScheduleService.resetForTest();
    final loaded = await CampusScheduleService.load();
    expect(loaded.length, 2);
    expect(loaded.first.hour, 7);

    await CampusScheduleService.remove('r1');
    expect(CampusScheduleService.rules.map((r) => r.id).toList(), ['r2']);
  });

  test('checkNow 执行到点规则且同一分钟不重复执行', () async {
    await CampusScheduleService.upsert(rule(
      hour: 7,
      minute: 30,
      weekdays: const {4},
    ));
    var calls = 0;
    CampusScheduleService.debugExecute = (r) async {
      calls++;
      return const CampusLoginResult(success: true, message: '登录成功');
    };
    final now = DateTime(2026, 11, 19, 7, 30);
    await CampusScheduleService.checkNow(now: now);
    expect(calls, 1);
    expect(CampusScheduleService.lastRun?.success, isTrue);
    expect(CampusScheduleService.lastRun?.message, '登录成功');

    // 同一分钟再次轮询：已有当日执行记录，不重复执行
    await CampusScheduleService.checkNow(
        now: now.add(const Duration(seconds: 30)));
    expect(calls, 1);
  });

  test('checkNow 跳过未到点或未启用的规则', () async {
    await CampusScheduleService.upsert(rule(hour: 7, minute: 30, weekdays: const {4}));
    await CampusScheduleService.upsert(
        rule(hour: 8, minute: 0, weekdays: const {4}, enabled: false));
    var calls = 0;
    CampusScheduleService.debugExecute = (r) async {
      calls++;
      return const CampusLoginResult(success: true, message: 'ok');
    };
    await CampusScheduleService.checkNow(now: DateTime(2026, 11, 19, 7, 31));
    expect(calls, 0);
    await CampusScheduleService.checkNow(now: DateTime(2026, 11, 20, 7, 30));
    expect(calls, 0);
    await CampusScheduleService.checkNow(now: DateTime(2026, 11, 19, 8, 0));
    expect(calls, 0);
  });

  test('执行失败会记录失败结果', () async {
    await CampusScheduleService.upsert(rule(hour: 22, minute: 0, weekdays: const {4}));
    CampusScheduleService.debugExecute = (r) async =>
        CampusLoginResult.failure('密码错误', code: 'ac_auth_failed');
    await CampusScheduleService.checkNow(now: DateTime(2026, 11, 19, 22, 0));
    expect(CampusScheduleService.lastRun?.success, isFalse);
    expect(CampusScheduleService.lastRun?.message, '密码错误');
  });
}