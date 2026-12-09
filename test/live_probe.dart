import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xiyuan_pocket/models/academic_term.dart';
import 'package:xiyuan_pocket/models/course_table.dart';
import 'package:xiyuan_pocket/services/campus/campus_session.dart';
import 'package:xiyuan_pocket/services/campus/campus_store.dart';
import 'package:xiyuan_pocket/services/campus/cas_client.dart';
import 'package:xiyuan_pocket/services/campus/course_fetcher.dart';
import 'package:xiyuan_pocket/services/campus/jwgl_client.dart';
import 'package:xiyuan_pocket/services/campus/study_client.dart';
import 'package:xiyuan_pocket/services/campus/sygl_client.dart';
import 'package:xiyuan_pocket/services/course_storage.dart';
import 'package:xiyuan_pocket/services/lab_course_mapper.dart';

/// 校内网联调探针 —— **不进自动测试套件**（文件名不带 `_test` 后缀）。
///
/// 离线单测能锁住解析、映射、落库，但「教务到底还认不认这个参数」
/// 「实验课表接口有没有改名」只能真连。这个文件就是干这个的：
///
/// ```bash
/// # 校园网内（或 WebVPN）执行，凭据只走命令行参数，不落盘、不进仓库
/// flutter test test/live_probe.dart \
///   --dart-define=CAMPUS_USER=<学号> \
///   --dart-define=CAMPUS_PWD=<统一认证密码>
/// ```
///
/// ## 两个必须知道的坑（都实际踩过）
///
/// 1. **绝对不要 `TestWidgetsFlutterBinding.ensureInitialized()`**。
///    测试绑定会接管 `HttpOverrides`，把所有真实 HTTP 换成空响应 ——
///    表现为 `CasClient.login` 返回「验证码接口返回异常」，而同一个接口
///    用 curl 明明是 200 的合法 JSON。看起来像站点挂了，其实一个字节都没发出去。
///    同理别碰 `flutter_secure_storage`（测试环境无原生实现）：
///    所以这里自己建 `CampusSession`，不走会读凭据存储的 `LocalCampusService`。
/// 2. `sygl` 只开 80 端口，https 直接超时，是站点设计如此，不是网络问题。
///
/// ## 校园网自助服务（Dr.COM）不在这个文件里
///
/// 它由 Rust 原生核心实现（`rust/campus_network/src/self_service.rs`），
/// Windows 侧要先跑 `scripts/build_rust_windows.ps1` 才有 DLL。
/// 只想验账号密码是否有效时，按同一套三步协议用 curl 手工走即可：
///
/// ```bash
/// BASE=http://10.1.80.200:8080/Self
/// curl -s -c jar -b jar "$BASE/login/" -o login.html          # 取 hidden checkcode
/// curl -s -c jar -b jar "$BASE/login/randomCode?t=1"          # 必要预热，跳过必失败
/// CODE=$(grep -o 'name="checkcode"[^>]*value="[0-9]*"' login.html | grep -o '[0-9]\+' | head -1)
/// curl -s -b jar -b jar -D - -X POST "$BASE/login/verify" \
///   --data-urlencode "account=<学号>" \
///   --data-urlencode "password=$(printf '%s' '<密码>' | md5sum | cut -d' ' -f1)" \
///   --data-urlencode "checkcode=$CODE" --data-urlencode "code="
/// # 成功 = 302 Location: /Self/dashboard；失败 = 302 回 /login/
/// ```
void main() {
  const user = String.fromEnvironment('CAMPUS_USER');
  const pwd = String.fromEnvironment('CAMPUS_PWD');

  /// 教务链路：登录 → 课表（多学期）→ 成绩 → 考试 → 教材。
  test('教务', () async {
    if (user.isEmpty) {
      debugPrint('[LIVE] 跳过：缺少 --dart-define=CAMPUS_USER');
      return;
    }
    final s = CampusSession();
    final res = await CasClient.loginAndSso(s, user, pwd);
    debugPrint('[LIVE] login status=${res.status} note=${res.note}');
    if (!res.ok) return;

    for (final term in [('2025', '3'), ('2025', '12')]) {
      try {
        final sc = await CourseFetcher.fetch(s, term.$1, term.$2);
        debugPrint('[LIVE] 课表 ${term.$1}-${term.$2}: '
            'count=${sc['count']} emptyReason=${sc['emptyReason']}');
        if ((sc['courses'] as List).isNotEmpty) {
          final c0 = (sc['courses'] as List).first;
          debugPrint('[LIVE]   首条=${(c0 as Map)['name']} '
              '周${c0['weekday']} ${c0['slots']} ${c0['weeks']}');
        }
      } catch (e) {
        debugPrint('[LIVE] 课表 ${term.$1}-${term.$2} 失败: $e');
      }
    }

    try {
      final g = await JwglClient.fetchGrades(s);
      debugPrint('[LIVE] 成绩: 学期数=${(g['semesters'] as List?)?.length} '
          'student=${g['student']}');
      debugPrint('[LIVE]   汇总=${g['summary']}');
    } catch (e) {
      debugPrint('[LIVE] 成绩失败: $e');
    }

    try {
      final e = await JwglClient.queryExams(s, '2025', '12');
      debugPrint('[LIVE] 考试=${e['count']}');
    } catch (e) {
      debugPrint('[LIVE] 考试失败: $e');
    }

    try {
      final t = await JwglClient.queryTextbooks(s, '2025', '12');
      debugPrint('[LIVE] 教材=${t['count']}');
    } catch (e) {
      debugPrint('[LIVE] 教材失败: $e');
    }
  }, timeout: const Timeout(Duration(minutes: 6)));

  /// 实验课：登录 → 拉取 → 映射 → 存为新方案 → 读回。
  ///
  /// 最后一跳（读回）才是关键：前面几跳通了但落库字段错了，
  /// 用户看到的仍然是空课表。
  test('实验课导入全链路', () async {
    if (user.isEmpty) return;
    SharedPreferences.setMockInitialValues(<String, Object>{});

    final s = CampusSession();
    final err = await SyglClient.login(s, user, pwd);
    debugPrint('[LIVE] sygl login err=${err ?? "成功"} '
        'probeOk=${SyglClient.lastProbeOk} status=${SyglClient.lastStatus}');
    if (err != null) return;

    final r = await SyglClient.fetchLabs(s);
    debugPrint('[LIVE] labs=${r.labs.length} note=${r.note}');
    final courses = LabCourseMapper.toCourses(r.labs);
    debugPrint('[LIVE] mapped=${courses.length}');

    final id = await CourseStorage.createTable(
      name: '实验课联调',
      courses: courses,
      kind: CourseTable.kindImported,
      semesterStart: DateTime(2026, 9, 7),
    );
    final back = await CourseStorage.loadCourses();
    debugPrint('[LIVE] 建表=$id 读回=${back.length} '
        '（两者应相等，否则说明落库丢字段）');
    for (final c in back.take(5)) {
      debugPrint('[LIVE]   · ${c.name} 周${c.weekday} '
          '${c.startSlot}-${c.endSlot} ${c.weeks} @${c.classroom} src=${c.source}');
    }
  }, timeout: const Timeout(Duration(minutes: 4)));

  /// 我的学业：登录 → 抓培养方案树 → 逐节点拉课程。
  ///
  /// 这条链路最容易「静默失效」：教务改一次页面结构，正则就抓空，
  /// 界面只显示「暂未配置」而不报错。所以要用真实账号跑一遍，看
  /// mode / 板块数 / 课程数 / GPA 是否对得上学校页面。
  test('我的学业', () async {
    if (user.isEmpty) return;
    final s = CampusSession();
    final res = await CasClient.loginAndSso(s, user, pwd);
    debugPrint('[LIVE] 学业 login status=${res.status} note=${res.note}');
    if (!res.ok) return;

    final term = currentAcademicTerm();
    try {
      final a = await StudyClient.fetch(
        s,
        fallbackXnm: term.xnm,
        fallbackXqm: term.xqm,
      );
      debugPrint('[LIVE] 学业 mode=${a.mode.name} 板块=${a.blocks.length} '
          '课程=${a.allCourses.length} gpa=${a.gpa} '
          '计划=${a.totalCourses} 通过=${a.passedCourses} '
          '在读=${a.studyingCourses} 未修=${a.notStartedCourses} '
          '未过=${a.failedCourses}');
      debugPrint('[LIVE] 学业 专业=${a.major} 姓名=${a.studentName} '
          '要求学分=${a.requiredCredits} 已获=${a.earnedCredits} notice=${a.notice}');
      for (final b in a.blocks.take(12)) {
        debugPrint('[LIVE]   · ${b.name} ${b.courseCount}门 '
            '通过${b.passedCount} 学分合计${b.courseCredits}');
      }
      for (final c in a.allCourses.take(3)) {
        debugPrint('[LIVE]   · ${c.name} ${c.subtitleLine} '
            '${c.state.label} 成绩=${c.score}');
      }
    } catch (e) {
      debugPrint('[LIVE] 学业失败: $e');
    }
  }, timeout: const Timeout(Duration(minutes: 6)));

  /// 一卡通余额走**融合门户**会话，与教务是两套 cookie。
  test('一卡通', () async {
    if (user.isEmpty) return;
    try {
      final r = await LocalCampusService.fetchCardBalance(user, pwd);
      debugPrint('[LIVE] 一卡通=$r');
    } catch (e) {
      debugPrint('[LIVE] 一卡通失败: $e');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
