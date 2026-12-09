import '../models/course_model.dart';
import 'campus/sygl_client.dart';

/// 实验课（[SyglLab]）→ 课表课程（[Course]）的转换。
///
/// 单独抽出来是为了**能离线测试**：`SyglClient` 整条链路要真账号 + 校内网络，
/// 但「实验课条目长什么样、转成课程后落在第几格、周次对不对」这些判断
/// 完全可以在本机用构造出来的 [SyglLab] 断言。
class LabCourseMapper {
  LabCourseMapper._();

  /// 实验课统一用紫色：课表上一眼能认出「这是导入的实验」，
  /// 与教务课的暖色系区分开，混排时不会看串行。
  static const int labColorValue = 0xFF8B5CF6;

  /// 单条实验 → 课程。
  ///
  /// 🔴 `source` 必须是 [CourseSource.imported]：
  ///    教务同步（`mergeServerCoursesInto`）只替换 `source == server` 的课，
  ///    标成 server 会让下次登录教务时把这批实验课当成「上一轮的教务课」删掉。
  static Course toCourse(SyglLab lab) {
    // 周次缺失时按整学期算 —— 实验课表多数不给周次，
    // 留空会被网格当成「不上」而整门课消失（比多显示几周更糟）。
    final weeks = lab.weeks.isNotEmpty ? lab.weeks : '1-20周';
    // id 把「教室」也并入签名：用户统一改过实验室之后 place 变了，
    // id 也要跟着变，否则按 id 去重会把改过的那条当成重复吞掉。
    final signature = '${lab.name}|${lab.weekday}|${lab.startSlot}|'
        '${lab.endSlot}|$weeks|${lab.time}|${lab.place}';
    return Course(
      id: 'lab_${_fnv1a(signature)}',
      name: lab.name,
      teacher: lab.teacher,
      classroom: lab.place,
      weekday: lab.weekday,
      startSlot: lab.startSlot,
      // 结束节缺失时按 1 节处理：宁可画一格，也不要整门课从网格上消失。
      endSlot: lab.safeEndSlot,
      weeks: weeks,
      colorValue: labColorValue,
      source: CourseSource.imported,
    );
  }

  /// 批量转换，并按 id 去重（同一门实验可能被站点重复返回）。
  static List<Course> toCourses(Iterable<SyglLab> labs) {
    final byId = <String, Course>{};
    for (final lab in labs) {
      final c = toCourse(lab);
      byId.putIfAbsent(c.id, () => c);
    }
    return byId.values.toList();
  }

  /// FNV-1a 32 位。
  ///
  /// 不用 `String.hashCode`：它在不同 Dart 运行时/版本间**不保证稳定**，
  /// 而这里的 id 要落盘、要跨次启动去重；hashCode 一变，
  /// 同一条实验每次打开都会被当成新课再插一遍。
  static String _fnv1a(String s) {
    var hash = 0x811C9DC5;
    for (final unit in s.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}
