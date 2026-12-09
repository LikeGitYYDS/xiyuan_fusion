import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';
import 'package:xiyuan_pocket/services/campus_navigation/route_progress.dart';

import 'campus_nav_test_support.dart';

/// 行走进度：第几条指引、到下一个动作多远、还剩多少。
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

  test('刚出发：停在第一条指引，剩余等于全程', () {
    final progress = NavProgress(route);

    expect(progress.stepIndex, 0);
    expect(progress.currentStep!.turn, CampusTurn.depart);
    expect(progress.remainingMeters, closeTo(route.distanceMeters, 0.5));
    expect(
      progress.distanceToNextAction,
      closeTo(route.steps.first.meters, 0.5),
    );
  });

  test('走到第二段：指引跟着换，剩余按里程递减', () {
    final progress = NavProgress(route);
    final firstLeg = route.steps.first.meters;

    progress.seek(firstLeg + 10);

    expect(progress.stepIndex, 1);
    expect(progress.remainingMeters,
        closeTo(route.distanceMeters - firstLeg - 10, 1));
    expect(
      progress.distanceToNextAction,
      closeTo(route.steps[1].meters - 10, 1),
    );
  });

  test('最后一段：onFinalLeg 为真，到动作点距离为 0', () {
    final progress = NavProgress(route)..seek(route.distanceMeters - 8);

    expect(progress.onFinalLeg, isTrue);
    expect(progress.nextStep!.turn, CampusTurn.arrive);
    expect(progress.distanceToNextAction, closeTo(8, 0.5));
    expect(progress.remainingMeters, closeTo(8, 0.5));
  });

  test('喂真实坐标：沿路里程与横向偏离同时更新', () {
    final progress = NavProgress(route)..seek(60);
    final onRoute = progress.geometry.pointAt(60);

    progress.update(onRoute);
    expect(progress.alongMeters, closeTo(60, 1));
    expect(progress.lateralMeters, lessThan(1));

    // 往北偏 15 米
    final off = LatLng(
      onRoute.latitude + 15 / 111320.0,
      onRoute.longitude,
    );
    progress.update(off);
    expect(progress.lateralMeters, closeTo(15, 1.5));
    expect(progress.rawFix, off);
    // 吸附点仍在路线上，不跟着 GPS 飘出去。
    expect(distanceMeters(progress.snappedPoint, onRoute), lessThan(1));
  });

  test('绕回到已走过的路段：里程可以回退，但不会跳到别的路', () {
    final progress = NavProgress(route)..seek(120);
    progress.update(progress.geometry.pointAt(120));
    expect(progress.alongMeters, closeTo(120, 1));

    progress.update(progress.geometry.pointAt(40));
    expect(progress.alongMeters, closeTo(40, 1));
    expect(progress.remainingMeters, closeTo(route.distanceMeters - 40, 1));
  });
}
