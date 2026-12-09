import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_auto_reconnect.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    CampusAutoReconnect.resetForTest();
  });

  tearDown(() => CampusAutoReconnect.resetForTest());

  CampusNetworkSnapshot snap(CampusNetStatus status, {String message = ''}) =>
      CampusNetworkSnapshot(status: status, message: message);

  test('检测间隔会被夹到 60 秒 ~ 1 小时', () {
    expect(
        const AutoReconnectSettings(intervalSeconds: 10).effectiveIntervalSeconds,
        AutoReconnectSettings.minIntervalSeconds);
    expect(
        const AutoReconnectSettings(intervalSeconds: 99999)
            .effectiveIntervalSeconds,
        AutoReconnectSettings.maxIntervalSeconds);
    expect(const AutoReconnectSettings(intervalSeconds: 300)
        .effectiveIntervalSeconds, 300);
  });

  test('设置持久化后可恢复', () async {
    await CampusAutoReconnect.apply(const AutoReconnectSettings(
        enabled: true, intervalSeconds: 300, onlyWhenCaptive: false));
    expect(CampusAutoReconnect.settings.enabled, isTrue);

    CampusAutoReconnect.resetForTest();
    final loaded = await CampusAutoReconnect.load();
    expect(loaded.enabled, isTrue);
    expect(loaded.intervalSeconds, 300);
    expect(loaded.onlyWhenCaptive, isFalse);
  });

  test('原生核心不可用时给出明确原因且不误报成功', () async {
    CampusAutoReconnect.debugNativeAvailable = false;
    CampusAutoReconnect.debugDetect = () async => snap(CampusNetStatus.captive);
    final state = await CampusAutoReconnect.runOnce(manual: true);
    expect(state.lastSuccess, isFalse);
    expect(state.lastMessage, contains('原生校园网核心不可用'));
    expect(state.consecutiveFailures, 1);
  });

  test('已在线时不重复登录', () async {
    CampusAutoReconnect.debugNativeAvailable = true;
    CampusAutoReconnect.debugDetect =
        () async => snap(CampusNetStatus.online, message: '已在线');
    var loginCalls = 0;
    CampusAutoReconnect.debugLogin = (u, p, o) async {
      loginCalls++;
      return const CampusLoginResult(success: true, message: '登录成功');
    };
    final state = await CampusAutoReconnect.runOnce(manual: true);
    expect(state.lastSuccess, isTrue);
    expect(state.lastMessage, contains('已在线'));
    expect(loginCalls, 0);
  });

  test('非校园网且仅未认证时重试：跳过并记录原因', () async {
    CampusAutoReconnect.debugNativeAvailable = true;
    CampusAutoReconnect.debugDetect =
        () async => snap(CampusNetStatus.offCampus, message: '不在校园网');
    final state = await CampusAutoReconnect.runOnce(manual: true);
    expect(state.lastSuccess, isTrue);
    expect(state.lastMessage, contains('未尝试登录'));
  });

  test('未认证时用保存的账号自动登录成功', () async {
    CampusAutoReconnect.debugNativeAvailable = true;
    CampusAutoReconnect.debugDetect =
        () async => snap(CampusNetStatus.captive, message: '未认证');
    CampusAutoReconnect.debugCredentials = ('20230001', 'pwd', '@cmcc');
    String? seenUser;
    String? seenOperator;
    CampusAutoReconnect.debugLogin = (u, p, o) async {
      seenUser = u;
      seenOperator = o;
      expect(p, 'pwd');
      return const CampusLoginResult(success: true, message: '登录成功');
    };
    final state = await CampusAutoReconnect.runOnce(manual: true);
    expect(state.lastSuccess, isTrue);
    expect(state.lastMessage, contains('自动重新登录'));
    expect(seenUser, '20230001');
    expect(seenOperator, '@cmcc');
    expect(state.consecutiveFailures, 0);
  });

  test('自动登录失败会累计失败次数并退避', () async {
    CampusAutoReconnect.debugNativeAvailable = true;
    CampusAutoReconnect.debugDetect =
        () async => snap(CampusNetStatus.captive, message: '未认证');
    CampusAutoReconnect.debugCredentials = ('20230001', 'pwd', '');
    CampusAutoReconnect.debugLogin = (u, p, o) async =>
        CampusLoginResult.failure('密码错误', code: 'ac_auth_failed');
    final state = await CampusAutoReconnect.runOnce(manual: true);
    expect(state.lastSuccess, isFalse);
    expect(state.consecutiveFailures, 1);
    expect(state.nextAttemptAt, isNotNull);
    expect(state.lastMessage, '密码错误');
  });
}
