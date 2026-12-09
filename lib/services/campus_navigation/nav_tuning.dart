/// 前台导航的全部阈值集中在这里。
///
/// 阶段 D 的唯一调参入口：走测发现「提示早了 5 米」「楼旁总误判偏航」，
/// 只改这个文件，不用翻 UI 代码。默认值来自方案文档 §3「处理漂移与偏航」
/// 的初值，尚未按真实轨迹校核（见 docs/CAMPUS_WALK_TEST.md）。
class CampusNavTuning {
  const CampusNavTuning({
    this.initialFixTimeout = const Duration(seconds: 15),
    this.maxFixAge = const Duration(seconds: 10),
    this.maxFixAccuracyMeters = 25,
    this.offRouteMinSamples = 3,
    this.offRouteMinSpan = const Duration(seconds: 6),
    this.offRouteBaseMeters = 18,
    this.offRouteAccuracyFactor = 2.0,
    this.rerouteCooldown = const Duration(seconds: 15),
    this.arrivalRemainingMeters = 12,
    this.arrivalAccuracyMeters = 10,
    this.arrivalConfirmSamples = 2,
    this.anchorMaxMeters = 30,
    this.ambiguityMeters = 8,
    this.hasHeadingMinSpeed = 0.8,
  });

  final Duration initialFixTimeout;

  /// 样本年龄超过这个值就丢掉。切后台回来、GPS 卡住时，
  /// 第一帧常常是几十秒前的位置，用它算进度会把人往后拽。
  final Duration maxFixAge;

  /// 水平精度差于这个值的样本直接丢弃（不让它推进进度，也不触发偏航）。
  final double maxFixAccuracyMeters;

  /// 连续多少个合格样本越界才认为走错。
  final int offRouteMinSamples;

  /// 这些越界样本的时间跨度至少这么久，避免等红灯时原地抖动触发重算。
  final Duration offRouteMinSpan;

  /// 越界阈值 = max(基数, 系数 × 精度半径)。精度差时要放宽，否则一直误判。
  final double offRouteBaseMeters;
  final double offRouteAccuracyFactor;

  /// 两次重算之间的冷却。岔路口反复「偏航—重算」最费电，也最让人困惑。
  final Duration rerouteCooldown;

  /// 到达判定：最后一段剩余距离、精度上限、连续满足次数，三者同时成立。
  final double arrivalRemainingMeters;
  final double arrivalAccuracyMeters;
  final int arrivalConfirmSamples;

  /// 点「开始步行」时，首个定位点离路线多远之内仍当作「就站在路上」，
  /// 直接投影、不重算；超过就按当前位置重算（从道路中间出发）。
  final double anchorMaxMeters;

  /// 两条候选路段距离差小于此值视为「平行路歧义」，让人选附近地标。
  final double ambiguityMeters;

  /// 低于这个速度视为站着不动，不采纳 GPS 方向（原地时 heading 会乱转）。
  final double hasHeadingMinSpeed;

  CampusNavTuning copyWith({
    Duration? initialFixTimeout,
    Duration? maxFixAge,
    double? maxFixAccuracyMeters,
    int? offRouteMinSamples,
    Duration? offRouteMinSpan,
    double? offRouteBaseMeters,
    double? offRouteAccuracyFactor,
    Duration? rerouteCooldown,
    double? arrivalRemainingMeters,
    double? arrivalAccuracyMeters,
    int? arrivalConfirmSamples,
    double? anchorMaxMeters,
    double? ambiguityMeters,
    double? hasHeadingMinSpeed,
  }) =>
      CampusNavTuning(
        initialFixTimeout: initialFixTimeout ?? this.initialFixTimeout,
        maxFixAge: maxFixAge ?? this.maxFixAge,
        maxFixAccuracyMeters: maxFixAccuracyMeters ?? this.maxFixAccuracyMeters,
        offRouteMinSamples: offRouteMinSamples ?? this.offRouteMinSamples,
        offRouteMinSpan: offRouteMinSpan ?? this.offRouteMinSpan,
        offRouteBaseMeters: offRouteBaseMeters ?? this.offRouteBaseMeters,
        offRouteAccuracyFactor:
            offRouteAccuracyFactor ?? this.offRouteAccuracyFactor,
        rerouteCooldown: rerouteCooldown ?? this.rerouteCooldown,
        arrivalRemainingMeters:
            arrivalRemainingMeters ?? this.arrivalRemainingMeters,
        arrivalAccuracyMeters:
            arrivalAccuracyMeters ?? this.arrivalAccuracyMeters,
        arrivalConfirmSamples:
            arrivalConfirmSamples ?? this.arrivalConfirmSamples,
        anchorMaxMeters: anchorMaxMeters ?? this.anchorMaxMeters,
        ambiguityMeters: ambiguityMeters ?? this.ambiguityMeters,
        hasHeadingMinSpeed: hasHeadingMinSpeed ?? this.hasHeadingMinSpeed,
      );
}
