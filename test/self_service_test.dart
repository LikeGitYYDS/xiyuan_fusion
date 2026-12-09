import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_self_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(CampusSelfService.resetForTest);
  tearDown(CampusSelfService.resetForTest);

  test('解析运营商绑定结果并脱敏账号', () {
    final operator = CampusSelfOperator.fromJson({
      'operator': '@cmcc',
      'label': '中国移动',
      'account': '10000000001',
      'bound': true,
    });
    expect(operator.bound, isTrue);
    expect(operator.maskedAccount, '100****0001');

    final empty = CampusSelfOperator.fromJson({
      'operator': '@telecom',
      'label': '中国电信',
      'account': '',
    });
    expect(empty.bound, isFalse);
    expect(empty.maskedAccount, '');
  });

  test('解析在线设备（兼容 camel 与源字段名）', () {
    final session = CampusSelfSession.fromJson({
      'sessionId': 's-1',
      'ip': '10.1.2.3',
      'useTime': 3720,
      'downFlow': 2048,
      'upFlow': 1024,
      'terminalType': '#PC',
    });
    expect(session.terminalLabel, '电脑');
    expect(session.useTimeText, '1 小时 2 分钟');
    expect(session.trafficText, '下行 2.0 MB · 上行 1.0 MB');

    final phone = CampusSelfSession.fromJson({
      'sessionId': 's-2',
      'useTimeSeconds': 120,
      'terminalType': 'PHONE-ANDROID',
    });
    expect(phone.terminalLabel, '手机');
    expect(phone.useTimeText, '2 分钟');
  });

  test('解析上网记录时间与时长', () {
    final row = CampusSelfHistoryRow.fromJson({
      'loginAtMs': DateTime(2026, 11, 19, 8, 30).millisecondsSinceEpoch,
      'ip': '10.1.2.3',
      'minutes': 95,
      'flowMb': 12.5,
    });
    expect(row.loginTimeText, '11-19 08:30');
    expect(row.durationText, '1 小时 35 分钟');
    expect(row.flowText, '12.5 MB');
  });

  test('解析账单汇总（大写 summary 键）', () {
    final summary = CampusSelfBillSummary.fromJson({
      'total': 42,
      'summary': {
        'COU': 12,
        'FLOW': 345.6,
        'TIME': 130,
        'COSTMONEY': 1.5,
      },
    });
    expect(summary.total, 42);
    expect(summary.recordCount, 12);
    expect(summary.summaryText, '共 12 条 · 时长 2 小时 10 分钟 · 流量 345.6 MB · 费用 ¥1.50');
  });

  test('查询时发送正确命令并解析结果', () async {
    final commands = <Map<String, dynamic>>[];
    CampusSelfService.debugCall = (command) async {
      commands.add(command);
      switch (command['cmd']) {
        case 'selfBind':
          return {
            'operators': [
              {'operator': '@cmcc', 'label': '中国移动', 'account': '10000000002'}
            ],
          };
        case 'selfOnline':
          return {
            'sessions': [
              {'sessionId': 's-1', 'ip': '10.1.2.3', 'terminalType': '#PC'},
            ],
          };
        case 'selfOffline':
          return {'success': true};
        case 'selfHistory':
          return {'rows': [{'loginTime': 1700000000000, 'time': 30}]};
        default:
          return {'total': 0, 'summary': {}};
      }
    };

    final operators = await CampusSelfService.queryBindStatus(
        account: '20230001', password: 'pwd');
    expect(operators.single.label, '中国移动');
    expect(commands.first['cmd'], 'selfBind');

    final sessions = await CampusSelfService.onlineSessions(
        account: '20230001', password: 'pwd');
    expect(sessions.single.ip, '10.1.2.3');

    final kicked = await CampusSelfService.kickSession(
        account: '20230001', password: 'pwd', sessionId: 's-1');
    expect(kicked, isTrue);
    expect(commands.last['sessionId'], 's-1');

    final history = await CampusSelfService.loginHistory(
        account: '20230001', password: 'pwd');
    expect(history.single.minutes, 30);
  });

  test('账单查询按 YYYY-MM-DD 传日期', () async {
    Map<String, dynamic>? last;
    CampusSelfService.debugCall = (command) async {
      last = command;
      return {'total': 3, 'summary': {'COU': 3, 'FLOW': 1, 'TIME': 2, 'COSTMONEY': 0}};
    };
    final summary = await CampusSelfService.billSummary(
        account: '20230001',
        password: 'pwd',
        start: DateTime(2026, 11, 1),
        end: DateTime(2026, 11, 30));
    expect(last?['cmd'], 'selfBill');
    expect(last?['startDate'], '2026-11-01');
    expect(last?['endDate'], '2026-11-30');
    expect(summary.total, 3);
  });

  test('缺少学号或密码时本地校验先失败', () async {
    await expectLater(
      CampusSelfService.queryBindStatus(account: '', password: 'pwd'),
      throwsA(isA<StateError>().having(
          (error) => error.message, 'message', contains('请先填写学号'))),
    );
    await expectLater(
      CampusSelfService.onlineSessions(account: '20230001', password: ''),
      throwsA(isA<StateError>().having(
          (error) => error.message, 'message', contains('自助服务密码'))),
    );
  });
}
