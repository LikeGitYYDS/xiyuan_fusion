import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';
import 'package:xiyuan_pocket/services/campus_navigation/nav_controller.dart';

import 'campus_nav_test_support.dart';

/// 轨迹回放：与模拟器回放（tools/walk_tracks/*.gpx）同一份数据。
///
/// 这里跑的是 Android Studio 回放要人工确认的四类轨迹：
/// 正常、短时漂移、持续偏航、信号中断。
/// 手机上看到的行为应当与这里一致，否则是平台层（定位源）出了问题，
/// 而不是算法。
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

  test('正常轨迹：走到敏学楼南门，不重算、不误提示', () async {
    final track = WalkTrack.load('walk_normal');
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    h.now = track.startedAt;

    await h.nav.start();
    await h.feed(track);

    expect(h.nav.phase, NavPhase.arrived);
    expect(h.nav.rerouteCount, 0);
    expect(h.nav.progress!.remainingMeters, lessThan(12));
    expect(h.nav.route!.to.name, '敏学楼南门');
  });

  test('短时漂移 12 米：不重算，也别把人当成走错', () async {
    final track = WalkTrack.load('walk_drift');
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    h.now = track.startedAt;

    await h.nav.start();
    var maxLateral = 0.0;
    for (final fix in track.fixes) {
      h.now = fix.timestamp;
      await h.nav.handleFix(fix);
      if (h.nav.progress!.lateralMeters > maxLateral) {
        maxLateral = h.nav.progress!.lateralMeters;
      }
    }

    expect(maxLateral, greaterThan(9), reason: '轨迹确实漂了，不然这条测试没意义');
    expect(h.nav.rerouteCount, 0, reason: '18 米以内不该重算');
    expect(h.nav.phase, NavPhase.arrived);
  });

  test('持续偏航：重算一次并沿实际在走的路继续', () async {
    final track = WalkTrack.load('walk_offroute');
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    h.now = track.startedAt;

    await h.nav.start();
    await h.feed(track);

    expect(h.nav.rerouteCount, 1, reason: '绕过一次就够了，冷却期内不该反复算');
    expect(h.nav.phase, NavPhase.arrived);

    // 新路线从当前位置起算，不再把人拽回图书馆门口。
    final start = h.nav.route!.polyline.first;
    expect(distanceMeters(start, graph.nodes['e_lib']!.point), greaterThan(5));
    // 也不再是原来那串路段。
    expect(h.nav.route!.legEdgeIds, isNot(equals(route.legEdgeIds)));
  });

  test('信号中断 25 秒：恢复后继续跟走，不误判到达', () async {
    final track = WalkTrack.load('walk_signal_loss');
    final h = NavHarness(graph, route);
    addTearDown(h.dispose);
    h.now = track.startedAt;

    await h.nav.start();
    int? arrivedAt;
    for (final fix in track.fixes) {
      h.now = fix.timestamp;
      await h.nav.handleFix(fix);
      if (arrivedAt == null && h.nav.phase == NavPhase.arrived) {
        arrivedAt = fix.timestamp.difference(track.startedAt).inSeconds;
      }
    }

    expect(arrivedAt, isNotNull);
    expect(h.nav.rerouteCount, 0);
    expect(
        arrivedAt!,
        greaterThan(
            (track.fixes.last.timestamp.difference(track.startedAt).inSeconds) *
                0.8),
        reason: '中断恢复不能当成到达');
    expect(h.nav.phase, NavPhase.arrived);
  });
}
