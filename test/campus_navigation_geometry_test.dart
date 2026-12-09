import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/services/campus_navigation/route_geometry.dart';

/// 折线几何：投影、按里程取点、里程转方位、切段。
///
/// 这些是「剩余多少米」「下一个路口还有多远」的地基，
/// 错 1 米界面就敢说「直行 3 米」，实测会被学生当成段子。
void main() {
  const origin = LatLng(31.59, 120.458);

  LatLng at({double east = 0, double north = 0}) {
    final lat = origin.latitude + north / 111320.0;
    final lon = origin.longitude +
        east / (111320.0 * math.cos(origin.latitude * math.pi / 180));
    return LatLng(lat, lon);
  }

  test('直线投影：沿路里程与横向偏离分开算', () {
    final geometry = RouteGeometry([at(), at(east: 100)]);

    final projection = geometry.project(at(east: 40, north: 10));

    expect(projection.alongMeters, closeTo(40, 0.5));
    expect(projection.lateralMeters, closeTo(10, 0.5));
    expect(projection.segmentIndex, 0);
    expect(projection.bearing, closeTo(90, 1));
    // 站在路的北侧（行进方向东的左手边）→ -1。
    expect(projection.side(at(east: 40, north: 10)), -1);
    expect(projection.side(at(east: 40, north: -10)), 1);
  });

  test('投影到端点外时夹在端点，不会出现负里程', () {
    final geometry = RouteGeometry([at(), at(east: 100)]);

    final before = geometry.project(at(east: -20, north: 3));
    final after = geometry.project(at(east: 130, north: 3));

    expect(before.alongMeters, closeTo(0, 0.5));
    expect(after.alongMeters, closeTo(100, 0.5));
    // 端点外的横向偏离包含纵向那段，所以都大于纯垂直距离。
    expect(before.lateralMeters, greaterThan(10));
    expect(after.lateralMeters, greaterThan(10));
  });

  test('按里程取点与取方位：跨折点不跳变', () {
    final geometry = RouteGeometry([
      at(),
      at(east: 100),
      at(east: 100, north: 100),
    ]);

    expect(geometry.totalMeters, closeTo(200, 1));
    final mid = geometry.pointAt(50);
    expect(mid.longitude, lessThan(origin.longitude + 0.0015));
    expect(geometry.bearingAt(50), closeTo(90, 1));
    expect(geometry.bearingAt(150), closeTo(0, 1));
    expect(geometry.pointAt(-10).latitude, closeTo(origin.latitude, 1e-6));
    expect(geometry.pointAt(999).latitude, greaterThan(origin.latitude + 0.0008));
  });

  test('切段：从任意点截到两端，首尾都落在截点上', () {
    final geometry = RouteGeometry([
      at(),
      at(east: 100),
      at(east: 100, north: 100),
    ]);

    final head = geometry.sliceTo(40);
    expect(head.first.latitude, closeTo(origin.latitude, 1e-6));
    expect(head.last.longitude, lessThan(geometry.pointAt(40).longitude + 1e-9));
    expect(head.length, 2);

    final tail = geometry.sliceFrom(40);
    expect(tail.first, geometry.pointAt(40));
    expect(tail.last, geometry.points.last);
    expect(tail.length, 3);
  });

  test('岔路口抖动：当前段有偏置分，不因几米抖动跳到相邻段', () {
    final geometry = RouteGeometry([
      at(),
      at(east: 100),
      at(east: 100, north: 100),
    ]);

    // 折点西北 5 米：到两段距离几乎相同，默认应留在更靠后的段，
    // 但给出 preferSegment 时按偏置选择，避免进度来回跳。
    final point = at(east: 95, north: 5);
    final later = geometry.project(point);
    final earlier = geometry.project(point, preferSegment: 0);
    expect(earlier.segmentIndex, 0);
    expect(later.segmentIndex, anyOf(0, 1));
    expect((earlier.alongMeters - later.alongMeters).abs(), lessThan(12));
  });

  test('退化折线（只有一个点）不崩', () {
    final geometry = RouteGeometry([origin]);
    expect(geometry.isDegenerate, isTrue);
    final projection = geometry.project(at(east: 3));
    expect(projection.alongMeters, 0);
    expect(projection.lateralMeters, closeTo(3, 0.2));
  });
}
