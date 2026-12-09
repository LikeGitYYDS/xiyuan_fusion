import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'campus_graph.dart';

/// 把一条折线变成可查询的几何体：累计里程、投影、按里程取点。
///
/// 全部用局部平面近似算（1 度纬度 ≈ 111320 m，经度按当前纬度收敛）。
/// 校园尺度最长的边也就几百米，这个近似误差远小于 GPS 抖动，
/// 换成严格的大地测量反而让代码难读、测试难对齐。

/// 一个点投影到路线上的结果。
class RouteProjection {
  const RouteProjection({
    required this.segmentIndex,
    required this.alongMeters,
    required this.lateralMeters,
    required this.point,
    required this.bearing,
  });

  /// 落在第几段折线上（0 基，段 i = points[i] → points[i+1]）。
  final int segmentIndex;

  /// 从路线起点到这个投影点的沿路距离。
  final double alongMeters;

  /// 垂直于路线的偏离距离；正数一律表示偏了，方向看 [side]。
  final double lateralMeters;

  /// 投影点坐标。它就是「人应该站的位置」，跟 GPS 原点不同。
  final LatLng point;

  /// 该段的行进方位角（度，正北 0，顺时针）。
  final double bearing;

  /// 投影点在路线左侧还是右侧（-1 左、1 右、0 就在线上）。
  /// 偏航提示用得上：说「你在路的左手边」比只说「偏了 30 米」有用。
  int side(LatLng from) {
    if (lateralMeters < 1) return 0;
    final heading = bearing * math.pi / 180;
    final dEast = (from.longitude - point.longitude) *
        111320.0 *
        math.cos(point.latitude * math.pi / 180);
    final dNorth = (from.latitude - point.latitude) * 111320.0;
    // 行进单位向量 (sinθ, cosθ)；左法向量是它逆时针转 90° = (-cosθ, sinθ)。
    final left = -math.cos(heading) * dEast + math.sin(heading) * dNorth;
    return left > 0 ? -1 : 1;
  }
}

class RouteGeometry {
  RouteGeometry._(this.points, this._cumulative);

  factory RouteGeometry(List<LatLng> points) {
    if (points.isEmpty) {
      throw ArgumentError('路线折线不能为空');
    }
    final cumulative = <double>[0];
    for (var i = 1; i < points.length; i++) {
      cumulative.add(cumulative[i - 1] + distanceMeters(points[i - 1], points[i]));
    }
    return RouteGeometry._(
      List<LatLng>.unmodifiable(points),
      List<double>.unmodifiable(cumulative),
    );
  }

  final List<LatLng> points;
  final List<double> _cumulative;

  /// 只有一个点或长度为 0（同门起终点）：仍然能投影，但没有「前进」这回事。
  bool get isDegenerate => points.length < 2 || totalMeters < 0.5;

  double get totalMeters => _cumulative.last;

  double get startAlong => 0;

  /// 第 i 个折点对应的累计里程。
  double vertexAlong(int index) => _cumulative[index];

  /// 把任意坐标投影到折线上。
  ///
  /// [preferSegment] 用于抑制抖动：平行路段或岔路口附近，人实际没动，
  /// 最近点却可能跳到相邻段。给当前段 ±1 的偏置分，除非别处明显更近。
  RouteProjection project(
    LatLng p, {
    int? preferSegment,
    double preferBiasMeters = 6,
  }) {
    if (points.length == 1) {
      return RouteProjection(
        segmentIndex: 0,
        alongMeters: 0,
        lateralMeters: distanceMeters(p, points.first),
        point: points.first,
        bearing: double.nan,
      );
    }

    const metersPerDegLat = 111320.0;
    final metersPerDegLon =
        111320.0 * math.cos(p.latitude * math.pi / 180).abs();

    var bestScore = double.infinity;
    var bestIndex = 0;
    var bestT = 0.0;
    var bestLateral = double.infinity;

    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final ax = (a.longitude - p.longitude) * metersPerDegLon;
      final ay = (a.latitude - p.latitude) * metersPerDegLat;
      final bx = (b.longitude - p.longitude) * metersPerDegLon;
      final by = (b.latitude - p.latitude) * metersPerDegLat;
      final dx = bx - ax;
      final dy = by - ay;
      final len2 = dx * dx + dy * dy;
      var t = len2 <= 0.0001 ? 0.0 : -(ax * dx + ay * dy) / len2;
      if (t < 0) t = 0;
      if (t > 1) t = 1;
      final px = ax + dx * t;
      final py = ay + dy * t;
      final lateral = math.sqrt(px * px + py * py);

      var score = lateral;
      if (preferSegment != null) {
        // 当前段给满额偏置，相邻段给一半：几米抖动不该让进度跳段，
        // 但真走出 3–4 米后相邻段仍然会赢，不会卡在上一段。
        if (i == preferSegment) {
          score -= preferBiasMeters;
        } else if ((i - preferSegment).abs() == 1) {
          score -= preferBiasMeters / 2;
        }
      }
      if (score < bestScore) {
        bestScore = score;
        bestIndex = i;
        bestT = t;
        bestLateral = lateral;
      }
    }

    final a = points[bestIndex];
    final b = points[bestIndex + 1];
    final segmentLength = _cumulative[bestIndex + 1] - _cumulative[bestIndex];
    return RouteProjection(
      segmentIndex: bestIndex,
      alongMeters: _cumulative[bestIndex] + segmentLength * bestT,
      lateralMeters: bestLateral,
      point: LatLng(
        a.latitude + (b.latitude - a.latitude) * bestT,
        a.longitude + (b.longitude - a.longitude) * bestT,
      ),
      bearing: bearingDegrees(a, b),
    );
  }

  /// 按里程取点。超出范围自动夹到两端。
  LatLng pointAt(double along) {
    final d = along.clamp(0.0, totalMeters);
    if (points.length == 1) return points.first;
    final i = _segmentAt(d);
    final segmentLength = _cumulative[i + 1] - _cumulative[i];
    final t = segmentLength <= 0 ? 0.0 : (d - _cumulative[i]) / segmentLength;
    final a = points[i];
    final b = points[i + 1];
    return LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
  }

  /// 里程处的行进方位角。退化折线返回 NaN。
  double bearingAt(double along) {
    if (points.length < 2) return double.nan;
    final i = _segmentAt(along.clamp(0.0, totalMeters));
    return bearingDegrees(points[i], points[i + 1]);
  }

  /// 截取 0 → [along] 的一段（含两端点），用于「从当前位置出发」的临时路段。
  List<LatLng> sliceTo(double along) {
    final d = along.clamp(0.0, totalMeters);
    if (points.length == 1) return [points.first];
    final i = _segmentAt(d);
    final out = points.sublist(0, i + 1).toList();
    final p = pointAt(d);
    if (distanceMeters(out.last, p) > 0.05) out.add(p);
    return out;
  }

  /// 截取 [along] → 终点的一段。
  List<LatLng> sliceFrom(double along) {
    final d = along.clamp(0.0, totalMeters);
    if (points.length == 1) return [points.first];
    final i = _segmentAt(d);
    final p = pointAt(d);
    final out = <LatLng>[p];
    final tail = points.sublist(i + 1);
    if (tail.isEmpty) return out;
    if (distanceMeters(out.last, tail.first) > 0.05) out.addAll(tail);
    return out;
  }

  /// 二分找 [d] 落在哪一段（返回段起点下标）。
  int _segmentAt(double d) {
    var lo = 0;
    var hi = points.length - 2;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_cumulative[mid] <= d) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}
