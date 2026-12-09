import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/pages/tools/campus_scene.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';

/// 相机的「先求视野、后有尺寸」问题。
///
/// 路网缓存命中时，页面在首帧之前就把数据加载完并求好了视野；那时相机还不知道
/// 自己要画多大，如果直接把请求丢掉，相机会停在原点、2 m/px——整座校园被推到
/// 屏幕外几千公里，用户看到的是一块纯色。这里钉住「请求不会丢」。
void main() {
  const bounds = CampusBounds(31.5850, 31.5950, 120.4520, 120.4640);

  testWidgets('捏合每帧只应用新增的倍率，手指停住时缩放稳定', (tester) async {
    final camera = CampusCamera(origin: const LatLng(31.59, 120.458));
    addTearDown(camera.dispose);
    final graph = CampusGraphData(
      schemaVersion: 1,
      dataVersion: 'test',
      surveyedOn: null,
      places: {},
      nodes: {},
      edges: {},
    );
    await tester.pumpWidget(MaterialApp(
      home: CampusScene(graph: graph, camera: camera, isDark: false),
    ));
    final detector = tester.widget<GestureDetector>(find.descendant(
      of: find.byType(CampusScene),
      matching: find.byType(GestureDetector),
    ));
    detector.onScaleStart!(ScaleStartDetails(pointerCount: 2));
    for (final scale in [1.1, 1.2, 1.3, 1.3, 1.3]) {
      detector.onScaleUpdate!(ScaleUpdateDetails(
        scale: scale,
        pointerCount: 2,
        localFocalPoint: const Offset(200, 200),
      ));
    }
    expect(camera.scale, closeTo(0.604, 0.002));
  });

  test('尺寸未知时求视野不生效，但 resize 之后自动补上', () {
    final camera = CampusCamera(origin: const LatLng(31.5900, 120.4580));
    camera.fitBounds(bounds, padding: 36);

    // 还没有尺寸：不改中心，仍停在原点
    expect(camera.center, const LatLng(0, 0));
    expect(camera.metersPerPixel, 2.0);

    camera.resize(const Size(400, 800));

    // 中心落到数据包围盒中心，比例能把整块地装进 400×800
    expect(camera.center.latitude, closeTo(31.5900, 1e-6));
    expect(camera.center.longitude, closeTo(120.4580, 1e-6));
    final p = camera.project(LatLng(bounds.north, bounds.east));
    expect(p.dx, lessThanOrEqualTo(400));
    expect(p.dy, greaterThanOrEqualTo(0));
    final q = camera.project(LatLng(bounds.south, bounds.west));
    expect(q.dx, greaterThanOrEqualTo(0));
    expect(q.dy, lessThanOrEqualTo(800));
  });

  test('补上的视野只用一次，之后 resize 不会把用户拽回去', () {
    final camera = CampusCamera(origin: const LatLng(31.5900, 120.4580));
    camera.fitBounds(bounds);
    camera.resize(const Size(400, 800));

    camera.panBy(const Offset(-60, 40));
    final moved = camera.center;

    camera.resize(const Size(900, 400));
    expect(camera.center, moved, reason: '用户拖过的图不该被布局变化拽回原处');
  });

  test('先拖图再 resize：拖动已经把待套的视野作废', () {
    final camera = CampusCamera(origin: const LatLng(31.5900, 120.4580));
    camera.fitBounds(bounds);
    camera.panBy(const Offset(10, 10));
    camera.resize(const Size(400, 800));

    // 拖动发生在尺寸未知时，只能挪动中心；尺寸到了也不该再按包围盒重设
    expect(camera.metersPerPixel, 2.0);
  });

  test('fitPolyline 同样等到有尺寸才生效', () {
    final camera = CampusCamera(origin: const LatLng(31.5900, 120.4580));
    camera.fitPolyline(const [
      LatLng(31.5860, 120.4520),
      LatLng(31.5940, 120.4640),
    ], padding: 64);
    expect(camera.metersPerPixel, 2.0);

    camera.resize(const Size(360, 640));
    expect(camera.metersPerPixel, isNot(2.0));
    expect(camera.center.latitude, closeTo(31.5900, 1e-6));
  });
}
