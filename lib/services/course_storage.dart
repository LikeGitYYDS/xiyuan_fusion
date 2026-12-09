import 'academic_session.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/course_model.dart';
import '../models/course_table.dart';
import 'course_reminder_service.dart';
import 'storage_service.dart';
import 'widget_sync_service.dart';

/// 课程表本地存储：用 SharedPreferences 持久化课程列表（自主添加 + 教务导入）。
///
/// 本版起支持**多份课表档案**。所有既有方法（[loadCourses] / [saveCourses] /
/// [loadSemesterStart] …）一律只作用于**当前激活的那一份**，签名不变 ——
/// 课表页、首页今日课程、上课提醒、课表待办、桌面小组件都不需要改。
class CourseStorage {
  /// ⚠️ 下面这几个键是**老结构**（一份课表的时代）。多课表改造后它们只用于
  /// **一次性搬家**，搬完**保留不删** —— 万一要回滚，原始数据还在。
  static const String _key = 'course_table_courses';
  static const String _keyBak = 'course_table_courses_bak';

  // ==================== 多份课表（课表档案） ====================
  //
  // 结构：`{ version: 2, activeId: 't_x', tables: [ CourseTable.toJson(), … ] }`

  static const String _kTables = 'course_tables_v2';
  static const String _kTablesBak = 'course_tables_v2_bak';

  /// 进程内单调递增序号，只为兜住 id 撞车（见 [_newTableId]）。
  static int _tableSeq = 0;

  /// 生成课表 id。
  ///
  /// 🔴 **必须带自增序号**，不能只用时间戳。Dart 的 `DateTime.now()` 在
  /// Windows 上精度是动态的（0.5ms ~ 15.6ms），同一毫秒内连建两份课表就会
  /// 拿到同一个 id。id 一撞：「切到哪一份」分不清，[deleteTable] 还会把
  /// 两份一起当目标删掉、然后抛 `Bad state: No element`。
  static String _newTableId() =>
      't_${DateTime.now().millisecondsSinceEpoch}_${_tableSeq++}';

  /// 仅供测试：连续生成一个 id（时间精度问题只能靠同步连调复现）。
  @visibleForTesting
  static String newTableIdForTest() => _newTableId();

  /// 读出全部课表 + 当前激活的 id。
  ///
  /// 抗损坏顺序：主键 → 备份键 → 从老结构搬家 → 空的一份。
  static Future<({List<CourseTable> tables, String activeId})> _loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final raw in [prefs.getString(_kTables), prefs.getString(_kTablesBak)]) {
      final parsed = _parseTables(raw);
      if (parsed != null) return parsed;
    }
    return _migrateLegacy(prefs);
  }

  /// 解析多表 JSON；不像样就返回 null（交给下一顺位）。
  static ({List<CourseTable> tables, String activeId})? _parseTables(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final arr = j['tables'];
      if (arr is! List) return null;
      final tables = <CourseTable>[];
      for (final e in arr) {
        final t = CourseTable.fromJson(e);
        if (t != null) tables.add(t); // 单份坏掉只跳过它
      }
      if (tables.isEmpty) return null;
      var active = (j['activeId'] ?? '').toString();
      // 激活的那份可能被删了/坏了 → 落到第一份，不能出现「没有激活表」这种状态
      if (!tables.any((t) => t.id == active)) active = tables.first.id;
      return (tables: tables, activeId: active);
    } catch (_) {
      return null;
    }
  }

  /// 老结构 → 一份「我的课表」。只在两个多表键都读不出来时走这里。
  /// 老键**不动**：不删、不改，纯粹读出来复制一份。
  static Future<({List<CourseTable> tables, String activeId})> _migrateLegacy(
      SharedPreferences prefs) async {
    final legacy = _parseCourses(prefs.getString(_key)) ??
        _parseCourses(prefs.getString(_keyBak)) ??
        <Course>[];

    final start = CourseTable.parseYmd(prefs.getString(_kSemesterStart));
    // 老结构里「来源」是个独立键。判定顺序与 loadSemesterStartConfirmed 一致，
    // 避免搬家前后行为不同。
    final src = prefs.getString(_kSemesterStartSource);
    final source = src == _srcUser
        ? CourseTable.srcUser
        : (src == _srcAuto
            ? CourseTable.srcAuto
            : (start == null ? CourseTable.srcAuto : CourseTable.srcUser));

    final t = CourseTable(
      id: _newTableId(),
      name: '我的课表',
      createdAt: DateTime.now(),
      courses: _migrateLegacyColors(legacy),
      semesterStart: start,
      semesterStartSource: source,
    );
    final tables = [t];
    await _writeAll(tables, t.id, prefs);
    return (tables: tables, activeId: t.id);
  }

  /// 一次性迁移：旧饱和调色板 → 复刻 App A 的浅色调色板。
  static List<Course> _migrateLegacyColors(List<Course> courses) =>
      courses.map((c) {
        final nv = migrateCourseColor(c.colorValue);
        return nv == c.colorValue ? c : c.copyWith(colorValue: nv);
      }).toList();

  /// 写回多表。覆盖前先把上一版整体挪进备份键。
  static Future<void> _writeAll(
    List<CourseTable> tables,
    String activeId, [
    SharedPreferences? prefsIn,
  ]) => AcademicSession.write(() async {
    final prefs = prefsIn ?? await SharedPreferences.getInstance();
    final current = prefs.getString(_kTables);
    final encoded = jsonEncode({
      'version': 2,
      'activeId': activeId,
      'tables': tables.map((t) => t.toJson()).toList(),
    });
    if (current != null && current.isNotEmpty && current != encoded) {
      try {
        await prefs.setString(_kTablesBak, current);
      } catch (_) {}
    }
    await prefs.setString(_kTables, encoded);
  });

  /// 覆盖**当前激活那份**的课程。保存后同步桌面小组件。
  static Future<void> saveCourses(List<Course> courses) => AcademicSession.write(() async {
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == all.activeId);
    if (idx < 0) return;
    final next = List<CourseTable>.of(all.tables);
    next[idx] = next[idx].copyWith(courses: courses);
    await _writeAll(next, all.activeId);
    unawaited(WidgetSyncService.syncTodayCourses());
  });

  /// 读取**当前激活那份**的课程（含一次性浅色调色板迁移）。
  ///
  /// v2.4.0 抗损坏：逐条解析——单条脏数据只跳过该条，不再整份丢弃。
  static Future<List<Course>> loadCourses() async {
    final snap = await loadActiveSnapshot();
    final t = snap.active;
    final migrated = _migrateLegacyColors(t.courses);
    if (migrated.length != t.courses.length ||
        !_sameColors(migrated, t.courses)) {
      await saveCourses(migrated);
    }
    return migrated;
  }

  /// **同源快照**：当前课表的课程 + 全部课表 + 开学日，一次读出。
  ///
  /// 🔴 为什么需要：[loadCourses] 与 [activeTable] 各自独立读一次存储，
  ///    两次读之间若 activeId 变了 → 课程来自 A 表、而表名/ID 来自 B 表
  ///    （顶栏写着 B 表名，格子画的是 A 表课程）。这里一次读出，杜绝撕裂。
  static Future<({
    List<Course> courses,
    List<CourseTable> tables,
    CourseTable active,
    DateTime? semesterStart,
  })> loadActiveSnapshot() async {
    final all = await _loadAll();
    final active = all.tables.firstWhere(
      (x) => x.id == all.activeId,
      orElse: () => all.tables.first,
    );
    // 开学日取自**当前激活那份课表**（每份课表各有一份），并对齐到周一 ——
    // 与 [loadSemesterStart] 的口径完全一致。
    final d = active.semesterStart;
    return (
      courses: active.courses,
      tables: all.tables,
      active: active,
      semesterStart: d == null ? null : mondayOf(DateTime(d.year, d.month, d.day)),
    );
  }

  static bool _sameColors(List<Course> a, List<Course> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].colorValue != b[i].colorValue) return false;
    }
    return true;
  }

  // -------------------- 多课表的增删改查 --------------------

  /// 列出全部课表（按创建时间先后）。
  static Future<List<CourseTable>> loadTables() async =>
      (await _loadAll()).tables;

  /// Add a validated transfer in one write. Existing tables and their courses stay intact.
  static Future<int> importTableCopies(List<CourseTable> incoming) async {
    if (incoming.isEmpty) return 0;
    final account = AcademicSession();
    final current = await _loadAll();
    account.check();
    String signature(CourseTable table) => jsonEncode([
      table.name, CourseTable.ymd(table.semesterStart), table.semesterStartSource,
      table.courses.map((course) => course.toJson()).toList(),
    ]);
    final seen = current.tables.map(signature).toSet();
    final added = <CourseTable>[];
    for (final table in incoming) {
      if (table.courses.isEmpty || !seen.add(signature(table))) continue;
      added.add(CourseTable(
        id: _newTableId(), name: table.name, courses: table.courses,
        createdAt: DateTime.now(), semesterStart: table.semesterStart,
        semesterStartSource: table.semesterStartSource, kind: CourseTable.kindImported,
      ));
    }
    if (added.isNotEmpty) await _writeAll([...current.tables, ...added], current.activeId);
    return added.length;
  }

  /// 当前激活的是哪一份。
  static Future<CourseTable> activeTable() async {
    final all = await _loadAll();
    return all.tables.firstWhere((t) => t.id == all.activeId);
  }

  /// 切换当前使用的课表。切完要由调用方负责联动（小组件 / 提醒 / 首页）。
  static Future<bool> switchTable(String id) async {
    final all = await _loadAll();
    if (!all.tables.any((t) => t.id == id)) return false;
    if (all.activeId == id) return true;
    await _writeAll(all.tables, id);
    return true;
  }

  /// 新建一份课表并**立刻切过去**（导入新课表用完就是这个状态）。返回新 id。
  static Future<String> createTable({
    required String name,
    List<Course> courses = const <Course>[],
    DateTime? semesterStart,
    String semesterStartSource = CourseTable.srcAuto,
    /// 课表来源：导入他人/班级的传 [CourseTable.kindImported] —— 这份不会被
    /// 「我的教务」同步写入。
    String kind = CourseTable.kindOwn,
  }) async {
    final all = await _loadAll();
    final safeName = name.trim().isEmpty ? '未命名课表' : name.trim();

    // 🔴 只有一份、且那份是**完全空的占位**时，直接改它，不再多造一份。
    //    空占位是首次安装/刚搬完家自动建的，用户从没见过它 —— 不复用的话，
    //    新用户导入第一份课表后会看到两张表（一张空的 + 一张刚导入的）。
    final only = all.tables.length == 1 ? all.tables.first : null;
    if (only != null && only.courses.isEmpty && only.semesterStart == null) {
      final filled = CourseTable(
        id: only.id,
        name: safeName,
        createdAt: only.createdAt,
        courses: List<Course>.of(courses),
        semesterStart: semesterStart,
        semesterStartSource:
            semesterStart == null ? CourseTable.srcAuto : semesterStartSource,
        kind: kind,
      );
      await _writeAll([filled], filled.id);
      return filled.id;
    }

    final t = CourseTable(
      id: _newTableId(),
      name: safeName,
      createdAt: DateTime.now(),
      courses: List<Course>.of(courses),
      semesterStart: semesterStart,
      semesterStartSource:
          semesterStart == null ? CourseTable.srcAuto : semesterStartSource,
      // 🔴 new 分支也要带上 kind（导入的课表必须标记 imported），
      //    否则刷新时 resolveSyncTargetId 会认为它就是「我的课表」，
      //    直接把我的教务课表灌进去。
      kind: kind,
    );
    await _writeAll([...all.tables, t], t.id);
    return t.id;
  }

  /// 给一份课表改名。
  static Future<bool> renameTable(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == id);
    if (idx < 0) return false;
    final next = List<CourseTable>.of(all.tables);
    next[idx] = next[idx].copyWith(name: trimmed);
    await _writeAll(next, all.activeId);
    return true;
  }

  /// 删除一份课表。
  ///
  /// **最后一份不许删**；删掉的正好是当前激活那份时，自动切到剩下的第一份。
  static Future<bool> deleteTable(String id) async {
    final all = await _loadAll();
    if (all.tables.length <= 1) return false;
    final next = all.tables.where((t) => t.id != id).toList();
    if (next.length == all.tables.length) return false; // id 不存在
    // 兜底：万一 id 撞车把整列都过滤掉了，宁可拒绝删也不能留下空列表
    if (next.isEmpty) return false;
    final active =
        next.any((t) => t.id == all.activeId) ? all.activeId : next.first.id;
    await _writeAll(next, active);
    return true;
  }

  /// 解析课程 JSON 列表。**空值/整串非法都返回 null**；单条非法只跳过该条。
  ///
  /// 🔴 空值必须返回 null 而不是 []，否则调用方
  /// `_parseCourses(_key) ?? _parseCourses(_keyBak) ?? <Course>[]`
  /// 的**备份键兜底永远走不到** —— 主键一旦损坏就成了「空课表」，静默丢数据。
  static List<Course>? _parseCourses(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final out = <Course>[];
      for (final e in decoded) {
        try {
          if (e is Map<String, dynamic>) {
            out.add(Course.fromJson(e));
          } else if (e is Map) {
            out.add(Course.fromJson(Map<String, dynamic>.from(e)));
          }
        } catch (err) {
          debugPrint('跳过损坏的课程记录: $err');
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// 新增或更新一门课程
  static Future<List<Course>> upsertCourse(Course course) async {
    final courses = await loadCourses();
    final idx = courses.indexWhere((c) => c.id == course.id);
    if (idx >= 0) {
      courses[idx] = course;
    } else {
      courses.add(course);
    }
    await saveCourses(courses);
    return courses;
  }

  /// 把一批「外来课」（PDF / 实验课 / 别人课表）追加进**当前激活那份**课表。
  ///
  /// 与 [mergeServerCourses] 的区别：教务同步会**先删掉**上次同步的课再加新的，
  /// 那是「整份替换」语义；这里的课程来源是 `imported`，属于用户自己主动搬进来
  /// 的东西，教务下次同步不会碰它们（同步只摘 `source == server`），所以只做
  /// 「去重后追加」（「追加」语义）。
  ///
  /// 去重沿用冲突签名补上周次的口径：同一门课不同周次段（如「1-7周 陈泽」+
  /// 「8周 喻小勇」）必须都能进来，否则后一段会被当成重复丢掉。
  ///
  /// 返回**实际新增**的条数（全重复时返回 0，且不落盘）。
  static Future<int> appendImportedCourses(List<Course> incoming) async {
    if (incoming.isEmpty) return 0;
    final courses = await loadCourses();
    final seen = courses.map(courseConflictKey).toSet();
    final fresh = <Course>[];
    for (final c in incoming) {
      if (seen.add(courseConflictKey(c))) fresh.add(c);
    }
    if (fresh.isEmpty) return 0;
    await saveCourses([...courses, ...fresh]);
    return fresh.length;
  }

  /// 删除一门课程
  static Future<List<Course>> deleteCourse(String id) async {
    final courses = await loadCourses();
    courses.removeWhere((c) => c.id == id);
    await saveCourses(courses);
    return courses;
  }

  /// 冲突课签名：用户在冲突弹窗里选择删除的教务课按此签名持久化，
  /// 同步时过滤 —— 否则教务下次仍下发，用户删过的冲突课会复活。
  /// 用业务字段而非 id：id 由导入方生成（imp_ / sync_ 前缀不统一）。
  static String courseConflictKey(Course c) =>
      '${c.name}|${c.teacher}|${c.weekday}|${c.startSlot}|${c.endSlot}|${c.weeks}';

  /// 冲突**组**的签名：组内各课签名**排序后**拼接（与组内顺序无关）。
  static String conflictGroupKey(List<Course> group) {
    final parts = group.map(courseConflictKey).toList()..sort();
    return parts.join('&');
  }

  /// 过滤掉「用户已选择删除」的教务课（冲突解决弹窗的落点）。
  static Future<List<Course>> dropIgnored(List<Course> serverCourses) async {
    if (serverCourses.isEmpty) return serverCourses;
    final dropped = await StorageService.loadDroppedCourseKeys();
    if (dropped.isEmpty) return serverCourses;
    return serverCourses
        .where((c) => !dropped.contains(courseConflictKey(c)))
        .toList();
  }

  /// 用教务系统返回的课程替换所有「server」来源的课程，保留 manual / imported
  static Future<List<Course>> mergeServerCourses(List<Course> serverCourses) async {
    final courses = await loadCourses();
    // 先过滤用户此前选择删除的冲突课（否则同步后它们会复活）
    final incoming = await dropIgnored(serverCourses);
    // ⚠️ 空列表直接返回：导入失败/解析失败时若照常「先删后加」，
    //    会把上次成功导入的课表整份清空（用户看到的就是「导入后课表没了」）。
    if (incoming.isEmpty) return courses;
    courses.removeWhere((c) => c.source == CourseSource.server);
    courses.addAll(incoming);
    await saveCourses(courses);
    return courses;
  }

  /// 把教务抓来的课合并进**指定**课表（不是「当前激活那份」）。
  ///
  /// 配合 [resolveSyncTargetId] 用：用户导入他人课表并切过去后，
  /// 同步必须仍然写回**自己的**那份。
  static Future<({List<Course> merged, List<CourseConflict> conflicts})>
      mergeServerCoursesInto(
    String tableId,
    List<Course> serverCourses,
  ) async {
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == tableId);
    if (idx < 0) {
      return (merged: const <Course>[], conflicts: const <CourseConflict>[]);
    }
    final target = all.tables[idx];
    final incoming = await dropIgnored(serverCourses);
    // 空列表直接返回：导入失败/解析失败时不能「先删后加」把课表清空。
    if (incoming.isEmpty) {
      return (merged: target.courses, conflicts: const <CourseConflict>[]);
    }
    // 先把旧的教务课摘掉 —— 剩下的就是「本地课」（手动的），也是冲突排查对象。
    final locals = List<Course>.of(target.courses)
      ..removeWhere((c) => c.source == CourseSource.server);
    final conflicts = detectConflicts(locals, incoming);
    final courses = List<Course>.of(locals)..addAll(incoming);
    final next = List<CourseTable>.of(all.tables);
    next[idx] = target.copyWith(courses: courses);
    await _writeAll(next, all.activeId);
    // 目标可能不是当前激活那份 —— 但小组件显示的是哪份由它自己决定，
    // 统一通知一次最省事（内容变了就该重算）。
    unawaited(WidgetSyncService.syncTodayCourses());
    return (merged: courses, conflicts: conflicts);
  }

  /// 两门课「可能在同一个格子」的星期几候选集。
  ///
  /// 「每天」覆盖 1..7，「工作日」覆盖 1..5，固定周课只覆盖自己的 weekday。
  static Iterable<int> _weekdayCandidates(Course a, Course b) {
    final da = switch (a.pattern) {
      CoursePattern.daily => const <int>[1, 2, 3, 4, 5, 6, 7],
      CoursePattern.workday => const <int>[1, 2, 3, 4, 5],
      CoursePattern.fixed => <int>[a.weekday],
    };
    final db = switch (b.pattern) {
      CoursePattern.daily => const <int>[1, 2, 3, 4, 5, 6, 7],
      CoursePattern.workday => const <int>[1, 2, 3, 4, 5],
      CoursePattern.fixed => <int>[b.weekday],
    };
    return da.where(db.contains);
  }

  /// 检出 [incoming]（本次教务课）与 [existing]（本地课）的**时间冲突**。
  ///
  /// 判定：星期相同 + 节次区间有交集 + **存在某一周两门都上**
  /// （周次判定复用 [Course.occursOn]，与课表网格同一口径，不另写一套）。
  static List<CourseConflict> detectConflicts(
    List<Course> existing,
    List<Course> incoming,
  ) {
    final out = <CourseConflict>[];
    for (final s in incoming) {
      for (final l in existing) {
        if (s.endSlot < l.startSlot || l.endSlot < s.startSlot) continue;
        // 改为「星期几有交集」，不再直接比较 weekday 字段：
        // pattern=每日 存 0、工作日 存 -1，固定周课存 1..7 —— 0/-1 与 1..7
        // 永不相等，导致「每天 5-6 节」与「周一 5-6 节」叠在网格上却不报冲突。
        var overlapWeek = false;
        for (final wd in _weekdayCandidates(s, l)) {
          if (s.occursOn(wd, 1) && l.occursOn(wd, 1)) {
            overlapWeek = true;
            break;
          }
        }
        if (!overlapWeek) continue;
        var overlapSlotWeek = false;
        for (var w = 1; w <= maxTeachingWeek; w++) {
          if (s.isActiveOnWeek(w) && l.isActiveOnWeek(w)) {
            overlapSlotWeek = true;
            break;
          }
        }
        if (overlapSlotWeek) out.add(CourseConflict(server: s, local: l));
      }
    }
    return out;
  }

  /// 检出**教务课表自己内部**的重叠。
  ///
  /// 和 [detectConflicts] 的区别：那个是「教务 vs 本地手动课」，
  /// 这个是**教务下发的课程互相撞车** —— 比如某个晚上排了两门 9-10 节的课。
  /// 这种情况用户改不了教务，但**必须让他知道**，否则课表上两门叠在一起
  /// 看着像 App 出错。返回的每对里 server / local 两个字段都来自教务课。
  static List<CourseConflict> detectSelfConflicts(List<Course> incoming) {
    final out = <CourseConflict>[];
    for (var i = 0; i < incoming.length; i++) {
      for (var j = i + 1; j < incoming.length; j++) {
        final a = incoming[i];
        final b = incoming[j];
        if (a.endSlot < b.startSlot || b.endSlot < a.startSlot) continue;
        var overlapWeek = false;
        for (final wd in _weekdayCandidates(a, b)) {
          if (a.occursOn(wd, 1) && b.occursOn(wd, 1)) {
            overlapWeek = true;
            break;
          }
        }
        if (!overlapWeek) continue;
        var overlapSlotWeek = false;
        for (var w = 1; w <= maxTeachingWeek; w++) {
          if (a.isActiveOnWeek(w) && b.isActiveOnWeek(w)) {
            overlapSlotWeek = true;
            break;
          }
        }
        if (overlapSlotWeek) out.add(CourseConflict(server: a, local: b));
      }
    }
    return out;
  }

  /// 按 id 批量删除**指定课表**里的课程（冲突解决用）。
  static Future<List<Course>> removeCoursesFrom(
    String tableId,
    Iterable<String> ids,
  ) async {
    final kill = ids.toSet();
    if (kill.isEmpty) return const <Course>[];
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == tableId);
    if (idx < 0) return const <Course>[];
    final target = all.tables[idx];
    final courses =
        target.courses.where((c) => !kill.contains(c.id)).toList(growable: false);
    final next = List<CourseTable>.of(all.tables);
    next[idx] = target.copyWith(courses: courses);
    await _writeAll(next, all.activeId);
    unawaited(WidgetSyncService.syncTodayCourses());
    return courses;
  }

  /// 当前激活课表的 id。
  static Future<String> activeTableId() async => (await _loadAll()).activeId;

  /// 自动更新 / 手动刷新**应该写哪一份课表**？
  ///
  /// 规则：
  ///   ① 当前激活的那份是「本人的课表」→ 写它（常见情形，行为与以前一致）；
  ///   ② 激活的不是本人的（在看导入的班级课表）→ 写**唯一那份本人的**；
  ///   ③ 一份「本人的课表」都没有 → 返回 null，调用方提示、**不写任何表**
  ///      （绝不能拿我的教务去覆盖导入的别人的课表）。
  static Future<String?> resolveSyncTargetId() async {
    final all = await _loadAll();
    if (all.tables.isEmpty) return null;
    final own = all.tables.where((t) => t.syncableByMyCampus).toList();
    if (own.isEmpty) return null;
    final idx = all.tables.indexWhere((t) => t.id == all.activeId);
    if (idx >= 0 && all.tables[idx].syncableByMyCampus) {
      return all.tables[idx].id;
    }
    return own.first.id;
  }

  // ---------------- 开学日期（教学周基准） ----------------

  /// ⚠️ 老结构里的**全局**开学日键，多课表后只用于搬家，保留不删。
  static const String _kSemesterStart = 'course_semester_start';

  /// 读取**当前激活那份**的开学日期（仅日期，无时分秒）。未设置返回 null。
  /// 统一对齐到周一：教学周以周一为界，历史数据可能存了非周一（9.7 bug 修复）。
  static Future<DateTime?> loadSemesterStart() async {
    final d = (await activeTable()).semesterStart;
    if (d == null) return null;
    return mondayOf(DateTime(d.year, d.month, d.day));
  }

  /// 保存**当前激活那份**的开学日期（仅日期）。
  ///
  /// [byUser]：用户在界面上选的传 true；导入时按学期估的传 false。
  /// 这个区别记在 [CourseTable.semesterStartSource] 里，决定以后要不要
  /// 提醒「请确认第 1 周」——机器填的不能算用户定过。
  static Future<void> saveSemesterStart(DateTime date,
      {bool byUser = false}) async {
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == all.activeId);
    if (idx < 0) return;
    final aligned = mondayOf(DateTime(date.year, date.month, date.day));
    final next = List<CourseTable>.of(all.tables);
    next[idx] = next[idx].copyWith(
      semesterStart: aligned,
      semesterStartSource: byUser ? CourseTable.srcUser : CourseTable.srcAuto,
    );
    await _writeAll(next, all.activeId);
    // 🔴 开学日决定教学周，而教学周决定「今天上哪几门」（单双周！）→
    //    小组件必须重推，否则它会照旧周次渲染，甚至整门课都不该出现。
    unawaited(WidgetSyncService.syncTodayCourses());
    // 🔴 上课提醒更必须重排，而且只能在这个唯一出口做：
    //    rescheduleAll 按 teachingWeek(day, semesterStart) 决定未来 7 天
    //    哪几门课要响；开学日一改，原来排的单双周课就全错。
    //    （原来的调用方逐个补这一步相当于埋漏洞，所以收进这里。）
    unawaited(CourseReminderService.rescheduleAll());
  }

  /// ⚠️ 老结构里的全局来源键，多课表后只用于搬家（见 [_migrateLegacy]）。
  static const String _kSemesterStartSource = 'course_semester_start_source';
  static const String _srcUser = 'user';
  static const String _srcAuto = 'auto';

  /// 用户**是否定过**「第 1 周从哪天开始」（**当前激活那份**）。
  ///
  /// 判定：来源 = user → 定过；= auto（机器填的）→ 没定过，该提醒。
  static Future<bool> loadSemesterStartConfirmed() async =>
      (await activeTable()).semesterStartConfirmedByUser;

  /// 记为「用户已确认」——**不动日期**。
  ///
  /// 调用方只在用户真选了日期时才调它：原来「直接关掉对话框」也被记成
  /// 「已确认」，开学日永远是自动估算值，差 1~2 周时教学周长期算错。
  static Future<void> markSemesterStartConfirmed() async {
    final all = await _loadAll();
    final idx = all.tables.indexWhere((t) => t.id == all.activeId);
    if (idx < 0) return;
    final next = List<CourseTable>.of(all.tables);
    next[idx] = next[idx].copyWith(semesterStartSource: CourseTable.srcUser);
    await _writeAll(next, all.activeId);
  }

  /// 回退到本周一（教学周以周一为界）
  ///
  /// 🔴 先把入参归一到当天零点再回退：调用方的 `DateTime.now()` 带时分秒，
  ///    不归零的话算出来的「周一」也是 20:45 这种时刻，之后
  ///    `add(Duration(days: n))` 一旦跨夏令时就会漂到前一天。
  static DateTime mondayOf(DateTime d) =>
      DateTime(d.year, d.month, d.day)
          .subtract(Duration(days: d.weekday - 1));

  /// 根据当前日期估算开学日期：第1学期（秋）**9/7**，第2学期（春）约 2/24，
  /// 均对齐到周一。
  ///
  /// 🔴 秋季基准是 **9/7 而不是 9/1**：9/1 那周不是第 1 周 —— 学院历年第 1 周
  /// 都落在 9 月 7 日那一周；用 9/1 会整整**多算一周**（9/1 常落在周二周三，
  /// mondayOf 之后还更靠前），用户看到「第 3 周」其实是第 2 周。
  ///
  /// 8 月（暑假尾）也归入秋季学期，否则 8 月下旬会被算成春季学期第 25+ 周。
  static DateTime defaultSemesterStart(DateTime now) {
    if (now.month >= 8) return mondayOf(DateTime(now.year, 9, 7));
    if (now.month >= 2) return mondayOf(DateTime(now.year, 2, 24));
    return mondayOf(DateTime(now.year - 1, 9, 7));
  }

  /// [defaultSemesterStart] 的**反函数**：按当前日期推出该查哪个学年 / 学期。
  ///
  /// 返回 `(xnm, xqm)`，取值与教务接口一致：
  ///   · xqm = `'3'`  第1学期（秋，9 月开学）
  ///   · xqm = `'12'` 第2学期（春，次年 2 月开学）
  ///   · xnm 是**学年起始年**（2026-2027 学年第2学期 → xnm = `'2026'`）
  ///
  /// **为什么需要它**：原先「教务导入」面板把默认值写死成「当年 + 第1学期」，
  /// 人手动导入时会自己看下拉框，问题不大；改成自动同步后就没人看了 ——
  /// 2~7 月自动同步会去抓秋季学期的课，再覆盖掉用户正确的课表。
  static (String, String) semesterArgsFor(DateTime now) {
    if (now.month >= 8) return ('${now.year}', '3'); // 秋季学期，学年从今年起
    if (now.month >= 2) return ('${now.year - 1}', '12'); // 春季学期，学年从去年起
    return ('${now.year - 1}', '3'); // 1 月仍属去年秋季学期（寒假）
  }

  /// 硬上限（协议边界）：用户能看到的周数上限。
  static const int maxTeachingWeek = kMaxCourseWeeks;

  /// 计算教学周（第 1 周从开学日期所在周一开始）
  ///
  /// 🔴 这里必须有上限：用户在「调整开学日期」里可以选到 2020-01-01 这种日期，
  ///    不夹的话会算出上百周，而课表网格只有 [kMaxCourseWeeks] 页 ——
  ///    于是表头显示「第 132 周」、日期列画到 2022 年，格子却停在第 25 周。
  static int teachingWeek(DateTime now, DateTime start) {
    // 两边都归一到当天零点再算：Duration.inDays 是截断取整，
    // 带时分秒的 now 与零点 start 相减会少算一天（跨零点后周次不跳）。
    final diff = DateTime(now.year, now.month, now.day)
        .difference(DateTime(start.year, start.month, start.day))
        .inDays;
    if (diff < 0) return 1;
    return (diff ~/ 7 + 1).clamp(1, maxTeachingWeek);
  }

  /// 根据学年/学期自动估算开学日期，用于「自动定位」：
  /// 第1学期(xqm=3) → 当年 **9/7**；第2学期(xqm=12) → 学年次年 2/24
  /// （如 2025-2026 第2学期为 2026-02-24）。基准与 [defaultSemesterStart] 一致。
  static DateTime autoSemesterStart(String xnm, String xqm) {
    final year = int.tryParse(xnm) ?? DateTime.now().year;
    if (xqm == '12') return mondayOf(DateTime(year + 1, 2, 24));
    return mondayOf(DateTime(year, 9, 7));
  }

  /// 当前学期开始日的 ISO 字符串（供单双周判断使用）。
  /// [cached] 为页面内存中的开学日期，缺省时回退本地存储，再回退默认估算。
  static Future<String> semesterStartIso([DateTime? cached]) async {
    final s = cached ??
        await loadSemesterStart() ??
        defaultSemesterStart(DateTime.now());
    return '${s.year}-${s.month.toString().padLeft(2, '0')}-${s.day.toString().padLeft(2, '0')}';
  }

  // ---------------- 节次时刻表（供「课程结束自动完成」判定） ----------------

  /// 默认节次→结束时刻表（与 course_grid_widgets.dart 的 kDefaultCourseBlocks 末段一致）。
  static const Map<int, String> _defaultSlotEnd = {
    1: '08:45', 2: '09:40', 3: '10:55', 4: '11:50',
    5: '14:30', 6: '15:25', 7: '16:40', 8: '17:35',
    9: '19:30', 10: '20:25', 11: '21:20', 12: '22:25',
  };

  /// 读取节次→结束时刻表：优先用户自定义时间块（取每块 time 的末段），未设置回退默认。
  static Future<Map<int, String>> loadSlotEndMap() async {
    final map = Map<int, String>.of(_defaultSlotEnd);
    try {
      final blocks = await loadTimeBlocks();
      if (blocks != null) {
        for (final b in blocks) {
          final start = (b['start'] as num?)?.toInt();
          final end = (b['end'] as num?)?.toInt();
          final time = (b['time'] as String?) ?? '';
          final parts = time.split('\n');
          final last = parts.length > 1 ? parts[1].trim() : '';
          if (start == null || end == null || !last.contains(':')) continue;
          for (var s = start; s <= end && s <= 12; s++) {
            map[s] = last;
          }
        }
      }
    } catch (_) {
      // 解析失败用默认表
    }
    return map;
  }

  // ---------------- 上课时间块（可自定义） ----------------

  static const String _kTimeBlocks = 'course_time_blocks';

  /// 读取自定义上课时间块；未设置返回 null（页面回退默认表）。
  static Future<List<Map<String, dynamic>>?> loadTimeBlocks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kTimeBlocks);
    if (raw == null || raw.isEmpty) return null;
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) => e as Map<String, dynamic>).toList();
    } catch (_) {
      return null;
    }
  }

  /// 保存自定义上课时间块（已序列化为 JSON 列表）。
  static Future<void> saveTimeBlocks(List<Map<String, dynamic>> blocks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTimeBlocks, jsonEncode(blocks));
  }

  // ---------------- 课表显示设置（v1.1.0） ----------------

  /// 显示设置：**网格线**（默认开）、**非本周课程**（默认关）、**背景图**（默认无）。
  /// 用 JSON 存而不是独立 key：以后加字段不用改存储格式，缺字段自动补默认值。
  static const String _kDisplaySettings = 'course_display_settings_v1';

  /// 网格线开关的**内存缓存**：供网格绘制组件（course_grid_widgets）直接读取，
  /// 避免「页面 → 网格 → 单元格」逐层传参。由课表页加载/刷新显示设置时同步更新。
  static bool showGridLinesCache = true;

  /// 「显示非本周课程」开关的内存缓存（理由同 showGridLinesCache）。
  static bool showOtherWeeksCache = false;

  /// 课表背景图路径的内存缓存（空串 = 无背景图）。理由同上。
  static String backgroundImageCache = '';

  static Map<String, dynamic> defaultDisplaySettings() => <String, dynamic>{
        'showGridLines': true,
        'showOtherWeeks': false,
        'backgroundImage': '',
      };

  static Future<Map<String, dynamic>> loadDisplaySettings() async {
    final prefs = await SharedPreferences.getInstance();
    final base = defaultDisplaySettings();
    final raw = prefs.getString(_kDisplaySettings);
    if (raw == null || raw.isEmpty) return base;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final merged = <String, dynamic>{...base, ...j};
      // v1.1.1 一次性迁移：网格线默认开启。老数据里没有标记时（用户此前测试
      // 关过一次就一直关着，导致课表看不到任何网格线）统一置为开启，只做一次。
      if (merged['_gridDefaultOn'] != true) {
        merged['showGridLines'] = true;
        merged['_gridDefaultOn'] = true;
        await saveDisplaySettings(merged);
      }
      return merged;
    } catch (_) {
      return base; // 损坏则回落默认值，不影响课表可用
    }
  }

  static Future<void> saveDisplaySettings(Map<String, dynamic> s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDisplaySettings, jsonEncode(s));
  }
}
