import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/campus_navigation/campus_graph.dart';
import '../../services/campus_navigation/campus_graph_store.dart';
import '../../services/campus_navigation/campus_router.dart';
import '../../services/campus_navigation/location_source.dart';
import '../../services/campus_navigation/nav_controller.dart';
import '../../services/campus_navigation/place_query.dart';
import '../../theme/app_theme.dart';
import 'campus_map_page.dart';
import 'campus_scene.dart';

/// Android 校园步行导航。
///
/// 两个阶段：
/// 1. 出发前看路：搜地点、手选起终点、沿道路画线、给逐段提示；
/// 2. 开始步行：申请前台定位、跟走、下一转弯卡片、偏航重算、到达判定。
///
/// 不点「开始步行」就不会申请任何权限，飞行模式冷启动即可规划路线。
/// 底图不用在线瓦片：建筑轮廓、道路、入口都来自随包 GeoJSON 直接矢量绘制，
/// 现有鸟瞰图仍可在右上角进入，作为概览参考。
class CampusNavPage extends StatefulWidget {
  const CampusNavPage({super.key, this.initialQuery, this.locationSource});

  /// 课表「带我去」传来的原始地点串，例如「敏学楼 301」。
  /// 原样进来，房间号在页面内单独保留展示。
  final String? initialQuery;

  /// 定位源。默认按平台选（Android 用系统定位，其他平台不可用）。
  /// 测试注入假实现，避免 widget 测试去碰平台通道。
  final CampusLocationSource? locationSource;

  @override
  State<CampusNavPage> createState() => _CampusNavPageState();
}

class _CampusNavPageState extends State<CampusNavPage>
    with WidgetsBindingObserver {
  /// 3D 场景相机。地图加载完成后才有实例。
  CampusCamera? _camera;

  CampusGraphData? _graph;
  Object? _error;

  CampusNode? _from;
  CampusNode? _to;
  PlaceQuery? _query;
  CampusRouteResult? _result;

  bool _showSteps = false;
  bool _loading = true;
  bool _requestingLocation = false;

  /// 步行模式控制器。懒创建：不点「开始步行」就不碰定位。
  CampusNavController? _nav;

  /// 定位适配器只此一个实例，退出页面时连同订阅一起释放。
  CampusLocationSource get _location {
    if (!_locationReady) {
      _locationSource = widget.locationSource ??
          (defaultTargetPlatform == TargetPlatform.android
              ? AndroidLocationSource()
              : const UnsupportedLocationSource());
      _locationReady = true;
    }
    return _locationSource!;
  }

  CampusLocationSource? _locationSource;
  bool _locationReady = false;

  /// 相机是否跟着当前位置走。用户拖图后自动关掉，点按钮再打开。
  bool _follow = true;
  DateTime? _lastCameraMove;

  static const Color _routeColor = Color(0xFF1D4ED8);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nav?.removeListener(_onNavChanged);
    _nav?.dispose();
    _camera?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nav = _nav;
    if (nav == null) return;
    // 进后台就停定位订阅：锁屏来回切只会有 0/1 个订阅，也不会在后台耗电。
    if (state == AppLifecycleState.paused) {
      unawaited(nav.suspendForBackground());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(nav.resumeFromBackground());
    }
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final graph = await CampusGraphStore.load(forceReload: force);
      if (!mounted) return;
      final b = graph.bounds;
      final origin = b.isEmpty
          ? const LatLng(31.5900, 120.4580)
          : LatLng((b.south + b.north) / 2, (b.west + b.east) / 2);
      _camera?.dispose();
      _camera = CampusCamera(origin: origin);
      setState(() {
        _graph = graph;
        _loading = false;
      });
      _applyInitialQuery(graph);
      _fitCampus();
    } on CampusGraphException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// 课表跳转：自动选中教学楼，保留房间号。
  void _applyInitialQuery(CampusGraphData graph) {
    final raw = widget.initialQuery?.trim();
    if (raw == null || raw.isEmpty) return;
    final hit = searchCampus(graph, raw);
    if (hit.places.isEmpty) return;

    final place = hit.places.first.place;
    final entrances = graph.entrancesOfPlace(place.placeId);
    if (entrances.isEmpty) return;

    setState(() {
      _to = entrances.first;
      _from = _previewStart(graph, entrances.first);
      _query = hit.query;
    });
    _recalc();
  }

  CampusNode? _previewStart(CampusGraphData graph, CampusNode destination) {
    final start = graph.defaultStart;
    if (start != null && start.nodeId != destination.nodeId) return start;
    for (final node in graph.entrances) {
      if (node.nodeId != destination.nodeId &&
          graph.openEdgesAt(node.nodeId).isNotEmpty) {
        return node;
      }
    }
    return null;
  }

  void _recalc() {
    final graph = _graph;
    final nav = _nav;
    final to = _to;
    if (nav != null && to != null && nav.destination.nodeId != to.nodeId) {
      if (nav.phase == NavPhase.arrived) nav.stop();
      nav.selectDestination(to);
    }
    if (graph == null || _from == null || _to == null) {
      setState(() => _result = null);
      return;
    }
    final result = CampusRouter(graph)
        .route(fromNodeId: _from!.nodeId, toNodeId: _to!.nodeId);
    setState(() {
      _result = result;
      _showSteps = false;
    });
    _fitRoute(result.route);
  }

  // ── 步行模式 ────────────────────────────────────────────────────────────

  Future<void> _startWalking() async {
    final graph = _graph;
    final to = _to;
    if (graph == null || to == null || _requestingLocation) return;

    var nav = _nav;
    if (nav == null) {
      nav =
          CampusNavController(graph: graph, destination: to, source: _location);
      nav.addListener(_onNavChanged);
      _nav = nav;
    } else {
      nav.selectDestination(to);
    }

    setState(() {
      _follow = true;
      _showSteps = false;
      _requestingLocation = true;
      _lastCameraMove = null;
    });

    final start = await nav.start();
    if (!mounted) return;
    setState(() => _requestingLocation = false);
    if (!start.started) {
      await _showLocationHelp(start.state);
    }
  }

  void _onNavChanged() {
    if (!mounted) return;
    final nav = _nav!;
    setState(() {});
    if (nav.phase == NavPhase.arrived) {
      // 到达后相机停在门口，不再跟着抖。
      _follow = false;
      return;
    }
    if (_follow) _centerOnFix();
  }

  /// 相机跟随当前位置。走路时每帧都跟会晃，限制到 2 秒一次。
  void _centerOnFix({bool force = false}) {
    final nav = _nav;
    final fix = nav?.fix;
    final camera = _camera;
    if (fix == null || camera == null || nav?.phase != NavPhase.walking) return;
    final now = DateTime.now();
    if (!force &&
        _lastCameraMove != null &&
        now.difference(_lastCameraMove!) < const Duration(seconds: 2)) {
      return;
    }
    _lastCameraMove = now;
    camera.moveTo(fix.point);
  }

  void _stopWalking() {
    _nav?.stop();
    setState(() => _follow = false);
    _snack('已结束步行，定位已停止');
  }

  /// 定位不可用时的处理面板。
  ///
  /// 只有「永久拒绝」和「定位开关关闭」才引导去设置——
  /// 其余情况再弹一次系统对话框或直接手选起点，不把人往设置里赶。
  Future<void> _showLocationHelp(CampusLocationState state) async {
    final canRetry = state == CampusLocationState.denied;
    final goSettings = state == CampusLocationState.deniedForever ||
        state == CampusLocationState.serviceOff;
    final title = switch (state) {
      CampusLocationState.serviceOff => '系统定位服务已关闭',
      CampusLocationState.denied => '还没拿到定位权限',
      CampusLocationState.deniedForever => '定位权限被永久拒绝',
      CampusLocationState.unsupported => '这台设备不支持前台定位',
      _ => '定位暂不可用',
    };
    final detail = switch (state) {
      CampusLocationState.serviceOff => '打开系统定位后就能跟着走。也可以先手选起点，照逐段路线走。',
      CampusLocationState.denied => '可以再试一次授权。不想授权也没关系，手选起点照样能看路线。',
      CampusLocationState.deniedForever => '系统不会再次弹窗，需要到应用设置里手动打开定位权限。',
      CampusLocationState.unsupported => '可以手选起点，按逐段路线走到入口。',
      _ => '可以先手选起点，按逐段路线走。',
    };

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content:
            Text(detail, style: const TextStyle(fontSize: 13.5, height: 1.6)),
        actions: [
          if (canRetry)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('retry'),
              child: const Text('再试一次'),
            ),
          if (goSettings)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('settings'),
              child: const Text('去设置'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('pick'),
            child: const Text('手选起点'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('先算了'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'retry':
        await _startWalking();
        break;
      case 'settings':
        if (state == CampusLocationState.serviceOff) {
          await _location.openLocationSettings();
        } else {
          await _location.openAppSettings();
        }
        break;
      case 'pick':
        _nav?.stop();
        setState(() => _follow = false);
        await _pick(asStart: true);
        break;
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
          SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  void _fitCampus() {
    final graph = _graph;
    final camera = _camera;
    if (camera == null || graph == null) return;
    if (graph.bounds.isEmpty) return;
    // 等这一帧布局完成，视口尺寸才是有效值。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      camera.fitBounds(graph.bounds, padding: 36);
    });
  }

  void _fitRoute(CampusRoute? route) {
    final camera = _camera;
    if (camera == null || route == null || route.polyline.length < 2) return;
    final points = <LatLng>[
      ...route.polyline,
      route.from.point,
      route.to.point,
    ];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      camera.fitPolyline(points, padding: 64);
    });
  }

  Future<void> _pick({required bool asStart, CampusRegion? region}) async {
    final graph = _graph;
    if (graph == null) return;
    final seed = asStart ? _from?.name : _query?.raw;
    final picked = await showModalBottomSheet<CampusNavTarget>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _LocationPickerSheet(
        graph: graph,
        title: asStart ? '选择起点' : '选择终点',
        initialQuery: seed,
        initialRegion: region,
      ),
    );
    if (picked == null || !mounted) return;
    if (asStart) _nav?.stop();
    setState(() {
      if (asStart) {
        _from = picked.node;
      } else {
        _to = picked.node;
        // 只有从终点选择里才带房间号，起点没有房间概念。
        _query = picked.query.hasRoom ? picked.query : null;
      }
    });
    _recalc();
  }

  void _swap() {
    if (_from == null && _to == null) return;
    _nav?.stop();
    setState(() {
      final tmp = _from;
      _from = _to;
      _to = tmp;
      _query = null;
    });
    _recalc();
  }

  void _showDataInfo() {
    final graph = _graph;
    if (graph == null) return;
    final issues = graph.issues;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('路网数据'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _infoRow('数据版本', graph.dataVersion),
              _infoRow('现场走测', graph.surveyedOn ?? '待走测'),
              _infoRow('地点 / 节点 / 路段',
                  '${graph.places.length} / ${graph.nodes.length} / ${graph.edges.length}'),
              if ((graph.note ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(graph.note!,
                      style: const TextStyle(fontSize: 13, height: 1.6)),
                ),
              if (issues.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text('数据提示',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                for (final issue in issues)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('· ${issue.message}',
                        style: const TextStyle(fontSize: 13, height: 1.5)),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了')),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 108,
              child: Text(label,
                  style: const TextStyle(fontSize: 13, color: Colors.grey)),
            ),
            Expanded(child: Text(value, style: const TextStyle(fontSize: 13))),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor:
          isDark ? AppTheme.scaffoldDark : AppTheme.backgroundColor,
      appBar: AppBar(
        title:
            const Text('校园步行导航', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: isDark ? AppTheme.surfaceDark : Colors.white,
        foregroundColor: isDark ? Colors.white : AppTheme.primaryColor,
        elevation: 0.5,
        actions: [
          IconButton(
            tooltip: '路网数据',
            onPressed: _graph == null ? null : _showDataInfo,
            icon: const Icon(Icons.info_outline_rounded),
          ),
          IconButton(
            tooltip: '校园鸟瞰图',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CampusMapPage()),
            ),
            icon: const Icon(Icons.photo_size_select_actual_outlined),
          ),
        ],
      ),
      body: _buildBody(isDark),
    );
  }

  Widget _buildBody(bool isDark) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('正在读取离线路网…', style: TextStyle(fontSize: 13)),
          ],
        ),
      );
    }

    final graph = _graph;
    if (graph == null) {
      return _buildError(isDark);
    }

    final camera = _camera;
    if (camera == null) return _buildError(isDark);
    final route = _navPanelVisible ? _nav!.route : _result?.route;
    final canFollow = _nav?.phase == NavPhase.walking && _nav?.fix != null;

    return Stack(
      children: [
        Positioned.fill(
          child: CampusScene(
            graph: graph,
            camera: camera,
            isDark: isDark,
            route: route,
            fix: _fixForScene,
            fromNodeId: _navPanelVisible ? null : _from?.nodeId,
            toNodeId: _to?.nodeId,
            showEntrances: camera.scale > 0.75,
            onPanStart: () {
              // 手动拖图就停止跟随，避免「刚拖走又被拽回当前位置」。
              if (_follow) setState(() => _follow = false);
            },
            onTapPlace: _onTapPlace,
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          top: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSearchCard(isDark, graph),
              const SizedBox(height: 8),
              _buildRegionChips(isDark),
            ],
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Flexible(child: _mapAttribution(graph, isDark)),
                  FloatingActionButton.small(
                    heroTag: 'campus_fit',
                    tooltip: canFollow && !_follow ? '回到当前位置' : '适配全程',
                    backgroundColor:
                        isDark ? AppTheme.surfaceDark : Colors.white,
                    foregroundColor:
                        isDark ? Colors.white : AppTheme.primaryColor,
                    onPressed: () {
                      if (canFollow && !_follow) {
                        setState(() => _follow = true);
                        _centerOnFix(force: true);
                        return;
                      }
                      if (route != null) {
                        _fitRoute(route);
                      } else {
                        _fitCampus();
                      }
                    },
                    child: Icon(canFollow && !_follow
                        ? Icons.my_location_rounded
                        : Icons.fit_screen_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _buildBottomPanel(isDark),
            ],
          ),
        ),
      ],
    );
  }

  Widget _mapAttribution(CampusGraphData graph, bool isDark) {
    final credit = graph.attribution;
    if (credit == null) return const SizedBox.shrink();
    return TextButton(
      onPressed: () async {
        final uri = Uri.tryParse(graph.attributionUrl ?? '');
        if (uri == null || uri.scheme != 'https') return;
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      },
      style: TextButton.styleFrom(
        backgroundColor: isDark ? AppTheme.surfaceDark : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 10),
      ),
      child: Text(credit),
    );
  }

  Widget _buildError(bool isDark) {
    final err = _error;
    final msg =
        err is CampusGraphException ? err.summary : '路网资源读取失败，请重新安装或稍后重试。';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.map_outlined,
                size: 48,
                color: isDark ? Colors.grey.shade600 : Colors.grey.shade400),
            const SizedBox(height: 16),
            const Text('离线路网暂时用不了',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(msg,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, height: 1.6)),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => _load(force: true),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const CampusMapPage()),
              ),
              icon: const Icon(Icons.photo_size_select_actual_outlined),
              label: const Text('先看校园鸟瞰图'),
            ),
          ],
        ),
      ),
    );
  }

  /// 场景只认「点 + 精度」，不依赖 geolocator 类型。
  CampusFixLike? get _fixForScene {
    final fix = _nav?.fix;
    if (!_navPanelVisible || fix == null) return null;
    return CampusFixLike(
      point: fix.point,
      accuracy: fix.accuracy,
      heading: fix.heading,
    );
  }

  /// 点地图上的楼：正在选起终点就填进去，否则当成「要去这里」。
  void _onTapPlace(CampusPlace place) {
    final graph = _graph;
    if (graph == null) return;
    final entrances = graph.entrancesOfPlace(place.placeId);
    if (entrances.isEmpty) {
      _snack('${place.name}暂未收录可步行到达点');
      return;
    }
    if (_from?.nodeId == entrances.first.nodeId) {
      // 点的是当前起点：换成终点，等于交换，省一次操作。
      _swap();
      return;
    }
    setState(() {
      _to = entrances.first;
      _query = null;
    });
    _recalc();
  }

  /// 分区快捷入口：点一下直接打开该分区的楼栋列表。
  ///
  /// 全校 39 个地点，只靠搜索框找「食堂在哪」太慢；这一排同时也是图例，
  /// 和 3D 场景里的楼顶配色一一对应。
  Widget _buildRegionChips(bool isDark) {
    final surface = isDark ? AppTheme.surfaceDark : Colors.white;
    const regions = [
      CampusRegion.teaching,
      CampusRegion.living,
      CampusRegion.sports,
      CampusRegion.research,
      CampusRegion.service,
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final r in regions)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                color: surface,
                elevation: 2,
                shadowColor: const Color(0x1A000000),
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => _pick(asStart: false, region: r),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: _regionColor(r, isDark),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(r.label,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? Colors.grey.shade200
                                    : AppTheme.textBodyLight)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 与场景楼顶同一套颜色，图例和地图要能对上。
  static Color _regionColor(CampusRegion r, bool isDark) => isDark
      ? switch (r) {
          CampusRegion.teaching => const Color(0xFF7FA6D9),
          CampusRegion.research => const Color(0xFFB39DDB),
          CampusRegion.living => const Color(0xFFD9A97F),
          CampusRegion.sports => const Color(0xFF7FC08A),
          CampusRegion.service => const Color(0xFFD9C27F),
          CampusRegion.gate => const Color(0xFFB0B0B0),
          CampusRegion.other => const Color(0xFF9AA5B1),
        }
      : switch (r) {
          CampusRegion.teaching => const Color(0xFF5B8DD6),
          CampusRegion.research => const Color(0xFF8E6FC4),
          CampusRegion.living => const Color(0xFFC98A52),
          CampusRegion.sports => const Color(0xFF4E9C5F),
          CampusRegion.service => const Color(0xFFB8912F),
          CampusRegion.gate => const Color(0xFF8A8A8A),
          CampusRegion.other => const Color(0xFF7A8797),
        };

  Widget _buildSearchCard(bool isDark, CampusGraphData graph) {
    final surface = isDark ? AppTheme.surfaceDark : Colors.white;
    final hintColor = isDark ? Colors.grey.shade500 : Colors.grey.shade500;

    Widget row({
      required Color dot,
      required String label,
      required String value,
      required bool placeholder,
      required VoidCallback onTap,
    }) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 30,
                child: Text(label,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: isDark
                            ? Colors.grey.shade400
                            : AppTheme.textSecondaryLight)),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight:
                        placeholder ? FontWeight.normal : FontWeight.w600,
                    color: placeholder
                        ? hintColor
                        : (isDark ? Colors.white : AppTheme.textPrimaryLight),
                  ),
                ),
              ),
              Icon(Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: isDark ? Colors.grey.shade500 : Colors.grey.shade400),
            ],
          ),
        ),
      );
    }

    return Material(
      elevation: 3,
      color: surface,
      shadowColor: const Color(0x22000000),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  row(
                    dot: const Color(0xFF10B981),
                    label: '起点',
                    value: _navPanelVisible ? '当前位置' : _from?.name ?? '选择起点',
                    placeholder: !_navPanelVisible && _from == null,
                    onTap: () => _pick(asStart: true),
                  ),
                  Divider(
                    height: 1,
                    indent: 26,
                    color: isDark ? AppTheme.borderDark : AppTheme.borderLight,
                  ),
                  row(
                    dot: const Color(0xFFEF4444),
                    label: '终点',
                    value: _to?.name ??
                        (graph.places.isEmpty ? '选择终点' : '搜索建筑名，如「敏学楼」'),
                    placeholder: _to == null,
                    onTap: () => _pick(asStart: false),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '交换起终点',
              onPressed: (_from == null && _to == null) ? null : _swap,
              icon: const Icon(Icons.swap_vert_rounded, size: 22),
            ),
          ],
        ),
      ),
    );
  }

  // ── 底部路线卡 ──────────────────────────────────────────────────────────

  bool get _navPanelVisible {
    final nav = _nav;
    return nav != null &&
        (nav.isActive ||
            nav.phase == NavPhase.arrived ||
            nav.phase == NavPhase.locationUnavailable);
  }

  Widget _buildBottomPanel(bool isDark) {
    final surface = isDark ? AppTheme.surfaceDark : Colors.white;
    final nav = _nav;
    if (nav != null && _navPanelVisible) {
      return _buildNavPanel(nav, isDark);
    }

    final result = _result;
    final route = result?.route;

    Widget content;
    if (_graph == null) {
      content = const SizedBox.shrink();
    } else if (_to == null) {
      content = _hintRow(
        icon: Icons.touch_app_outlined,
        text: '选择终点后可从当前位置出发，或手选起点预览路线。',
        isDark: isDark,
      );
    } else if (route == null) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (result != null)
            _hintRow(
              icon: Icons.report_gmailerrorred_rounded,
              text: result.message ?? '暂时算不出路线',
              isDark: isDark,
              color: AppTheme.warning,
            ),
          FilledButton.icon(
            onPressed: _requestingLocation ? null : _startWalking,
            icon: const Icon(Icons.my_location_rounded),
            label: const Text('从当前位置导航'),
          ),
        ],
      );
    } else {
      content = _buildRouteContent(route, isDark);
    }

    return Material(
      elevation: 4,
      color: surface,
      shadowColor: const Color(0x22000000),
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: content,
      ),
    );
  }

  Widget _hintRow({
    required IconData icon,
    required String text,
    required bool isDark,
    Color? color,
  }) =>
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon,
              size: 18,
              color: color ??
                  (isDark
                      ? Colors.grey.shade400
                      : AppTheme.textSecondaryLight)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.6,
                color: color ??
                    (isDark ? Colors.grey.shade300 : AppTheme.textBodyLight),
              ),
            ),
          ),
        ],
      );

  // ── 步行中的底部卡片 ────────────────────────────────────────────────────

  Widget _buildNavPanel(CampusNavController nav, bool isDark) {
    final surface = isDark ? AppTheme.surfaceDark : Colors.white;
    final content = switch (nav.phase) {
      NavPhase.arrived => _arrivalContent(nav, isDark),
      NavPhase.acquiring ||
      NavPhase.locationUnavailable =>
        _locationContent(nav),
      _ => _walkingContent(nav, isDark),
    };
    return Material(
      elevation: 6,
      color: surface,
      shadowColor: const Color(0x22000000),
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: content,
      ),
    );
  }

  Widget _locationContent(CampusNavController nav) {
    final unavailable = nav.phase == NavPhase.locationUnavailable;
    final canOpenSettings =
        nav.locationState == CampusLocationState.approximate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          unavailable ? '暂时无法定位导航' : '正在定位…',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(nav.notice ?? '正在获取当前位置，定位后会规划到${nav.destination.name}的步行路线。'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: () {
                nav.stop();
                _pick(asStart: true);
              },
              child: const Text('手选起点'),
            ),
            if (unavailable)
              FilledButton(
                onPressed: _requestingLocation ? null : _startWalking,
                child: const Text('重试定位'),
              )
            else
              TextButton(
                onPressed: _stopWalking,
                child: const Text('取消'),
              ),
            if (canOpenSettings)
              TextButton(
                onPressed: _location.openAppSettings,
                child: const Text('定位权限设置'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _walkingContent(CampusNavController nav, bool isDark) {
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;
    final progress = nav.progress!;
    final route = progress.route;
    final next = progress.nextStep;
    final current = progress.currentStep;
    final offRoute = nav.phase == NavPhase.offRoute;
    final destination = _graph?.placeOf(nav.destination);

    final String title;
    if (offRoute) {
      title = '已偏离路线';
    } else if (next == null) {
      title = '马上到${nav.destination.name}';
    } else {
      final distance = progress.distanceToNextAction;
      title = distance <= 4
          ? _turnLabel(next.turn)
          : '${_turnLabel(next.turn)} · ${_metersText(distance)}';
    }

    final String subtitle;
    if (offRoute) {
      subtitle = nav.notice ?? '正在从当前位置重新算路…';
    } else {
      subtitle = next?.instruction ?? current?.instruction ?? '';
    }

    final fix = nav.fix;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: _routeColor.withOpacity(0.10),
                shape: BoxShape.circle,
              ),
              child: Icon(
                _stepIcon(next?.turn ?? CampusTurn.straight),
                color: _routeColor,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, height: 1.5, color: muted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _navChip('剩余 ${_metersText(progress.remainingMeters)}', isDark),
            if (next != null)
              _navChip(
                  '到路口 ${_metersText(progress.distanceToNextAction)}', isDark),
            if (fix != null)
              _navChip('±${fix.accuracy.round()} 米', isDark,
                  warn: fix.accuracy > 15),
            if (destination != null) _navChip('去 ${destination.name}', isDark),
          ],
        ),
        if (nav.notice != null && !offRoute) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded,
                  size: 14,
                  color: nav.noticeIsError ? AppTheme.warning : muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  nav.notice!,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: nav.noticeIsError ? AppTheme.warning : muted,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _stopWalking,
                icon: const Icon(Icons.close_rounded, size: 18),
                label: const Text('结束'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: () => setState(() => _showSteps = !_showSteps),
                icon: Icon(
                    _showSteps
                        ? Icons.expand_less_rounded
                        : Icons.format_list_numbered_rounded,
                    size: 18),
                label: Text(_showSteps ? '收起' : '逐段'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
          ],
        ),
        if (_showSteps) ...[
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.only(top: 4),
              itemCount: route.steps.length,
              separatorBuilder: (_, __) => Divider(
                height: 1,
                color: isDark ? AppTheme.borderDark : AppTheme.borderLight,
              ),
              itemBuilder: (_, i) => _stepTile(route.steps[i], isDark),
            ),
          ),
        ],
      ],
    );
  }

  Widget _arrivalContent(CampusNavController nav, bool isDark) {
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;
    final room = _query?.room;
    final note = nav.arrivalNote;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: const BoxDecoration(
                color: Color(0xFFDCFCE7),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.check_rounded, color: Color(0xFF16A34A)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('已到达${nav.destination.name}',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text(
                    note ?? '定位已停止。进楼后按门牌找，或重新选一个目的地。',
                    style: TextStyle(fontSize: 12.5, height: 1.5, color: muted),
                  ),
                  if (room != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text('进楼后按门牌找 $room',
                          style: TextStyle(fontSize: 12.5, color: muted)),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _stopWalking,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('结束导航'),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(vertical: 9),
            ),
          ),
        ),
      ],
    );
  }

  Widget _navChip(String text, bool isDark, {bool warn = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: warn
              ? AppTheme.warning.withOpacity(0.12)
              : (isDark ? const Color(0xFF262626) : const Color(0xFFF1F5F9)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: warn
                ? AppTheme.warning
                : (isDark ? Colors.grey.shade300 : AppTheme.textBodyLight),
          ),
        ),
      );

  String _turnLabel(CampusTurn turn) => switch (turn) {
        CampusTurn.depart => '出发',
        CampusTurn.straight => '直行',
        CampusTurn.slightLeft => '稍向左',
        CampusTurn.slightRight => '稍向右',
        CampusTurn.left => '左转',
        CampusTurn.right => '右转',
        CampusTurn.uturn => '掉头',
        CampusTurn.arrive => '到达',
      };

  String _metersText(double meters) {
    if (meters.isNaN) return '';
    if (meters < 10) return '${meters.round()} 米';
    return '${(meters / 5).round() * 5} 米';
  }

  Widget _buildRouteContent(CampusRoute route, bool isDark) {
    final destination = _graph!.placeOf(route.to);
    final room = _query?.room;
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    destination == null ||
                            route.to.kind == CampusNodeKind.approach
                        ? route.to.name
                        : '${destination.name} · ${route.to.name}',
                    style: const TextStyle(
                        fontSize: 15.5, fontWeight: FontWeight.bold),
                  ),
                  if (room != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text('进楼后按门牌找 $room',
                          style: TextStyle(fontSize: 12.5, color: muted)),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(route.distanceText,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold)),
                Text(route.durationText,
                    style: TextStyle(fontSize: 12, color: muted)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => setState(() => _showSteps = !_showSteps),
                icon: Icon(
                    _showSteps
                        ? Icons.expand_less_rounded
                        : Icons.format_list_numbered_rounded,
                    size: 18),
                label: Text(_showSteps ? '收起逐段路线' : '逐段路线'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: _requestingLocation ? null : _startWalking,
                icon: const Icon(Icons.my_location_rounded, size: 18),
                label: const Text('从当前位置导航'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
          ],
        ),
        if (_showSteps) ...[
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 216),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.only(top: 4),
              itemCount: route.steps.length,
              separatorBuilder: (_, __) => Divider(
                height: 1,
                color: isDark ? AppTheme.borderDark : AppTheme.borderLight,
              ),
              itemBuilder: (_, i) => _stepTile(route.steps[i], isDark),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stepTile(CampusStep step, bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(_stepIcon(step.turn),
              size: 19,
              color: step.turn == CampusTurn.arrive
                  ? const Color(0xFFEF4444)
                  : (isDark ? Colors.grey.shade300 : AppTheme.textBodyLight)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              step.instruction,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.55,
                color: isDark ? Colors.grey.shade200 : AppTheme.textBodyLight,
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _stepIcon(CampusTurn turn) => switch (turn) {
        CampusTurn.depart => Icons.navigation_rounded,
        CampusTurn.straight => Icons.straight_rounded,
        CampusTurn.slightLeft => Icons.turn_slight_left_rounded,
        CampusTurn.slightRight => Icons.turn_slight_right_rounded,
        CampusTurn.left => Icons.turn_left_rounded,
        CampusTurn.right => Icons.turn_right_rounded,
        CampusTurn.uturn => Icons.u_turn_left_rounded,
        CampusTurn.arrive => Icons.place_rounded,
      };
}

/// 选地点后带回来的结果：入口节点 + 原查询（含房间号）。
class CampusNavTarget {
  const CampusNavTarget({required this.node, required this.query});

  final CampusNode node;
  final PlaceQuery query;
}

/// 起点 / 终点选择面板：搜地点或直接选入口。
class _LocationPickerSheet extends StatefulWidget {
  const _LocationPickerSheet({
    required this.graph,
    required this.title,
    this.initialQuery,
    this.initialRegion,
  });

  final CampusGraphData graph;
  final String title;
  final String? initialQuery;

  /// 从分区快捷入口进来时，直接停在那个分区。
  final CampusRegion? initialRegion;

  @override
  State<_LocationPickerSheet> createState() => _LocationPickerSheetState();
}

class _LocationPickerSheetState extends State<_LocationPickerSheet> {
  late final TextEditingController _ctl =
      TextEditingController(text: widget.initialQuery ?? '');
  String? _expandedPlaceId;
  late CampusRegion? _region = widget.initialRegion;

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _choose(CampusNode node, PlaceQuery query) {
    Navigator.of(context).pop(CampusNavTarget(node: node, query: query));
  }

  void _choosePlace(CampusPlace place, PlaceQuery query) {
    final entrances = widget.graph.entrancesOfPlace(place.placeId);
    if (entrances.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${place.name}暂未收录可步行到达点')),
      );
      return;
    }
    if (entrances.length == 1) {
      _choose(entrances.first, query);
      return;
    }
    // 多个门：展开让人自己挑，别替学生猜「哪个门开着」。
    setState(() => _expandedPlaceId =
        _expandedPlaceId == place.placeId ? null : place.placeId);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppTheme.surfaceDark : Colors.white;
    final result = searchCampus(widget.graph, _ctl.text);
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: FractionallySizedBox(
        heightFactor: 0.82,
        child: Container(
          decoration: BoxDecoration(
            color: surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: isDark ? Colors.grey.shade700 : Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Text(widget.title,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: TextField(
                  controller: _ctl,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: '楼名、简称或教室号，如「敏学楼 301」',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _ctl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () => _ctl.clear(),
                          ),
                    isDense: true,
                    filled: true,
                    fillColor:
                        isDark ? const Color(0xFF262626) : AppTheme.fillLight,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              if (result.query.roomOnly)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 15, color: muted),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '只填了房间号 ${result.query.room}，先选一栋楼',
                          style: TextStyle(fontSize: 12.5, color: muted),
                        ),
                      ),
                    ],
                  ),
                ),
              _regionChips(isDark),
              Expanded(child: _buildList(result, isDark, muted)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _regionChips(bool isDark) {
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;
    final chips = <CampusRegion?>[
      null,
      ...CampusRegion.values.where(
        (r) =>
            r != CampusRegion.other &&
            widget.graph.places.values.any((p) => p.region == r),
      )
    ];
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        children: [
          for (final r in chips)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(r?.label ?? '全部',
                    style: const TextStyle(fontSize: 12)),
                selected: _region == r,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                labelStyle: TextStyle(color: muted),
                onSelected: (_) => setState(() => _region = r),
              ),
            ),
        ],
      ),
    );
  }

  /// 列表：没输入关键字就按分区铺开，输入了就按搜索结果排。
  Widget _buildList(CampusSearchResult result, bool isDark, Color muted) {
    final searching = _ctl.text.trim().isNotEmpty;
    final children = <Widget>[];

    if (searching) {
      if (result.places.isNotEmpty) children.add(_sectionLabel('地点', isDark));
      for (final match in result.places) {
        children.addAll(_placeTiles(match.place, result.query, isDark));
      }
      if (result.entrances.isNotEmpty) {
        children.add(_sectionLabel('到达点', isDark));
        for (final node in result.entrances) {
          children.add(ListTile(
            dense: true,
            leading: const Icon(Icons.door_front_door_outlined, size: 20),
            title: Text(node.name, style: const TextStyle(fontSize: 14.5)),
            subtitle: (node.note ?? '').isEmpty
                ? null
                : Text(node.note!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: muted)),
            onTap: () => _choose(node, result.query),
          ));
        }
      }
      if (children.isEmpty) {
        return Center(
          child: Text('没找到匹配的地点', style: TextStyle(fontSize: 13, color: muted)),
        );
      }
    } else {
      final grouped = widget.graph.placesByRegion;
      for (final region in CampusRegion.values) {
        if (_region != null && region != _region) continue;
        final list = grouped[region];
        if (list == null || list.isEmpty) continue;
        children
            .add(_sectionLabel('${region.label} · ${list.length} 栋', isDark));
        for (final place in list) {
          children.addAll(_placeTiles(place, result.query, isDark));
        }
      }
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: children,
    );
  }

  List<Widget> _placeTiles(CampusPlace place, PlaceQuery query, bool isDark) {
    final entrances = widget.graph.entrancesOfPlace(place.placeId);
    final expanded = _expandedPlaceId == place.placeId;
    final muted = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;
    final subtitle = entrances.isEmpty
        ? '暂未收录可步行路线'
        : entrances.length == 1
            ? entrances.first.name
            : '${entrances.length} 个入口，点开选一个';

    return [
      ListTile(
        dense: true,
        leading: Icon(
          _categoryIcon(place.category),
          size: 20,
          color: isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight,
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(place.name,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w500)),
            ),
            if (query.hasRoom && entrances.length == 1)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: _roomChip(query.room!, isDark),
              ),
          ],
        ),
        subtitle: Text(subtitle, style: TextStyle(fontSize: 12, color: muted)),
        trailing: entrances.length > 1
            ? Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 20)
            : const Icon(Icons.chevron_right_rounded, size: 20),
        onTap: () => _choosePlace(place, query),
      ),
      if (expanded)
        for (final node in entrances)
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              leading:
                  const Icon(Icons.subdirectory_arrow_right_rounded, size: 18),
              title: Text(node.name, style: const TextStyle(fontSize: 14)),
              subtitle: (node.note ?? '').isEmpty
                  ? null
                  : Text(node.note!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: muted)),
              onTap: () => _choose(node, query),
            ),
          ),
    ];
  }

  Widget _roomChip(String room, bool isDark) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E3A8A) : const Color(0xFFDBEAFE),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(room,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: isDark
                    ? const Color(0xFFBFDBFE)
                    : const Color(0xFF1D4ED8))),
      );

  Widget _sectionLabel(String text, bool isDark) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
        child: Text(text,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: isDark
                    ? Colors.grey.shade500
                    : AppTheme.textTertiaryLight)),
      );

  IconData _categoryIcon(String category) => switch (category) {
        'library' => Icons.local_library_outlined,
        'teaching' => Icons.school_outlined,
        'dining' => Icons.restaurant_outlined,
        _ => Icons.apartment_rounded,
      };
}
