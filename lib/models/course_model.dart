import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// 一学期最大周数（原 `course_table_home_page` 的 `_maxWeeks`）。
///
/// 放在模型层是为了让「周次解析」「课表网格页数」「冲突检测」共用一个值 ——
/// 之前各处各自写死 20/25，慢慢就漂了。
const int kMaxCourseWeeks = 25;

/// 默认显示周数。
///
/// 各校一学期普遍 19~21 周；原来固定按 [kMaxCourseWeeks] 25 页渲染，
/// 后面几页永远是空的。
const int kDefaultWeekCount = 20;

/// 课程来源。
///
/// 🔴 三者语义必须严格区分，因为 [CourseStorage.mergeServerCoursesInto] 用
///    「先删 server、再放入本次教务结果」来合并 —— 一旦把「导入的课」也标成
///    [server]，用户下次登录自动同步时那门课会被**静默删掉**（不报错、不提示，
///    只是课表少了几门）。
/// - [manual]：用户手动新增/编辑
/// - [server]：教务系统当次同步抓来的（唯一会被同步替换的一类）
/// - [imported]：从 PDF 课表 / 实验课系统导入的（同步时必须原样保留）
enum CourseSource { manual, server, imported }

/// 周次类型（v2.0.7）：解决"1-16周(单)"写法繁琐的问题，改为选项式。
enum CourseWeekType {
  /// 每周都上（不限制单双）
  every,
  /// 单周上
  odd,
  /// 双周上
  even,
}

/// 上课规律（v2.0.7）：
/// - fixed：固定某天某节（用 weekday 指定周几）
/// - daily：每天的同一节都上（weekday 忽略）
/// - workday：工作日（周一~周五）同一节都上（weekday 忽略）
enum CoursePattern { fixed, daily, workday }

extension CourseWeekTypeX on CourseWeekType {
  String get label => switch (this) {
        CourseWeekType.every => '每周',
        CourseWeekType.odd => '单周',
        CourseWeekType.even => '双周',
      };

  /// 与旧文本格式互转："1-16周(单)" 里的 (单)/(双)
  static CourseWeekType fromOldText(String? raw) {
    final text = (raw ?? '').toLowerCase();
    if (text.contains('单')) return CourseWeekType.odd;
    if (text.contains('双')) return CourseWeekType.even;
    return CourseWeekType.every;
  }
}

extension CoursePatternX on CoursePattern {
  String get label => switch (this) {
        CoursePattern.fixed => '固定',
        CoursePattern.daily => '每天',
        CoursePattern.workday => '工作日',
      };
}

/// 把各种「周次写法」归一化成 [parseWeeks] 认的形式。
///
/// 单独抽出来是因为它还要给「无法解析时要报出来」的判断复用：
/// 归一化后仍解析不出任何一段，说明教务这次下发的格式我们没见过。
String normalizeWeeksText(String raw) {
  return raw
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('第', '')
      .replaceAll('—', '-')
      .replaceAll('–', '-')
      .replaceAll('～', '-')
      .replaceAll('~', '-')
      .replaceAll('　', ' ') // 全角空格
      .trim();
}

/// 解析周次描述，返回该课程在哪些「周数」上课。
/// 支持格式：
///   - "1-16周" / "1-16" => 1,2,3,...,16
///   - "2-17周(单)" / "2-17(单)" => 2,4,6,...,16（单周）
///   - "8-11周(双)" / "8-11(双)" => 8,10（双周）
///   - "13周" => 13
///   - 多个区间用逗号/分号/空格分隔："1-8周,10-16周"
///   - 全角括号「（单）」、前缀「第」、全角破折号「—」、波浪号「~」
/// 解析失败返回 null，表示"不限制周次"（每周都显示）。
///
/// 🔴 2026-11-04 修：原来只认半角 `(单)`，遇到教务处下发的 `1-16周（单）` 会
///    整段解析失败并 continue，最后 result 为空 → 返回 null → 而 null 的语义是
///    「每周都上」。结果就是单周课变成每周都上，一周凭空多出一倍的课。
///    现在先把全角括号 / 「第」/ 破折号 / 波浪号归一化再解析。
Set<int>? parseWeeks(String? raw) {
  final text = normalizeWeeksText(raw ?? '');
  if (text.isEmpty) return null;

  final result = <int>{};
  final parts = text.split(RegExp(r'[,，;；\s]+'));
  final rangeRe = RegExp(r'^(\d+)(?:\s*-\s*(\d+))?\s*(?:周|)\s*(?:\((单|双)\))?$');

  for (final part in parts) {
    final t = part.trim();
    if (t.isEmpty) continue;
    final m = rangeRe.firstMatch(t);
    if (m == null) continue;
    final start = int.parse(m.group(1)!);
    final endStr = m.group(2);
    final end = endStr == null ? start : int.parse(endStr);
    final parity = m.group(3); // 单 / 双 / null

    // 🔴 不设上下限时，教务下发「0周」或「25-40周」会造出 {0} / {25..40}
    //    这类永不匹配的周集合 —— isActiveOnWeek 永远 false，课程存进去了
    //    但任何一周都不显示，用户只会觉得「课少了」。
    if (start > end || end < 1 || start > kMaxCourseWeeks) continue;
    final from = start < 1 ? 1 : start;
    final to = end > kMaxCourseWeeks ? kMaxCourseWeeks : end;

    for (int w = from; w <= to; w++) {
      if (parity == '单' && w.isEven) continue;
      if (parity == '双' && w.isOdd) continue;
      result.add(w);
    }
  }

  return result.isEmpty ? null : result;
}

/// 将一组「周数」格式化为标准文本（与 [parseWeeks] 互转）。
/// 例如 {1..16} → "1-16周"；{1,2,3,5,6,7} → "1-3周,5-7周"。
String formatWeeks(Set<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = weeks.toList()..sort();
  final ranges = <String>[];
  int start = sorted.first;
  int prev = sorted.first;
  for (int i = 1; i < sorted.length; i++) {
    final w = sorted[i];
    if (w == prev + 1) {
      prev = w;
      continue;
    }
    ranges.add(start == prev ? '$start周' : '$start-$prev周');
    start = w;
    prev = w;
  }
  ranges.add(start == prev ? '$start周' : '$start-$prev周');
  return ranges.join(',');
}

/// 单门课程模型
class Course {
  final String id;
  final String name;
  final String teacher;
  final String classroom;
  final int weekday; // 1=周一 ... 7=周日（pattern=fixed 时有效）
  final int startSlot; // 起始节次 1..12
  final int endSlot; // 结束节次 1..12
  final String weeks; // 周次描述，如 "1-16周" / "1-16周(单)"（旧格式，兼容保留）
  final int colorValue; // 卡片主题色（Color.value）
  final CourseSource source;
  /// v2.0.7：单/双周选项（默认每周）
  final CourseWeekType weekType;
  /// v2.0.7：固定某天 / 每天 / 工作日
  final CoursePattern pattern;

  const Course({
    required this.id,
    required this.name,
    this.teacher = '',
    this.classroom = '',
    required this.weekday,
    required this.startSlot,
    required this.endSlot,
    this.weeks = '',
    required this.colorValue,
    this.source = CourseSource.manual,
    this.weekType = CourseWeekType.every,
    this.pattern = CoursePattern.fixed,
  });

  Course copyWith({
    String? id,
    String? name,
    String? teacher,
    String? classroom,
    int? weekday,
    int? startSlot,
    int? endSlot,
    String? weeks,
    int? colorValue,
    CourseSource? source,
    CourseWeekType? weekType,
    CoursePattern? pattern,
  }) {
    return Course(
      id: id ?? this.id,
      name: name ?? this.name,
      teacher: teacher ?? this.teacher,
      classroom: classroom ?? this.classroom,
      weekday: weekday ?? this.weekday,
      startSlot: startSlot ?? this.startSlot,
      endSlot: endSlot ?? this.endSlot,
      weeks: weeks ?? this.weeks,
      colorValue: colorValue ?? this.colorValue,
      source: source ?? this.source,
      weekType: weekType ?? this.weekType,
      pattern: pattern ?? this.pattern,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'teacher': teacher,
        'classroom': classroom,
        'weekday': pattern == CoursePattern.fixed ? weekday : (pattern == CoursePattern.daily ? 0 : -1),
        'startSlot': startSlot,
        'endSlot': endSlot,
        'weeks': weeks,
        'colorValue': colorValue,
        'source': source.name,
        'weekType': weekType.name,
        'pattern': pattern.name,
      };

  factory Course.fromJson(Map<String, dynamic> json) {
    final weekTypeRaw = (json['weekType'] as String?) ?? '';
    final patternRaw = (json['pattern'] as String?) ?? '';
    final weekday = (json['weekday'] as num?)?.toInt() ?? 1;
    // v2.4.0：id 宽松解析——历史上 `json['id'] as String` 会在脏数据上抛异常，
    // 被上层 catch 吞掉后整份课表被清空。缺失/非字符串时用字段指纹生成稳定 id。
    var id = (json['id'] ?? '').toString().trim();
    if (id.isEmpty) {
      id = 'legacy_${_stableHash('${json['name']}|$weekday|${json['startSlot']}|${json['weeks']}')}';
    }
    // 🔴 节次夹到 1..12 且 end >= start。
    //    此前脏数据（0 / 13 / 99）会让课表网格 `blocks.indexWhere(...)` 返回 -1，
    //    那门课被静默丢弃 —— 存进了课表但格子上看不见，用户只会觉得「课少了」。
    final rawStart = (json['startSlot'] as num?)?.toInt() ?? 1;
    final rawEnd = (json['endSlot'] as num?)?.toInt() ?? 1;
    final startSlot = rawStart.clamp(1, 12);
    final endSlot = rawEnd.clamp(startSlot, 12);
    return Course(
      id: id,
      name: (json['name'] as String?) ?? '',
      teacher: (json['teacher'] as String?) ?? '',
      classroom: (json['classroom'] as String?) ?? '',
      weekday: weekday,
      startSlot: startSlot,
      endSlot: endSlot,
      weeks: (json['weeks'] as String?) ?? '',
      colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xFF667EEA,
      source: CourseSource.values.firstWhere(
        (e) => e.name == json['source'],
        orElse: () => CourseSource.manual,
      ),
      weekType: CourseWeekType.values.firstWhere(
        (e) => e.name == weekTypeRaw,
        orElse: () => CourseWeekTypeX.fromOldText((json['weeks'] as String?) ?? ''),
      ),
      pattern: CoursePattern.values.firstWhere(
        (e) => e.name == patternRaw,
        orElse: () {
          // 旧数据兼容：weekday=0 每天 / -1 工作日 / 其余固定
          if (weekday == 0) return CoursePattern.daily;
          if (weekday == -1) return CoursePattern.workday;
          return CoursePattern.fixed;
        },
      ),
    );
  }

  /// 当前课程在指定周是否上课（v2.0.7：单/双周选项与旧文本格式都支持）。
  bool isActiveOnWeek(int week) {
    if (weekType == CourseWeekType.odd && week.isEven) return false;
    if (weekType == CourseWeekType.even && week.isOdd) return false;
    final set = parseWeeks(weeks);
    if (set == null) return true;
    return set.contains(week);
  }

  /// 该课程是否在 [weekday]（1=周一..7=周日）的教学周 [week] 当天上课。
  /// v2.3.1：唯一真相源——课表页/上课提醒/桌面小组件共用，
  /// 此前同一段 switch 判定在三个文件各有一份拷贝。
  bool occursOn(int weekday, int week) {
    if (!isActiveOnWeek(week)) return false;
    return switch (pattern) {
      CoursePattern.fixed => this.weekday == weekday,
      CoursePattern.daily => true,
      CoursePattern.workday => weekday >= 1 && weekday <= 5,
    };
  }
}

/// 课程表调色板：复刻参考 App A（掌上徐工）的 24 色浅色调色板。
const List<int> coursePalette = [
  0xFFF8D2D7, // 粉红
  0xFFD2E5F8, // 浅蓝
  0xFFD2F0E5, // 薄荷
  0xFFF8F3D2, // 奶黄
  0xFFE5D2F8, // 浅紫
  0xFFF8E5D2, // 蜜桃
  0xFFF2C6D0, // 玫瑰
  0xFFC6E0F2, // 天蓝
  0xFFC6F2E0, // 青绿
  0xFFF2F0C6, // 浅黄
  0xFFE0C6F2, // 藕紫
  0xFFF2E0C6, // 杏色
  0xFFEBBFC9, // 豆沙
  0xFFBFD8EB, // 雾蓝
  0xFFBFEBDC, // 湖绿
  0xFFEBE8BF, // 橄榄黄
  0xFFD8BFEB, // 丁香
  0xFFEBD8BF, // 卡其
  0xFFF6D9DF, // 樱粉
  0xFFD9EAF6, // 冰蓝
  0xFFD9F6EC, // 嫩绿
  0xFFF6F4D9, // 奶白
  0xFFEAD9F6, // 薰衣草
  0xFFF6EAD9, // 浅棕
];

/// 旧版饱和调色板：仅用于一次性迁移到浅色调色板。
const List<int> coursePaletteLegacy = [
  0xFF667EEA,
  0xFF764BA2,
  0xFF10B981,
  0xFF3B82F6,
  0xFFEC4899,
  0xFF14B8A6,
  0xFF8B5CF6,
  0xFFF97316,
  0xFF0EA5E9,
  0xFFEF4444,
  0xFF22C55E,
  0xFFA855F7,
];

/// 旧版饱和色迁移到复刻 App A 的浅色调色板（按索引对应），其余颜色原样返回。
int migrateCourseColor(int value) {
  final idx = coursePaletteLegacy.indexOf(value);
  if (idx >= 0 && idx < coursePalette.length) return coursePalette[idx];
  return value;
}

// ---------------- 自动分色：暖色优先（v1.7.1）----------------
//
// 用户要求：「优化色彩的随机化，暖色优先」。
//
// 按色相把调色板劈成两组（各 12 色）：暖色 = 红/橙/黄/粉系，其余为冷色。
// 单独列出而不是复用调色板顺序 —— 调色板的顺序是给课程表单色点看的，
// 不该被分配策略绑住。

/// 暖色 12 色（粉 / 玫瑰 / 豆沙 / 樱粉 / 奶黄 / 浅黄 / 橄榄黄 / 奶白 / 蜜桃 / 杏色 / 卡其 / 浅棕）。
const List<int> courseWarmColors = <int>[
  0xFFF8D2D7, 0xFFF2C6D0, 0xFFEBBFC9, 0xFFF6D9DF,
  0xFFF8F3D2, 0xFFF2F0C6, 0xFFEBE8BF, 0xFFF6F4D9,
  0xFFF8E5D2, 0xFFF2E0C6, 0xFFEBD8BF, 0xFFF6EAD9,
];

/// 冷色 12 色（浅蓝 / 天蓝 / 雾蓝 / 冰蓝 / 薄荷 / 青绿 / 湖绿 / 嫩绿 / 浅紫 / 藕紫 / 丁香 / 薰衣草）。
const List<int> courseCoolColors = <int>[
  0xFFD2E5F8, 0xFFC6E0F2, 0xFFBFD8EB, 0xFFD9EAF6,
  0xFFD2F0E5, 0xFFC6F2E0, 0xFFBFEBDC, 0xFFD9F6EC,
  0xFFE5D2F8, 0xFFE0C6F2, 0xFFD8BFEB, 0xFFEAD9F6,
];

/// 按课程名自动分色（暖色优先）。
///
/// 做法：3 份里 2 份落到暖色组、1 份落到冷色组 —— 整张课表偏暖但不至于
/// 清一色暖，同色组内仍靠哈希分散（不会全班一个色）。
///
/// ⚠️ 只影响**新分配**的颜色：已有课程的颜色是建档时写死在 `colorValue` 里的，
///    不迁移、不变色（老用户升级后课表不会突然换色）。
int colorForName(String name) {
  if (name.isEmpty) return coursePalette.first;
  final h = name.hashCode.abs();
  final pool = (h % 3 == 0) ? courseCoolColors : courseWarmColors;
  return pool[(h ~/ 3) % pool.length];
}

/// 根据背景色亮度返回合适的文字颜色
Color textOnColor(Color bg) {
  // 相对亮度（Rec. 601）
  final luminance =
      (0.299 * bg.red + 0.587 * bg.green + 0.114 * bg.blue) / 255;
  return luminance > 0.62 ? AppTheme.textPrimaryLight : Colors.white;
}

/// FNV-1a 稳定哈希（非负）：为缺失 id 的历史课程生成**跨运行稳定**的 id。
/// 不能直接用 [Object.hashCode]——Map/String 的 hashCode 在部分实现下不稳定，
/// 会导致同一门课每次启动换 id，进而重复导入。
int _stableHash(String source) {
  var hash = 0x811c9dc5;
  for (final unit in source.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0x7fffffff;
  }
  return hash;
}

/// 一门「教务课」与一门「本地课」的时间冲突。
///
/// 场景：同步/手动刷新时，教务下来的课与课表里已有的课（通常是手动加的）
/// 在**同一时段**撞上 —— 现实里很常见（重修、跨专业选修、教务发布时间差）。
/// 冲突不自动决定谁去谁留，交给用户去选。
class CourseConflict {
  const CourseConflict({required this.server, required this.local});

  /// 本次从教务抓到的课。
  final Course server;

  /// 课表里原本就有的课（非教务来源，通常是手动添加的）。
  final Course local;

  /// 「周三 第 3-4 节」——弹窗直接展示用。
  String get timeLabel {
    const days = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final d = (server.weekday >= 1 && server.weekday <= 7)
        ? days[server.weekday - 1]
        : '';
    return '$d 第 ${server.startSlot}-${server.endSlot} 节';
  }
}
