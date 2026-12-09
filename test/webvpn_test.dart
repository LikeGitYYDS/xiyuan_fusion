import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_webvpn.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    CampusWebVpnService.resetForTest();
  });

  tearDown(() {
    CampusWebVpnService.resetForTest();
  });

  test('WebVPN 状态解析兼容 camelCase 与 snake_case', () {
    final camel = CampusWebVpnStatus.fromJson({
      'loggedIn': true,
      'gateway': CampusWebVpnService.gateway,
      'message': 'WebVPN 会话有效',
    });
    expect(camel.loggedIn, isTrue);
    expect(camel.label, '已登录 WebVPN');
    expect(camel.message, 'WebVPN 会话有效');

    final snake = CampusWebVpnStatus.fromJson({'logged_in': false, 'message': '未登录 WebVPN'});
    expect(snake.loggedIn, isFalse);
    expect(snake.gateway, CampusWebVpnService.gateway);
    expect(snake.label, '未登录 WebVPN');
  });

  test('登录成功记录 vpnLogin 命令并保存账号', () async {
    final calls = <Map<String, dynamic>>[];
    CampusWebVpnService.debugCall = (cmd) async {
      calls.add(cmd);
      return <String, dynamic>{'loggedIn': true, 'message': 'WebVPN 登录成功'};
    };
    final result = await CampusWebVpnService.login(
      username: '20230001',
      password: 'secret',
      remember: true,
    );
    expect(result.success, isTrue);
    expect(result.message, 'WebVPN 登录成功');
    expect(calls.single['cmd'], 'vpnLogin');
    expect(calls.single['vpnUser'], '20230001');
    expect(calls.single['vpnPassword'], 'secret');
    expect(await CampusWebVpnService.loadUsername(), '20230001');
  });

  test('登录失败保留服务端原因', () async {
    CampusWebVpnService.debugCall = (cmd) async =>
        <String, dynamic>{'loggedIn': false, 'message': '账号或密码错误'};
    final result = await CampusWebVpnService.login(
      username: '20230001',
      password: 'bad',
    );
    expect(result.success, isFalse);
    expect(result.message, '账号或密码错误');
    expect(result.code, 'webvpn_failed');
  });

  test('缺少账号或密码时本地先拒绝', () async {
    expect(() => CampusWebVpnService.login(username: '', password: 'x'),
        throwsA(isA<StateError>()));
    expect(() => CampusWebVpnService.login(username: '2023', password: ''),
        throwsA(isA<StateError>()));
  });

  test('状态查询与注销走对应命令', () async {
    final calls = <String>[];
    CampusWebVpnService.debugCall = (cmd) async {
      calls.add(cmd['cmd'].toString());
      if (cmd['cmd'] == 'vpnStatus') {
        return <String, dynamic>{'loggedIn': true, 'message': 'WebVPN 会话有效'};
      }
      return <String, dynamic>{'loggedIn': false};
    };
    final status = await CampusWebVpnService.status();
    expect(status.loggedIn, isTrue);
    expect(await CampusWebVpnService.logout(), isTrue);
    expect(calls, ['vpnStatus', 'vpnLogout']);
  });

  test('URL 包装成功并拒绝非法地址', () async {
    CampusWebVpnService.debugCall = (cmd) async {
      expect(cmd['cmd'], 'vpnWrapUrl');
      expect(cmd['url'], 'http://10.1.80.200:8080/Self');
      return <String, dynamic>{
        'wrappedUrl': 'https://webvpn.cwxu.edu.cn/http-8080/abc/Self',
      };
    };
    final wrapped = await CampusWebVpnService.wrapUrl('http://10.1.80.200:8080/Self');
    expect(wrapped, startsWith('https://webvpn.cwxu.edu.cn/'));
    expect(() => CampusWebVpnService.wrapUrl('ftp://example.com/x'),
        throwsA(isA<StateError>()));
    expect(() => CampusWebVpnService.wrapUrl('  '), throwsA(isA<StateError>()));
  });

  test('原生核心不可用时登录返回 native_error', () async {
    CampusWebVpnService.debugCall = (cmd) async {
      throw StateError('需要原生校园网核心');
    };
    final result = await CampusWebVpnService.login(
      username: '20230001',
      password: 'x',
    );
    expect(result.success, isFalse);
    expect(result.code, 'native_error');
    expect(result.message, contains('需要原生校园网核心'));
  });
}