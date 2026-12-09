import 'dart:convert';

/// OCS 题目记录兼容适配层（纯 Dart，不碰数据库）。
///
/// 对齐上游 `ocsjs@09628b7` `packages/scripts/src/projects/background.ts`
/// 的 `QuestionCache`：
///
/// ```ts
/// type QuestionCache = { title: string; answer: string; from: string; homepage: string; ai?: boolean }
/// ```
///
/// 上游写入去重只比较 `title === title && answer === answer`（不 trim、不忽略
/// 大小写），`from / homepage / ai` 不参与。查找时才 `trim()` 后比较。
///
/// 本适配器照抄这条规则，但把「检索用的规整文本」单独存 [searchText]：
/// 入库保留**原始**题面与答案（公式、代码、多行文本不能变形），搜索才折叠空白。
class OcsQuestionRecord {
  const OcsQuestionRecord({
    required this.title,
    required this.answer,
    this.from = '',
    this.homepage = '',
    this.ai = OcsAiState.unknown,
  });

  /// 原始题面，逐字保留。
  final String title;

  /// 原始答案，逐字保留。
  final String answer;

  /// 来源名（上游 `from`），可为空串。
  final String from;

  /// 来源主页，只接受 http(s)，可为空串。
  final String homepage;

  final OcsAiState ai;

  /// 检索用文本：题面 + 答案折叠空白后拼接。
  String get searchText => '${normalizeForSearch(title)} ${normalizeForSearch(answer)}';

  Map<String, Object?> toUpstreamJson() => {
        'title': title,
        'answer': answer,
        'from': from,
        'homepage': homepage,
        if (ai != OcsAiState.unknown) 'ai': ai == OcsAiState.yes,
      };

  @override
  String toString() => 'OcsQuestionRecord($title / ${answer.length} 字)';
}

/// 上游 `ai?: boolean` 的三态。缺省不是 `false` —— 「不知道是不是 AI 写的」
/// 和「确定不是 AI 写的」在复习时是两件事，不能合并。
enum OcsAiState {
  yes('yes', 'AI'),
  no('no', '非 AI'),
  unknown('unknown', '未标注');

  const OcsAiState(this.code, this.label);

  final String code;
  final String label;

  static OcsAiState fromCode(String? code) {
    for (final s in values) {
      if (s.code == code) return s;
    }
    return OcsAiState.unknown;
  }

  static OcsAiState fromBool(bool? value) {
    if (value == null) return OcsAiState.unknown;
    return value ? OcsAiState.yes : OcsAiState.no;
  }
}

/// 单条记录的解析错误，`index` 从 1 开始对应「第几条」（面向学生，不是数组下标）。
class OcsRecordIssue {
  const OcsRecordIssue({required this.index, required this.message, this.preview});

  final int index;
  final String message;

  /// 能读出来的题面片段，帮助学生在长文里定位。
  final String? preview;

  @override
  String toString() => '第 $index 条：$message';
}

/// 解析结果。`fatal` 非空表示整份内容都读不了（不是 JSON、顶层类型不对）。
class OcsParseResult {
  const OcsParseResult({
    required this.records,
    required this.issues,
    this.fatal,
  });

  final List<OcsQuestionRecord> records;
  final List<OcsRecordIssue> issues;
  final String? fatal;

  bool get isFatal => fatal != null;
  bool get isEmpty => records.isEmpty && issues.isEmpty;
  int get invalidCount => issues.length;
}

/// 把学生粘贴的内容或文件内容解析成记录列表。
///
/// 接受单个对象或数组；`title`、`answer` 必须是非空字符串；`from`、`homepage`、
/// `ai` 可省略。错误定位到具体第几条，能读的条目照常返回 —— 界面上「只导入
/// 有效条目」依赖这一点。
OcsParseResult parseOcsRecords(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    return const OcsParseResult(
      records: [],
      issues: [],
      fatal: '没有内容。请粘贴 OCS 题目记录，或选择一个 JSON 文件。',
    );
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException catch (e) {
    return OcsParseResult(
      records: const [],
      issues: const [],
      fatal: '不是合法的 JSON（${e.message}，位置 ${e.offset}）。请检查是否漏了方括号或逗号。',
    );
  }

  final List<Object?> items;
  if (decoded is List) {
    items = decoded;
  } else if (decoded is Map<String, Object?>) {
    items = [decoded];
  } else {
    return OcsParseResult(
      records: const [],
      issues: const [],
      fatal: '顶层应是单条记录对象或记录数组，当前是 ${_typeName(decoded)}。',
    );
  }

  if (items.isEmpty) {
    return const OcsParseResult(
      records: [],
      issues: [],
      fatal: '记录数组是空的，没有可导入的内容。',
    );
  }

  final records = <OcsQuestionRecord>[];
  final issues = <OcsRecordIssue>[];
  for (var i = 0; i < items.length; i++) {
    final index = i + 1;
    final item = items[i];
    if (item is! Map<String, Object?>) {
      issues.add(OcsRecordIssue(
        index: index,
        message: '记录必须是对象，当前是 ${_typeName(item)}。',
      ));
      continue;
    }

    final title = item['title'];
    final answer = item['answer'];
    final previewSource = title is String && title.trim().isNotEmpty ? _clip(title) : null;

    if (title is! String) {
      issues.add(OcsRecordIssue(index: index, message: '缺少 title 或它不是字符串。'));
      continue;
    }
    if (title.trim().isEmpty) {
      issues.add(OcsRecordIssue(index: index, message: 'title 为空。'));
      continue;
    }
    if (answer is! String) {
      issues.add(OcsRecordIssue(
        index: index,
        message: '缺少 answer 或它不是字符串。',
        preview: previewSource,
      ));
      continue;
    }
    if (answer.trim().isEmpty) {
      issues.add(OcsRecordIssue(
        index: index,
        message: 'answer 为空。',
        preview: previewSource,
      ));
      continue;
    }

    final from = item['from'];
    if (from != null && from is! String) {
      issues.add(OcsRecordIssue(
        index: index,
        message: 'from 必须是字符串。',
        preview: previewSource,
      ));
      continue;
    }

    final homepage = item['homepage'];
    if (homepage != null && homepage is! String) {
      issues.add(OcsRecordIssue(
        index: index,
        message: 'homepage 必须是字符串。',
        preview: previewSource,
      ));
      continue;
    }
    final homepageText = (homepage as String?)?.trim() ?? '';
    if (homepageText.isNotEmpty && !isHttpUrl(homepageText)) {
      issues.add(OcsRecordIssue(
        index: index,
        message: 'homepage 只接受 http(s) 网址，当前是「${_clip(homepageText, 60)}」。',
        preview: previewSource,
      ));
      continue;
    }

    final ai = item['ai'];
    if (ai != null && ai is! bool) {
      issues.add(OcsRecordIssue(
        index: index,
        message: 'ai 只能是 true 或 false。',
        preview: previewSource,
      ));
      continue;
    }

    records.add(OcsQuestionRecord(
      title: title,
      answer: answer,
      from: (from as String?)?.trim() ?? '',
      homepage: homepageText,
      ai: OcsAiState.fromBool(ai as bool?),
    ));
  }

  return OcsParseResult(records: records, issues: issues);
}

/// 检索文本规整：所有空白（含全角空格、不换行空格、换行）折叠成一个半角空格。
///
/// 只用于 `search_text`，**不入库原文**。
String normalizeForSearch(String text) {
  if (text.isEmpty) return '';
  final buffer = StringBuffer();
  var pendingSpace = false;
  for (final rune in text.runes) {
    final isSpace = rune == 0x20 ||
        rune == 0x09 ||
        rune == 0x0A ||
        rune == 0x0D ||
        rune == 0x0C ||
        rune == 0x0B ||
        rune == 0x3000 || // 全角空格
        rune == 0x00A0 || // 不换行空格
        rune == 0x2028 ||
        rune == 0x2029;
    if (isSpace) {
      pendingSpace = buffer.isNotEmpty;
      continue;
    }
    if (pendingSpace) {
      buffer.write(' ');
      pendingSpace = false;
    }
    buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

/// 只认 http/https，且必须有主机名。`javascript:`、`file:` 一律拒。
bool isHttpUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !uri.hasScheme) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  return uri.host.isNotEmpty;
}

/// 导出成上游能直接吃的 JSON 文本（按来源一条一条展开）。
String encodeOcsRecordsJson(Iterable<OcsQuestionRecord> records) {
  final list = records.map((r) => r.toUpstreamJson()).toList(growable: false);
  return const JsonEncoder.withIndent('  ').convert(list);
}

String _clip(String text, [int max = 40]) {
  final oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (oneLine.length <= max) return oneLine;
  return '${oneLine.substring(0, max)}…';
}

String _typeName(Object? value) {
  if (value == null) return 'null';
  if (value is String) return '字符串';
  if (value is num) return '数字';
  if (value is bool) return '布尔值';
  if (value is List) return '数组';
  if (value is Map) return '对象';
  return value.runtimeType.toString();
}
