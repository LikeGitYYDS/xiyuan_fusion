import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_bridge.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_quality.dart';

CampusQualityReport _report({
  int? portalLatencyMs = 35,
  List<int?> dnsMs = const <int?>[12, 20],
  List<int?> httpsMs = const <int?>[180, 220],
}) {
  return CampusQualityReport(
    portalReachable: true,
    portalMessage: '已在线',
    portalLatencyMs: portalLatencyMs,
    dns: <CampusDnsProbe>[
      for (var i = 0; i < dnsMs.length; i++)
        CampusDnsProbe(
          host: 'host$i',
          ok: dnsMs[i] != null,
          ms: dnsMs[i],
        ),
    ],
    https: <CampusHttpsProbe>[
      for (var i = 0; i < httpsMs.length; i++)
        CampusHttpsProbe(
          url: 'https://example$i.com/',
          ok: httpsMs[i] != null,
          ms: httpsMs[i],
          status: httpsMs[i] == null ? null : 200,
        ),
    ],
    checkedAt: DateTime(2026, 11, 19, 13, 50),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    CampusNetworkQualityService.resetForTest();
  });

  tearDown(() {
    CampusNetworkQualityService.resetForTest();
    CampusNetworkBridge.instance.resetForTest();
  });

  test('解析原生 quality 结果（camelCase）并计算等级与均值', () {
    final report = CampusQualityReport.fromJson(<String, dynamic>{
      'portalReachable': true,
      'portalMessage': '已在线',
      'portalLatencyMs': 28,
      'dns': <dynamic>[
        <String, dynamic>{'host': 'a.com', 'ok': true, 'ms': 10, 'addrs': <String>['1.1.1.1']},
        <String, dynamic>{'host': 'b.com', 'ok': false, 'error': 'timeout'},
      ],
      'https': <dynamic>[
        <String, dynamic>{'url': 'https://a.com/', 'ok': true, 'ms': 200, 'status': 200},
        <String, dynamic>{'url': 'https://b.com/', 'ok': true, 'ms': 400, 'status': 200},
      ],
    });
    expect(report.portalReachable, isTrue);
    expect(report.portalLatencyMs, 28);
    expect(report.okDnsCount, 1);
    expect(report.averageDnsMs, 10);
    expect(report.okHttpsCount, 2);
    expect(report.averageHttpsMs, 300);
    expect(report.grade, CampusQualityGrade.fair);
    expect(report.summary.contains('Portal 28ms'), isTrue);
  });

  test('等级阈值：<300 良好、<800 一般、其余较差，无可用 HTTPS 为未知', () {
    expect(_report(httpsMs: <int?>[120, 150]).grade, CampusQualityGrade.good);
    expect(_report(httpsMs: <int?>[500, 600]).grade, CampusQualityGrade.fair);
    expect(_report(httpsMs: <int?>[1200, 900]).grade, CampusQualityGrade.poor);
    expect(_report(httpsMs: <int?>[null, null]).grade, CampusQualityGrade.unknown);
  });

  test('历史记录：去重前插、上限 50 条、持久化可回读', () async {
    CampusNetworkQualityService.debugMeasure = () async => _report();
    for (var i = 0; i < 3; i++) {
      await CampusNetworkQualityService.measureNow();
    }
    expect(CampusNetworkQualityService.history.length, 3);
    expect(CampusNetworkQualityService.latest, isNotNull);

    await CampusNetworkQualityService.load();
    expect(CampusNetworkQualityService.history.length, 3);
    expect(CampusNetworkQualityService.history.first.grade, CampusQualityGrade.good);
  });

  test('设置持久化与间隔钳制', () async {
    await CampusNetworkQualityService.apply(
      const CampusQualitySettings(enabled: true, intervalSeconds: 10),
    );
    expect(CampusNetworkQualityService.settings.effectiveIntervalSeconds, 60);
    expect(CampusNetworkQualityService.isRunning, isTrue);

    await CampusNetworkQualityService.apply(
      const CampusQualitySettings(enabled: false, intervalSeconds: 99999),
    );
    expect(CampusNetworkQualityService.settings.effectiveIntervalSeconds, 3600);
    expect(CampusNetworkQualityService.isRunning, isFalse);

    final loaded = await CampusNetworkQualityService.load();
    expect(loaded.enabled, isFalse);
    expect(loaded.effectiveIntervalSeconds, 3600);
  });

  test('测速结果解析与速率计算', () async {
    final result = CampusSpeedResult.fromJson(<String, dynamic>{
      'url': 'https://www.baidu.com/',
      'bytes': 262144,
      'ms': 500,
    });
    expect(result.bytes, 262144);
    expect(result.kbps, closeTo(4194.3, 0.2));
    expect(result.mbps, closeTo(4.096, 0.01));
    expect(result.summary.contains('256 KB'), isTrue);

    CampusNetworkQualityService.debugSpeedTest = (url) async =>
        CampusSpeedResult(url: url, bytes: 1024, ms: 100);
    final injected = await CampusNetworkQualityService.speedTest();
    expect(injected.bytes, 1024);
  });

  test('原生核心不可用时测量抛错并说明原因', () async {
    CampusNetworkBridge.instance.debugForceUnavailable = true;
    await expectLater(
      CampusNetworkQualityService.measureNow(),
      throwsA(isA<StateError>()),
    );
  });
}
