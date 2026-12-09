import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus/course_fetcher.dart';

/// 「这个学期没课」和「课表没解析出来」必须区分开。
///
/// 真实踩坑（2026-11-21，用真实账号查 2024-12 学期）：
/// 该学期 `kbList` 是空数组但 `xsxx` 学生信息齐全 —— 这是**确定答案**（没选课），
/// 旧逻辑却把它当解析失败，继续换参数重试 4 次，最后抛
/// 「未能解析课程表数据，请检查学期参数。最后响应：{qsxqj: 1, xsxx: {...
/// 整坨原始 JSON」。
/// 用户看到满屏花括号，合理推断是程序坏了；实际只是那个学期没课。
void main() {
  Map<String, dynamic> envelope({
    Object? kbList,
    Object? xsxx,
    Object? other,
  }) =>
      {
        'qsxqj': 1,
        'kbList': kbList,
        'xsxx': xsxx,
        ...?other as Map<String, dynamic>?,
      };

  final xsxx = {
    'XM': '某同学',
    'XH': '2538xxxx',
    'XNMC': '2024-2025',
    'XQM': '12',
  };

  test('kbList 为空且学生信息齐全 → 判定为「确实没课」', () {
    expect(
      CourseFetcher.isDefinitivelyEmpty(envelope(kbList: [], xsxx: xsxx)),
      isTrue,
    );
  });

  test('kbList 有课 → 不是空课表（正常路径不该走到这）', () {
    expect(
      CourseFetcher.isDefinitivelyEmpty(
        envelope(kbList: [
          {'kcmc': '高等数学', 'xqj': 1}
        ], xsxx: xsxx),
      ),
      isFalse,
    );
  });

  test('缺 xsxx → 不敢下结论，仍按解析失败处理', () {
    // 会话被弹回登录页、或站点改版时，往往只回来一个空壳；
    // 这种时候说「你没课」比说「解析失败」更误导人。
    expect(
      CourseFetcher.isDefinitivelyEmpty(envelope(kbList: [], xsxx: null)),
      isFalse,
    );
    expect(
      CourseFetcher.isDefinitivelyEmpty(envelope(kbList: [], xsxx: {})),
      isFalse,
    );
  });

  test('kbList 不是数组（结构变了）→ 不认', () {
    expect(
      CourseFetcher.isDefinitivelyEmpty(
          envelope(kbList: 'null', xsxx: xsxx)),
      isFalse,
    );
    expect(
      CourseFetcher.isDefinitivelyEmpty(envelope(xsxx: xsxx)),
      isFalse,
    );
  });

  test('整份响应完全不含教务字段 → 不认', () {
    expect(CourseFetcher.isDefinitivelyEmpty(const {}), isFalse);
  });
}
