import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'campus_graph.dart';
import 'campus_router.dart';
import 'location_source.dart';
import 'nav_tuning.dart';
import 'route_progress.dart';

/// 导航状态。界面据此决定显示什么，不用自己拼布尔组合。
enum NavPhase {
  /// 还没开始。
  idle,

  /// 已订阅定位，等第一帧可用样本。
  acquiring,

  /// 初始定位超时或定位流结束，等待用户重试或手选起点。
  locationUnavailable,

  /// 正常跟走。
  walking,

  /// 偏离路线，正在重算或等冷却。
  offRoute,

  /// 已判定到达，定位已停。
  arrived,

  /// 手动结束，或权限/开关不可用。
  ended,
}

/// 开始步行的结果。
class NavStartResult {
  const NavStartResult(this.state, {this.message});

  final CampusLocationState state;
  final String? message;

  bool get started =>
      state == CampusLocationState.granted ||
      state == CampusLocationState.approximate;
}

/// 前台导航控制器：吃定位样本，吐出进度、下一动作和状态。
///
/// 所有阈值来自 [CampusNavTuning]；时钟和定位源都可注入，
/// 所以「正常走 / 短时漂移 / 持续偏航 / 信号中断」都能用轨迹回放验证。
class CampusNavController extends ChangeNotifier {
  CampusNavController({
    required this.graph,
    CampusRoute? route,
    CampusNode? destination,
    this.tuning = const CampusNavTuning(),
    CampusLocationSource? source,
    DateTime Function()? clock,
  })  : assert((route == null) != (destination == null)),
        _destination = destination ?? route!.to,
        _source = source ?? AndroidLocationSource(),
        _clock = clock ?? DateTime.now,
        _progress = route == null ? null : NavProgress(route);

  final CampusGraphData graph;
  final CampusNavTuning tuning;
  final CampusLocationSource _source;
  final DateTime Function() _clock;

  CampusNode _destination;
  NavProgress? _progress;
  NavProgress? get progress => _progress;
  CampusRoute? get route => _progress?.route;
  CampusNode get destination => _destination;

  NavPhase _phase = NavPhase.idle;
  CampusLocationState _locationState = CampusLocationState.unsupported;
  CampusFix? _fix;
  String? _notice;
  bool _noticeIsError = false;
  bool _background = false;
  bool _mockedWarned = false;
  int _rerouteCount = 0;
  DateTime? _lastRerouteAt;
  int _arrivalHits = 0;
  final List<_OffRouteSample> _offRouteSamples = [];

  StreamSubscription<CampusFix>? _sub;
  Timer? _initialFixTimer;
  int _session = 0;
  bool _disposed = false;

  NavPhase get phase => _phase;
  CampusLocationState get locationState => _locationState;
  CampusFix? get fix => _fix;

  /// 界面顶部/底部的单行提示。null 表示无话可说。
  String? get notice => _notice;
  bool get noticeIsError => _noticeIsError;

  int get rerouteCount => _rerouteCount;
  bool get hasSubscription => _sub != null;
  bool get backgrounded => _background;
  bool get isActive =>
      _phase == NavPhase.acquiring ||
      _phase == NavPhase.walking ||
      _phase == NavPhase.offRoute;

  /// 到达说明：入口现场描述（门牌、朝向、地标）。
  String? get arrivalNote {
    final note = (_destination.note ?? '').trim();
    return note.isEmpty ? null : note;
  }

  /// 开始步行：确认定位开关 → 申请权限 → 订阅。
  ///
  /// 「开始」不要求立刻有定位：先用最后已知位置/第一帧样本吸附，
  /// 拿到样本前界面显示「正在定位」，逐段路线始终可看。
  Future<NavStartResult> start() async {
    if (_sub != null) {
      return NavStartResult(_locationState);
    }
    _arrivalHits = 0;
    _offRouteSamples.clear();
    _fix = null;

    final session = ++_session;
    final state = await _source.ensurePermission();
    if (_disposed || session != _session) return NavStartResult(state);
    _locationState = state;
    if (!_source.supported ||
        (state != CampusLocationState.granted &&
            state != CampusLocationState.approximate)) {
      _phase = NavPhase.ended;
      _noticeIsError = true;
      _notice = _messageFor(state);
      notifyListeners();
      return NavStartResult(state, message: _notice);
    }

    _acquire();
    _sub = _source.watch().listen(
      (fix) => unawaited(handleFix(fix)),
      onError: (Object _) {
        _noticeIsError = false;
        _notice = '定位中断，正在等待恢复…';
        notifyListeners();
      },
      onDone: () {
        _sub = null;
        if (isActive) _locationUnavailable();
      },
      cancelOnError: false,
    );
    notifyListeners();
    return NavStartResult(state);
  }

  void _acquire() {
    _phase = NavPhase.acquiring;
    _noticeIsError = false;
    _notice = _locationState == CampusLocationState.approximate
        ? '当前仅允许大致位置，请在系统设置里开启精确定位。'
        : null;
    _initialFixTimer?.cancel();
    _initialFixTimer = Timer(tuning.initialFixTimeout, _locationUnavailable);
  }

  void _locationUnavailable() {
    _phase = NavPhase.locationUnavailable;
    if (!_noticeIsError) {
      _notice = _locationState == CampusLocationState.approximate
          ? '请在系统设置里开启精确定位，或手选起点查看路线。'
          : '未获取到可用于导航的位置。请到室外重试，或手选起点。';
    }
    _noticeIsError = true;
    unawaited(_stopSubscription());
    notifyListeners();
  }

  /// 喂一帧定位。真机由位置流调用，回放和测试直接调。
  Future<void> handleFix(CampusFix fix) async {
    if (_disposed || !isActive) return;

    _fix = fix;
    final age = _clock().difference(fix.timestamp).abs();
    if (age > tuning.maxFixAge) {
      // 切后台、GPS 卡死时第一帧常是几十秒前的点，用它算进度会倒退。
      _noticeIsError = false;
      _notice = '刚拿到的是旧位置，正在重新定位…';
      notifyListeners();
      return;
    }
    if (fix.accuracy > tuning.maxFixAccuracyMeters) {
      _noticeIsError = _phase == NavPhase.acquiring;
      _notice = _noticeIsError
          ? '定位精度 ±${fix.accuracy.round()} 米，请到室外或开启精确定位。'
          : '定位精度 ±${fix.accuracy.round()} 米，请留意现场路标。';
      notifyListeners();
      return;
    }
    if (fix.mocked && !_mockedWarned) {
      _mockedWarned = true;
      _noticeIsError = false;
      _notice = '当前是模拟位置（开发者选项/模拟器），提示不代表实地效果。';
      notifyListeners();
    }

    if (_phase == NavPhase.acquiring) {
      await _anchor(fix);
      return;
    }
    await _advance(fix);
  }

  /// 首个可用样本：站在路上就直接投影（可能已经从别处走了一段），
  /// 离得远就从当前位置重算——「从道路中间出发」。
  Future<void> _anchor(CampusFix fix) async {
    final progress = _progress;
    final geometry = progress?.geometry;
    if (progress != null && geometry != null && !geometry.isDegenerate) {
      final projection = geometry.project(fix.point);
      final remaining = geometry.totalMeters - projection.alongMeters;
      if (projection.lateralMeters <= tuning.anchorMaxMeters &&
          remaining > tuning.arrivalRemainingMeters) {
        progress.seek(
          projection.alongMeters,
          lateralMeters: projection.lateralMeters,
          segment: projection.segmentIndex,
        );
        _phase = NavPhase.walking;
        _initialFixTimer?.cancel();
        _notice = null;
        notifyListeners();
        return;
      }
    }
    await _reroute(fix, reason: 'start');
  }

  Future<void> _advance(CampusFix fix) async {
    final progress = _progress;
    if (progress == null) return;
    final projection = progress.update(fix.point);

    // 到达：最后一段剩余不多 + 精度够好 + 连续两次成立。
    if (progress.remainingMeters <= tuning.arrivalRemainingMeters &&
        distanceMeters(fix.point, _destination.point) <=
            tuning.arrivalRemainingMeters &&
        fix.accuracy <= tuning.arrivalAccuracyMeters) {
      _arrivalHits++;
      if (_arrivalHits >= tuning.arrivalConfirmSamples) {
        _arrive();
        return;
      }
    } else {
      _arrivalHits = 0;
    }

    if (projection == null) {
      notifyListeners();
      return;
    }

    final threshold = math.max(
      tuning.offRouteBaseMeters,
      tuning.offRouteAccuracyFactor * fix.accuracy,
    );
    if (projection.lateralMeters > threshold) {
      _offRouteSamples
          .add(_OffRouteSample(fix.timestamp, projection.lateralMeters));
      // 缓冲区要装得下「最小样本数」和「最小时间跨度」里更长的那个，
      // 否则跨度永远凑不够，偏航判据形同虚设。
      final capacity = math.max(
        tuning.offRouteMinSamples + 2,
        tuning.offRouteMinSpan.inSeconds + 2,
      );
      while (_offRouteSamples.length > capacity) {
        _offRouteSamples.removeAt(0);
      }
      final span =
          _offRouteSamples.last.at.difference(_offRouteSamples.first.at);
      if (_offRouteSamples.length >= tuning.offRouteMinSamples &&
          span >= tuning.offRouteMinSpan) {
        await _reroute(fix, reason: 'offroute');
        return;
      }
      _noticeIsError = false;
      _notice = '偏离路线约 ${projection.lateralMeters.round()} 米，正在确认…';
    } else {
      _offRouteSamples.clear();
      _noticeIsError = false;
      _notice = null;
    }
    notifyListeners();
  }

  Future<void> _reroute(CampusFix fix, {required String reason}) async {
    final now = _clock();
    final last = _lastRerouteAt;
    if (reason == 'offroute' &&
        last != null &&
        now.difference(last) < tuning.rerouteCooldown) {
      // 冷却中：沿用上一条有效路线，只提示怎么自救，不反复算路。
      _phase = NavPhase.offRoute;
      _noticeIsError = false;
      _notice = '已偏离路线。可以回到刚才的路口，或点「换起点」按附近地标重新出发。';
      notifyListeners();
      return;
    }

    final result = CampusRouter(graph).routeFromPoint(
      point: fix.point,
      toNodeId: _destination.nodeId,
      maxSnapMeters: tuning.anchorMaxMeters,
      // 有方向就按方向算：人已经在往那边走了，先让他往前走，别拽回去调头。
      headingDegrees:
          (fix.speed ?? 0) >= tuning.hasHeadingMinSpeed ? fix.heading : null,
    );

    if (!result.isOk || result.route == null) {
      _phase = reason == 'start' ? NavPhase.acquiring : NavPhase.offRoute;
      _noticeIsError = true;
      _notice = result.message ?? '当前位置无法步行到达${_destination.name}';
      notifyListeners();
      return;
    }

    final progress = NavProgress(result.route!);
    _progress = progress;
    final projection = progress.geometry.project(fix.point);
    progress.seek(
      projection.alongMeters,
      lateralMeters: projection.lateralMeters,
      segment: projection.segmentIndex,
    );
    _lastRerouteAt = now;
    _rerouteCount++;
    _arrivalHits = 0;
    _offRouteSamples.clear();
    _phase = NavPhase.walking;
    _initialFixTimer?.cancel();
    _noticeIsError = false;
    _notice = reason == 'start' ? '已从当前位置出发' : '已从当前位置重新规划路线';
    notifyListeners();
  }

  void _arrive() {
    _phase = NavPhase.arrived;
    _noticeIsError = false;
    _notice = null;
    _arrivalHits = 0;
    _stopSubscription();
    notifyListeners();
  }

  /// 结束导航（手动或到达后确认）。取消订阅是硬要求：退出就不该再收位置。
  void stop() {
    _session++;
    _phase = NavPhase.ended;
    _offRouteSamples.clear();
    _arrivalHits = 0;
    _notice = null;
    _stopSubscription();
    notifyListeners();
  }

  /// App 进后台：先停订阅，回前台再确认状态。锁屏来回切只会有 0/1 个订阅。
  Future<void> suspendForBackground() async {
    if (_sub == null) return;
    _background = true;
    await _stopSubscription();
    _noticeIsError = false;
    _notice = '已退到后台，定位暂停。回到前台会重新确认权限。';
    notifyListeners();
  }

  /// 回到前台：重新走一遍权限/开关检查再订阅。
  Future<NavStartResult?> resumeFromBackground() async {
    if (!_background) return null;
    _background = false;
    _phase = NavPhase.acquiring;
    return start();
  }

  /// 换目的地后旧结果必须丢掉，否则会拿着上一条路的进度继续提示。
  void replaceRoute(CampusRoute route) {
    _changeRoute(route.to, NavProgress(route));
  }

  void selectDestination(CampusNode destination) {
    _changeRoute(destination, null);
  }

  void _changeRoute(CampusNode destination, NavProgress? progress) {
    _destination = destination;
    _progress = progress;
    _offRouteSamples.clear();
    _arrivalHits = 0;
    _lastRerouteAt = null;
    _notice = null;
    _noticeIsError = false;
    if (hasSubscription) {
      final fix = _fix;
      _acquire();
      if (progress == null && fix != null) {
        unawaited(handleFix(fix));
        return;
      }
    }
    notifyListeners();
  }

  Future<void> _stopSubscription() async {
    _initialFixTimer?.cancel();
    _initialFixTimer = null;
    final sub = _sub;
    _sub = null;
    if (sub != null) await sub.cancel();
  }

  static String _messageFor(CampusLocationState state) => switch (state) {
        CampusLocationState.serviceOff => '系统定位服务已关闭，打开后才能跟着走。',
        CampusLocationState.denied => '没有拿到定位权限，可以再试一次，或手选起点看逐段路线。',
        CampusLocationState.deniedForever => '定位权限已被永久拒绝，需要到系统设置里打开。',
        CampusLocationState.approximate => '当前只有大致位置，路口提示可能偏早或偏晚。',
        CampusLocationState.unsupported => '这台设备不支持前台定位，可以手选起点看逐段路线。',
        CampusLocationState.granted => '',
      };

  @override
  void dispose() {
    _disposed = true;
    _session++;
    unawaited(_stopSubscription());
    unawaited(_source.dispose());
    super.dispose();
  }
}

class _OffRouteSample {
  const _OffRouteSample(this.at, this.lateralMeters);

  final DateTime at;
  final double lateralMeters;
}
