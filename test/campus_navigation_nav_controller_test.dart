import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';
import 'package:xiyuan_pocket/services/campus_navigation/location_source.dart';
import 'package:xiyuan_pocket/services/campus_navigation/nav_controller.dart';

import 'campus_nav_test_support.dart';

/// 导航控制器：权限、样本过滤、到达判定、订阅生命周期。
///
/// 订阅这条是硬指标——「锁屏再返回后只有一个定位订阅」，
/// 所以要像查内存泄漏一样数监听者数量。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CampusGraphData graph;
  late CampusRoute route;

  setUpAll(() async {
    final raw = await loadSyntheticCampusGraph();
    graph = CampusGraphData.parse(raw);
    route = CampusRouter(graph)
        .route(fromNodeId: 'e_lib', toNodeId: 'e_minxue')
        .route!;
  });

  test('订阅生命周期：开始 1 个 → 切后台 0 个 → 回前台 1 个 → 结束 0 个', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);

    final result = await h.nav.start();
    expect(result.started, isTrue);
    expect(h.source.activeListeners, 1);
    expect(h.nav.phase, NavPhase.acquiring);

    await h.nav.suspendForBackground();
    expect(h.source.activeListeners, 0, reason: '后台不该继续收位置');
    expect(h.nav.hasSubscription, isFalse);
    expect(h.nav.backgrounded, isTrue);

    await h.nav.resumeFromBackground();
    expect(h.source.activeListeners, 1);
    expect(h.source.watchCalls, 2, reason: '恢复要重新订阅，不是复用旧的');

    h.nav.stop();
    expect(h.source.activeListeners, 0);
    expect(h.nav.phase, NavPhase.ended);
  });

  test('权限被永久拒绝：不订阅，提示去系统设置', () async {
    final h =
        NavHarness(graph, route, state: CampusLocationState.deniedForever);
    addTearDown(h.dispose);

    final result = await h.nav.start();

    expect(result.started, isFalse);
    expect(h.nav.hasSubscription, isFalse);
    expect(h.nav.phase, NavPhase.ended);
    expect(h.nav.notice, contains('设置'));
  });

  test('系统定位开关关闭：给独立文案，不当作权限拒绝', () async {
    final h = NavHarness(graph, route, state: CampusLocationState.serviceOff);
    addTearDown(h.dispose);

    final result = await h.nav.start();

    expect(result.state, CampusLocationState.serviceOff);
    expect(h.nav.notice, contains('定位服务'));
  });

  test('只在 Windows/桌面：不支持定位时提示可用手选起点', () async {
    final h = NavHarness(graph, route, state: CampusLocationState.unsupported);
    addTearDown(h.dispose);

    final result = await h.nav.start();

    expect(result.started, isFalse);
    expect(h.nav.notice, contains('手选起点'));
  });

  test('过期样本：不推进进度，等下一帧', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    await h.nav.start();

    h.now = DateTime(2026, 11, 22, 8, 0, 30);
    await h.nav.handleFix(CampusFix(
      point: route.polyline.first,
      accuracy: 6,
      timestamp: DateTime(2026, 11, 22, 8, 0, 0),
    ));

    expect(h.nav.phase, NavPhase.acquiring);
    expect(h.nav.notice, contains('旧位置'));
  });

  test('精度差于阈值的样本不推进进度', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    await h.nav.start();

    await h.nav.handleFix(CampusFix(
      point: route.polyline.first,
      accuracy: 6,
      timestamp: h.now,
    ));
    expect(h.nav.phase, NavPhase.walking);
    final along = h.nav.progress!.alongMeters;

    final far = h.nav.progress!.geometry.pointAt(along + 60);
    await h.nav.handleFix(CampusFix(
      point: far,
      accuracy: 40,
      timestamp: h.now,
    ));

    expect(h.nav.progress!.alongMeters, closeTo(along, 0.5));
    expect(h.nav.notice, contains('精度'));
  });

  test('到达判定：连续两帧、精度达标才提示到达', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    await h.nav.start();
    await h.nav.handleFix(CampusFix(
      point: route.polyline.first,
      accuracy: 6,
      timestamp: h.now,
    ));

    final near = h.nav.progress!.geometry.pointAt(route.distanceMeters - 6);

    await h.nav
        .handleFix(CampusFix(point: near, accuracy: 8, timestamp: h.now));
    expect(h.nav.phase, NavPhase.walking, reason: '只满足一次，不能报到达');

    await h.nav
        .handleFix(CampusFix(point: near, accuracy: 15, timestamp: h.now));
    expect(h.nav.phase, NavPhase.walking, reason: '精度不够，计数要清零');

    await h.nav
        .handleFix(CampusFix(point: near, accuracy: 8, timestamp: h.now));
    expect(h.nav.phase, NavPhase.walking);

    await h.nav.handleFix(
        CampusFix(point: route.polyline.last, accuracy: 8, timestamp: h.now));
    expect(h.nav.phase, NavPhase.arrived);
    expect(h.nav.hasSubscription, isFalse, reason: '到达后不该继续收位置');
  });

  test('从路中间开始：首帧投影吸附，不触发重算', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    await h.nav.start();

    final mid = h.nav.progress!.geometry.pointAt(120);
    await h.nav.handleFix(CampusFix(point: mid, accuracy: 6, timestamp: h.now));

    expect(h.nav.phase, NavPhase.walking);
    expect(h.nav.rerouteCount, 0);
    expect(h.nav.progress!.alongMeters, closeTo(120, 1));
  });

  test('换终点：旧进度作废，重新等定位', () async {
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    await h.nav.start();
    await h.nav.handleFix(CampusFix(
      point: h.nav.progress!.geometry.pointAt(90),
      accuracy: 6,
      timestamp: h.now,
    ));
    expect(h.nav.progress!.alongMeters, greaterThan(80));

    final other = CampusRouter(graph)
        .route(fromNodeId: 'e_lib', toNodeId: 'e_minxue_n')
        .route!;
    h.nav.replaceRoute(other);

    expect(h.nav.route!.to.nodeId, 'e_minxue_n');
    expect(h.nav.progress!.alongMeters, 0);
    expect(h.nav.progress!.remainingMeters, closeTo(other.distanceMeters, 0.5));
    expect(h.nav.phase, NavPhase.acquiring);
  });
}
