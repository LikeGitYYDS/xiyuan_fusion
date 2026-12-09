import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../services/campus_navigation/campus_graph.dart';
import '../../services/campus_navigation/campus_router.dart';

// ─────────────────────────────────────────────────────────────────────────────
// 相机
// ─────────────────────────────────────────────────────────────────────────────

/// 场景相机：以「米」为世界单位，按 [metersPerPixel] 换算到屏幕。
///
/// 不用墨卡托瓦片：全校 1 km 级，平面近似误差在千分之一以内，
/// 换来的是完全离线、缩放到任何级别都清晰。
class CampusCamera extends ChangeNotifier {
  CampusCamera({required LatLng origin}) : _origin = origin;

  LatLng _origin;
  LatLng _center = const LatLng(0, 0);
  double _metersPerPixel = 2.0;
  Size _size = Size.zero;

  /// 布局尺寸还没出来时求的视野，等 [resize] 拿到尺寸再套。
  CampusBounds? _pendingFit;
  double _pendingFitPadding = 28;

  static const double _mPerDegLat = 111320.0;

  LatLng get origin => _origin;
  LatLng get center => _center;
  double get metersPerPixel => _metersPerPixel;
  double get scale => 1 / _metersPerPixel;
  Size get size => _size;

  double get _mPerDegLon =>
      _mPerDegLat * math.cos(_origin.latitude * math.pi / 180);

  /// 经纬度 → 世界平面米（东 x、北 y）。
  Offset worldOf(LatLng p) => Offset(
        (p.longitude - _origin.longitude) * _mPerDegLon,
        (p.latitude - _origin.latitude) * _mPerDegLat,
      );

  LatLng latLngOf(Offset w) => LatLng(
        _origin.latitude + w.dy / _mPerDegLat,
        _origin.longitude + w.dx / _mPerDegLon,
      );

  /// 世界米 → 屏幕像素。
  Offset project(LatLng p) => projectWorld(worldOf(p));

  Offset projectWorld(Offset w) {
    final c = worldOf(_center);
    return Offset(
      _size.width / 2 + (w.dx - c.dx) * scale,
      _size.height / 2 - (w.dy - c.dy) * scale,
    );
  }

  LatLng unproject(Offset screen) {
    final c = worldOf(_center);
    return latLngOf(Offset(
      c.dx + (screen.dx - _size.width / 2) * metersPerPixel,
      c.dy - (screen.dy - _size.height / 2) * metersPerPixel,
    ));
  }

  void resize(Size size) {
    if (size == _size || size.isEmpty) return;
    _size = size;
    // 首帧之前求过视野的，这里才终于有尺寸可用——补上，否则相机停在
    // 原点、2 m/px，校园被推到屏幕外几千公里，只剩一块底色。
    _applyPendingFit();
    notifyListeners();
  }

  void moveTo(LatLng target, {double? zoom, bool notify = true}) {
    _pendingFit = null;
    _center = target;
    if (zoom != null) _metersPerPixel = zoom;
    if (notify) notifyListeners();
  }

  /// 拖动：屏幕位移 → 中心点反向移动。
  void panBy(Offset deltaPixels) {
    _pendingFit = null;
    final w = worldOf(_center);
    _center = latLngOf(Offset(
      w.dx - deltaPixels.dx * metersPerPixel,
      w.dy + deltaPixels.dy * metersPerPixel,
    ));
    notifyListeners();
  }

  /// 以某个屏幕点为锚缩放。
  void zoomAt(Offset focus, double factor) {
    _pendingFit = null;
    final anchor = unproject(focus);
    _metersPerPixel = (_metersPerPixel / factor).clamp(0.35, 12.0);
    // 让锚点缩放前后落在同一个世界坐标上。
    final w = worldOf(anchor);
    final c = worldOf(_center);
    final dx = (focus.dx - _size.width / 2) * metersPerPixel;
    final dy = (focus.dy - _size.height / 2) * metersPerPixel;
    _center = latLngOf(Offset(w.dx - dx, w.dy + dy));
    // 防止把校园拖丢。
    _clampCenter(c, w);
    notifyListeners();
  }

  void _clampCenter(Offset before, Offset anchorWorld) {
    // 简单约束：中心不能离锚点超过 3 公里（防止误操作把图甩飞）。
    final c = worldOf(_center);
    final dist = (c - anchorWorld).distance;
    if (dist > 3000) {
      final k = 3000 / dist;
      _center = latLngOf(anchorWorld + (c - anchorWorld) * k);
    }
  }

  /// 让给定经纬度集合刚好铺满视口。
  ///
  /// 视口尺寸由布局决定，而「进页面就把校园铺满」这件事往往发生在布局之前
  /// （路网缓存命中时首帧前就加载完了）。所以这里先把请求记下，等
  /// [resize] 第一次拿到尺寸时再套用。
  void fitBounds(CampusBounds bounds, {double padding = 28}) {
    if (bounds.isEmpty) return;
    _pendingFit = bounds;
    _pendingFitPadding = padding;
    if (_size.isEmpty) return;
    _applyPendingFit();
    notifyListeners();
  }

  void _applyPendingFit() {
    final bounds = _pendingFit;
    if (bounds == null || _size.isEmpty) return;
    final padding = _pendingFitPadding;
    final sw = worldOf(LatLng(bounds.south, bounds.west));
    final ne = worldOf(LatLng(bounds.north, bounds.east));
    final spanX = math.max((ne.dx - sw.dx).abs(), 40.0);
    final spanY = math.max((ne.dy - sw.dy).abs(), 40.0);
    final usableW = math.max(_size.width - padding * 2, 80.0);
    final usableH = math.max(_size.height - padding * 2, 80.0);
    _metersPerPixel =
        math.max(spanX / usableW, spanY / usableH).clamp(0.35, 12.0);
    _center = latLngOf(Offset((sw.dx + ne.dx) / 2, (sw.dy + ne.dy) / 2));
    _pendingFit = null;
  }

  /// 让一条路线的折线铺满视口。
  void fitPolyline(List<LatLng> points, {double padding = 48}) {
    if (points.isEmpty) return;
    var minLat = points.first.latitude, maxLat = minLat;
    var minLon = points.first.longitude, maxLon = minLon;
    for (final p in points) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLon = math.min(minLon, p.longitude);
      maxLon = math.max(maxLon, p.longitude);
    }
    fitBounds(CampusBounds(minLat, maxLat, minLon, maxLon), padding: padding);
  }

  void rebase(LatLng origin) {
    if (origin == _origin) return;
    final c = _center;
    _origin = origin;
    _center = c;
    notifyListeners();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 配色
// ─────────────────────────────────────────────────────────────────────────────

class _Palette {
  const _Palette({
    required this.ground,
    required this.grass,
    required this.water,
    required this.waterEdge,
    required this.track,
    required this.roadCasing,
    required this.road,
    required this.wallSide,
    required this.wallFront,
    required this.shadow,
    required this.label,
    required this.labelHalo,
    required this.roofs,
  });

  final Color ground;
  final Color grass;
  final Color water;
  final Color waterEdge;
  final Color track;
  final Color roadCasing;
  final Color road;
  final Color wallSide;
  final Color wallFront;
  final Color shadow;
  final Color label;
  final Color labelHalo;
  final Map<CampusRegion, Color> roofs;

  static const light = _Palette(
    ground: Color(0xFFEFF3EE),
    grass: Color(0xFFDCEBD7),
    water: Color(0xFFBBD9E8),
    waterEdge: Color(0xFF93C0D6),
    track: Color(0xFFD8E4CE),
    roadCasing: Color(0xFFD5DBE3),
    road: Color(0xFFFFFFFF),
    wallSide: Color(0xFFB9C4D2),
    wallFront: Color(0xFFA7B4C4),
    shadow: Color(0x14000000),
    label: Color(0xFF1F2937),
    labelHalo: Color(0xE6FFFFFF),
    roofs: {
      CampusRegion.teaching: Color(0xFFD7E3F4),
      CampusRegion.research: Color(0xFFE3DAF1),
      CampusRegion.living: Color(0xFFF6E2CE),
      CampusRegion.sports: Color(0xFFD6EACA),
      CampusRegion.service: Color(0xFFF1E7D2),
      CampusRegion.gate: Color(0xFFE9E2DB),
      CampusRegion.other: Color(0xFFE2E8F0),
    },
  );

  static const dark = _Palette(
    ground: Color(0xFF0B1220),
    grass: Color(0xFF13251C),
    water: Color(0xFF102B3C),
    waterEdge: Color(0xFF1C4B63),
    track: Color(0xFF12251B),
    roadCasing: Color(0xFF243244),
    road: Color(0xFF33415A),
    wallSide: Color(0xFF2A3A4F),
    wallFront: Color(0xFF223145),
    shadow: Color(0x33000000),
    label: Color(0xFFE2E8F0),
    labelHalo: Color(0xB3000000),
    roofs: {
      CampusRegion.teaching: Color(0xFF2E4260),
      CampusRegion.research: Color(0xFF3B3157),
      CampusRegion.living: Color(0xFF4A3A2A),
      CampusRegion.sports: Color(0xFF27452F),
      CampusRegion.service: Color(0xFF3D3A2B),
      CampusRegion.gate: Color(0xFF3A3A3A),
      CampusRegion.other: Color(0xFF334155),
    },
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 场景
// ─────────────────────────────────────────────────────────────────────────────

/// 全校 3D 示意地图：地面 + 道路 + 拉伸楼块 + 路线 + 定位。
///
/// 画法：正交俯视 + 统一斜向拉伸（楼顶往左上偏移），比真透视便宜，
/// 但足够看出「哪栋楼、哪条路、往哪走」，而且缩放时不会变形。
class CampusScene extends StatefulWidget {
  const CampusScene({
    super.key,
    required this.graph,
    required this.camera,
    required this.isDark,
    this.route,
    this.fix,
    this.fromNodeId,
    this.toNodeId,
    this.highlightPlaceId,
    this.showEntrances = false,
    this.onTapPlace,
    this.onPanStart,
  });

  final CampusGraphData graph;
  final CampusCamera camera;
  final bool isDark;
  final CampusRoute? route;
  final CampusFixLike? fix;
  final String? fromNodeId;
  final String? toNodeId;
  final String? highlightPlaceId;

  /// 放大到一定级别才画入口点，避免全校视图糊成一片。
  final bool showEntrances;
  final void Function(CampusPlace place)? onTapPlace;
  final VoidCallback? onPanStart;

  @override
  State<CampusScene> createState() => _CampusSceneState();

  /// 楼顶相对楼底的屏幕偏移。
  static Offset roofOffset(double heightMeters, double scale) {
    final off =
        Offset(-0.32 * heightMeters * scale, -0.60 * heightMeters * scale);
    const minLength = 6.0;
    final len = off.distance;
    if (len > 0 && len < minLength) return off * (minLength / len);
    return off;
  }
}

class _CampusSceneState extends State<CampusScene> {
  double _lastScale = 1;
  int _lastPointerCount = 0;

  @override
  Widget build(BuildContext context) {
    final camera = widget.camera;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        // 布局阶段不能 notifyListeners，放到帧后。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) camera.resize(size);
        });
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: (details) {
            _lastScale = 1;
            _lastPointerCount = details.pointerCount;
            widget.onPanStart?.call();
          },
          onScaleUpdate: (details) {
            final delta = details.scale / _lastScale;
            _lastScale = details.scale;
            if (details.pointerCount != _lastPointerCount) {
              _lastPointerCount = details.pointerCount;
              return;
            }
            if (details.focalPointDelta != Offset.zero) {
              camera.panBy(details.focalPointDelta);
            }
            if (delta.isFinite && delta > 0 && delta != 1) {
              camera.zoomAt(
                  details.localFocalPoint, math.pow(delta, 0.72).toDouble());
            }
          },
          onTapUp: (details) => _handleTap(details.localPosition),
          child: AnimatedBuilder(
            animation: camera,
            builder: (context, _) => CustomPaint(
              size: size,
              isComplex: true,
              painter: _ScenePainter(
                graph: widget.graph,
                camera: camera,
                palette: widget.isDark ? _Palette.dark : _Palette.light,
                route: widget.route,
                fix: widget.fix,
                fromNodeId: widget.fromNodeId,
                toNodeId: widget.toNodeId,
                highlightPlaceId: widget.highlightPlaceId,
                showEntrances: widget.showEntrances,
              ),
            ),
          ),
        );
      },
    );
  }

  void _handleTap(Offset local) {
    final hit = _placeAt(local);
    if (hit != null) widget.onTapPlace?.call(hit);
  }

  CampusPlace? _placeAt(Offset screen) {
    final camera = widget.camera;
    final places =
        widget.graph.places.values.where((p) => p.hasOutline).toList()
          ..sort((a, b) {
            final ay = camera.worldOf(a.center!).dy;
            final by = camera.worldOf(b.center!).dy;
            return ay.compareTo(by); // 先查南边（画面下方、遮挡别人的那栋）
          });
    for (final p in places) {
      final poly = p.outline.map(camera.project).toList(growable: false);
      final roof = _roofPolygon(poly, p.heightMeters, camera.scale);
      if (_contains(roof, screen) || _contains(poly, screen)) return p;
    }
    return null;
  }

  static bool _contains(List<Offset> poly, Offset p) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  static List<Offset> _roofPolygon(
      List<Offset> base, double height, double scale) {
    final off = CampusScene.roofOffset(height, scale);
    return base.map((p) => p + off).toList(growable: false);
  }
}

/// 场景需要的定位信息。避免让绘制层依赖 geolocator 的类型。
class CampusFixLike {
  const CampusFixLike({
    required this.point,
    required this.accuracy,
    this.heading,
  });

  final LatLng point;
  final double accuracy;
  final double? heading;
}

// ─────────────────────────────────────────────────────────────────────────────
// 绘制
// ─────────────────────────────────────────────────────────────────────────────

class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.graph,
    required this.camera,
    required this.palette,
    required this.route,
    required this.fix,
    required this.fromNodeId,
    required this.toNodeId,
    required this.highlightPlaceId,
    required this.showEntrances,
  });

  final CampusGraphData graph;
  final CampusCamera camera;
  final _Palette palette;
  final CampusRoute? route;
  final CampusFixLike? fix;
  final String? fromNodeId;
  final String? toNodeId;
  final String? highlightPlaceId;
  final bool showEntrances;

  static const Color _routeColor = Color(0xFF1D4ED8);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.ground);
    _paintAreas(canvas);
    _paintRoads(canvas);
    if (route != null) _paintRoute(canvas, route!);
    _paintBuildings(canvas);
    _paintLabels(canvas);
    _paintEndpoints(canvas);
    _paintFix(canvas);
  }

  // ── 地面 ──────────────────────────────────────────────────────────────────

  void _paintAreas(Canvas canvas) {
    for (final area in graph.areas.values) {
      final pts = area.points.map(camera.project).toList(growable: false);
      if (pts.length < 3) continue;
      final path = ui.Path()..addPolygon(pts, true);
      final (fill, stroke) = switch (area.kind) {
        CampusAreaKind.campus => (
            palette.grass.withOpacity(0.55),
            palette.road
          ),
        CampusAreaKind.water => (palette.water, palette.waterEdge),
        CampusAreaKind.green => (palette.grass, palette.grass.withOpacity(0.9)),
        CampusAreaKind.sports => (palette.track, palette.track),
        CampusAreaKind.plaza => (palette.ground, palette.road),
      };
      canvas.drawPath(path, Paint()..color = fill);
      if (area.kind == CampusAreaKind.water ||
          area.kind == CampusAreaKind.campus) {
        canvas.drawPath(
          path,
          Paint()
            ..color = stroke
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
      if (area.kind == CampusAreaKind.sports) _paintTrackLines(canvas, pts);
    }
  }

  /// 操场/球场：画个内框意思一下，别做草坪纹理，缩放时反而脏。
  void _paintTrackLines(Canvas canvas, List<Offset> pts) {
    final bounds = _boundsOf(pts);
    final inner = Rect.fromLTRB(
      bounds.left + bounds.width * 0.06,
      bounds.top + bounds.height * 0.12,
      bounds.right - bounds.width * 0.06,
      bounds.bottom - bounds.height * 0.12,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(inner, const Radius.circular(6)),
      Paint()
        ..color = Colors.white.withOpacity(0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  // ── 道路 ──────────────────────────────────────────────────────────────────

  void _paintRoads(Canvas canvas) {
    final casing = <Offset>[];
    for (final edge in graph.edges.values) {
      final pts = edge.points.map(camera.project).toList(growable: false);
      if (pts.length < 2) continue;
      casing.addAll(pts);
    }
    // 主路宽随缩放变化，但设上下限，避免全校视图糊成一片。
    final meters = camera.scale > 0 ? 1 / camera.scale : 2.0;
    final width = (9.0 / meters).clamp(2.0, 9.0);
    final casingWidth = width + 1.6;

    final paintCasing = Paint()
      ..color = palette.roadCasing
      ..style = PaintingStyle.stroke
      ..strokeWidth = casingWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final paintRoad = Paint()
      ..color = palette.road
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final edge in graph.edges.values) {
      final pts = edge.points.map(camera.project).toList(growable: false);
      if (pts.length < 2) continue;
      final path = ui.Path()..addPolygon(pts, false);
      canvas.drawPath(path, paintCasing);
    }
    for (final edge in graph.edges.values) {
      final pts = edge.points.map(camera.project).toList(growable: false);
      if (pts.length < 2) continue;
      canvas.drawPath(ui.Path()..addPolygon(pts, false), paintRoad);
    }
  }

  void _paintRoute(Canvas canvas, CampusRoute r) {
    final pts = r.polyline.map(camera.project).toList(growable: false);
    if (pts.length < 2) return;
    final path = ui.Path()..addPolygon(pts, false);

    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white.withOpacity(0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = _routeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // 方向箭头：间距按屏幕像素定，不按米。缩到全校时 45 米只有 20 像素，
    // 箭头会连成一串人字纹，把实线切成虚线；放大后又稀得看不出方向。
    final spacingMeters = math.max(24.0, 42 / camera.scale);
    for (final arrow
        in directionArrows(r.polyline, spacingMeters: spacingMeters)) {
      final p = camera.project(arrow.point);
      if (p.dx < -40 ||
          p.dy < -40 ||
          p.dx > camera.size.width + 40 ||
          p.dy > camera.size.height + 40) {
        continue;
      }
      final a = arrow.bearing * math.pi / 180;
      // 屏幕 y 轴向下，北向为 -y。
      final dir = Offset(math.sin(a), -math.cos(a));
      final nrm = Offset(-dir.dy, dir.dx);
      final tip = p + dir * 6.5;
      final left = p - dir * 4 + nrm * 5;
      final right = p - dir * 4 - nrm * 5;
      canvas.drawPath(
        ui.Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(left.dx, left.dy)
          ..lineTo(right.dx, right.dy)
          ..close(),
        Paint()..color = Colors.white,
      );
    }
  }

  // ── 建筑 ──────────────────────────────────────────────────────────────────

  void _paintBuildings(Canvas canvas) {
    final places = graph.places.values.where((p) => p.hasOutline).toList()
      ..sort((a, b) {
        // 北边（远）先画，南边（近）后画。
        final ay = camera.worldOf(a.center!).dy;
        final by = camera.worldOf(b.center!).dy;
        return by.compareTo(ay);
      });

    final shadowPaint = Paint()..color = palette.shadow;
    for (final place in places) {
      final base = place.outline.map(camera.project).toList(growable: false);
      final off = CampusScene.roofOffset(place.heightMeters, camera.scale);
      final roof = base.map((p) => p + off).toList(growable: false);

      // 落地阴影：同形状往右下偏移一点，压在地面上。
      canvas.drawPath(
        ui.Path()..addPolygon(base.map((p) => p + off * 0.25).toList(), true),
        shadowPaint,
      );

      final isHi = place.placeId == highlightPlaceId;
      final roofColor =
          palette.roofs[place.region] ?? palette.roofs[CampusRegion.other]!;

      var signedArea = 0.0;
      for (var i = 0; i < base.length; i++) {
        final a = base[i] - base.first;
        final b = base[(i + 1) % base.length] - base.first;
        signedArea += a.dx * b.dy - a.dy * b.dx;
      }
      final winding = signedArea < 0 ? -1.0 : 1.0;

      for (var i = 0; i < base.length; i++) {
        final a = base[i];
        final b = base[(i + 1) % base.length];
        final edgeDir = b - a;
        final normal = Offset(edgeDir.dy, -edgeDir.dx) * winding;
        if (normal.dx * off.dx + normal.dy * off.dy >= 0) continue;
        final shade = (normal.dy / (normal.distance + 1e-6)).clamp(0.0, 1.0);
        final color = Color.lerp(palette.wallFront, palette.wallSide, shade)!;
        canvas.drawPath(
          ui.Path()
            ..moveTo(a.dx, a.dy)
            ..lineTo(b.dx, b.dy)
            ..lineTo(b.dx + off.dx, b.dy + off.dy)
            ..lineTo(a.dx + off.dx, a.dy + off.dy)
            ..close(),
          Paint()..color = color,
        );
      }

      // 楼顶
      canvas.drawPath(
        ui.Path()..addPolygon(roof, true),
        Paint()
          ..color =
              isHi ? Color.lerp(roofColor, _routeColor, 0.35)! : roofColor,
      );
      canvas.drawPath(
        ui.Path()..addPolygon(roof, true),
        Paint()
          ..color = palette.wallSide.withOpacity(0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  // ── 标签 ──────────────────────────────────────────────────────────────────

  void _paintLabels(Canvas canvas) {
    final ppm = camera.scale;
    final showAll = ppm > 0.55;
    final placed = <Rect>[];

    final labels = <(String, Offset)>[];
    for (final area in graph.areas.values) {
      if (area.name case final String name) {
        if (area.kind == CampusAreaKind.water ||
            area.kind == CampusAreaKind.sports) {
          labels
              .add((name, _centerOf(area.points.map(camera.project).toList())));
        }
      }
    }
    for (final node in graph.entrances.where((node) => node.isEntrance)) {
      if (graph.placeOf(node)?.region == CampusRegion.gate) {
        labels
            .add((node.name, camera.project(node.point) + const Offset(0, 9)));
      }
    }

    final places = graph.places.values.where((p) => p.hasOutline).toList()
      ..sort((a, b) => b.heightMeters.compareTo(a.heightMeters));
    for (final place in places) {
      final important = place.region == CampusRegion.teaching ||
          place.category == 'library' ||
          place.category == 'auditorium' ||
          place.heightMeters >= 18;
      if (!showAll && !important) continue;

      final base = place.outline.map(camera.project).toList(growable: false);
      final off = CampusScene.roofOffset(place.heightMeters, camera.scale);
      labels.add((place.name, _centerOf(base) + off));
    }

    for (final (name, c) in labels) {
      if (c.dx < -60 ||
          c.dy < -30 ||
          c.dx > camera.size.width + 60 ||
          c.dy > camera.size.height + 30) {
        continue;
      }

      final tp = TextPainter(
        text: TextSpan(
          text: name,
          style: TextStyle(
            fontSize: ppm > 1.1 ? 12 : 11,
            height: 1.1,
            fontWeight: FontWeight.w600,
            color: palette.label,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 132);

      final rect = Rect.fromCenter(
        center: c,
        width: tp.width + 8,
        height: tp.height + 4,
      );
      if (placed.any((r) => r.overlaps(rect))) continue;
      placed.add(rect);

      // 描边当光晕，深浅两种主题下都能读。
      final halo = TextPainter(
        text: TextSpan(
          text: name,
          style: TextStyle(
            fontSize: ppm > 1.1 ? 12 : 11,
            height: 1.1,
            fontWeight: FontWeight.w600,
            color: palette.labelHalo,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 132);
      for (final d in const [
        Offset(-0.8, 0),
        Offset(0.8, 0),
        Offset(0, -0.8),
        Offset(0, 0.8),
      ]) {
        halo.paint(canvas, c - Offset(halo.width / 2, halo.height / 2) + d);
      }
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }

    if (showEntrances) _paintEntranceDots(canvas);
  }

  void _paintEntranceDots(Canvas canvas) {
    final paint = Paint()..color = const Color(0xFF0F766E);
    for (final node in graph.entrances) {
      final p = camera.project(node.point);
      if (p.dx < -10 ||
          p.dy < -10 ||
          p.dx > camera.size.width + 10 ||
          p.dy > camera.size.height + 10) {
        continue;
      }
      canvas.drawCircle(p, 3.2, paint);
      canvas.drawCircle(
        p,
        3.2,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }
  }

  // ── 起终点与定位 ──────────────────────────────────────────────────────────

  void _paintEndpoints(Canvas canvas) {
    void pin(CampusNode? node, Color color, String label) {
      if (node == null) return;
      final p = camera.project(node.point);
      final path = ui.Path()
        ..moveTo(p.dx, p.dy)
        ..lineTo(p.dx - 7, p.dy - 16)
        ..quadraticBezierTo(p.dx, p.dy - 24, p.dx + 7, p.dy - 16)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.drawCircle(p - const Offset(0, 20), 9, Paint()..color = color);
      canvas.drawCircle(
        p - const Offset(0, 20),
        9,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
              fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, p - Offset(0, 20) - Offset(tp.width / 2, tp.height / 2));
    }

    pin(route?.from ?? graph.nodes[fromNodeId], const Color(0xFF16A34A), '起');
    pin(route?.to ?? graph.nodes[toNodeId], const Color(0xFFDC2626), '终');
  }

  void _paintFix(Canvas canvas) {
    final f = fix;
    if (f == null) return;
    final p = camera.project(f.point);
    final r = f.accuracy * camera.scale;
    canvas.drawCircle(
      p,
      r.clamp(6.0, 200.0),
      Paint()..color = _routeColor.withOpacity(0.12),
    );
    canvas.drawCircle(
      p,
      r.clamp(6.0, 200.0),
      Paint()
        ..color = _routeColor.withOpacity(0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawCircle(
      p,
      7,
      Paint()..color = _routeColor,
    );
    canvas.drawCircle(
      p,
      7,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  // ── 小工具 ────────────────────────────────────────────────────────────────

  static Offset _centerOf(List<Offset> pts) {
    var x = 0.0, y = 0.0;
    for (final p in pts) {
      x += p.dx;
      y += p.dy;
    }
    return Offset(x / pts.length, y / pts.length);
  }

  static Rect _boundsOf(List<Offset> pts) {
    var minX = pts.first.dx, maxX = minX, minY = pts.first.dy, maxY = minY;
    for (final p in pts) {
      minX = math.min(minX, p.dx);
      maxX = math.max(maxX, p.dx);
      minY = math.min(minY, p.dy);
      maxY = math.max(maxY, p.dy);
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  @override
  bool shouldRepaint(covariant _ScenePainter old) =>
      old.route != route ||
      old.fix != fix ||
      old.highlightPlaceId != highlightPlaceId ||
      old.fromNodeId != fromNodeId ||
      old.toNodeId != toNodeId ||
      old.camera.metersPerPixel != camera.metersPerPixel ||
      old.camera.center != camera.center ||
      old.palette != palette;
}
