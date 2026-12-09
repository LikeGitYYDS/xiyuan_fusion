import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'campus_graph.dart' show distanceMeters;
import 'campus_router.dart';
import 'route_geometry.dart';

/// 这一趟的实际进度：沿路走到哪、第几条指引、还剩多少米、下一个动作还有多远。
///
/// 与 [CampusRoute]（出发前算出来的静态结果）分开：路线不变，进度随定位变。
/// 纯 Dart，喂假坐标就能测。
class NavProgress {
  NavProgress(this.route)
      : geometry = RouteGeometry(
          route.polyline.isEmpty ? [route.from.point] : route.polyline,
        ),
        _stepStart = _stepStarts(route);

  final CampusRoute route;
  final RouteGeometry geometry;

  /// 每条指引起点对应的沿路里程。指引是按路段生成的，第 i 条从
  /// 前 i-1 段的累计长度开始，所以直接用 `meters` 累加即可。
  final List<double> _stepStart;

  double _along = 0;
  double _lateral = 0;
  int _segment = 0;
  LatLng? _rawFix;
  int _side = 0;

  double get alongMeters => _along;
  double get lateralMeters => _lateral;
  double get remainingMeters =>
      math.max(0.0, geometry.totalMeters - _along);

  /// 原始 GPS 点（未吸附），画精度圈和「你在这里」用。
  LatLng? get rawFix => _rawFix;

  /// 吸附到路线上的点。位置标记画在它上面，看起来才不会飘在楼里。
  LatLng get snappedPoint => geometry.pointAt(_along);

  /// 相对路线的左右（-1 左、1 右、0 在线）。偏航提示用。
  int get side => _side;

  /// 当前指引下标。
  int get stepIndex {
    if (_stepStart.isEmpty) return 0;
    var index = 0;
    for (var i = 0; i < _stepStart.length; i++) {
      if (_stepStart[i] <= _along + 0.5) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  CampusStep? get currentStep {
    final steps = route.steps;
    if (steps.isEmpty) return null;
    return steps[stepIndex.clamp(0, steps.length - 1)];
  }

  /// 下一条指引（也就是下一个路口/门口的动作）。已经是最后一条时为 null。
  CampusStep? get nextStep {
    final next = stepIndex + 1;
    if (next >= route.steps.length) return null;
    return route.steps[next];
  }

  /// 到下一个动作点还有多远。最后一条指引（到达）返回 0。
  double get distanceToNextAction {
    final next = stepIndex + 1;
    if (next >= _stepStart.length) return 0;
    return math.max(0.0, _stepStart[next] - _along);
  }

  /// 已经在最后一段（只剩走到门口）。
  bool get onFinalLeg => stepIndex >= route.steps.length - 2;

  /// 直接落到某个里程（首个定位点吸附、重算后归位都用它）。
  void seek(double alongMeters, {double lateralMeters = 0, int? segment}) {
    _along = alongMeters.clamp(0.0, geometry.totalMeters);
    _lateral = lateralMeters;
    if (segment != null) _segment = segment;
  }

  /// 用一帧定位推进进度，返回投影结果（精度判断、偏航判断在控制器里做）。
  RouteProjection? update(LatLng fix) {
    if (geometry.isDegenerate) {
      _rawFix = fix;
      _lateral = distanceMeters(fix, geometry.points.first);
      return null;
    }
    final projection = geometry.project(fix, preferSegment: _segment);
    _rawFix = fix;
    _segment = projection.segmentIndex;
    _along = projection.alongMeters;
    _lateral = projection.lateralMeters;
    _side = projection.side(fix);
    return projection;
  }

  static List<double> _stepStarts(CampusRoute route) {
    final starts = <double>[];
    var acc = 0.0;
    for (final step in route.steps) {
      starts.add(acc);
      acc += step.meters;
    }
    return List<double>.unmodifiable(starts);
  }
}
