/// 课程平台描述。一个平台 = 一个入口 + 一组可信域名 + 一套「稳定课程地址」判定。
///
/// 状态只有三种，且**必须如实标注**（方案「内置能力如何认定」）：
/// - [OcsPlatformStatus.verifiedEmbedded]：在窗口内真实走通过登录、播放、全屏；
/// - [OcsPlatformStatus.externalOnly]：平台拒绝内嵌，只能交给系统浏览器；
/// - [OcsPlatformStatus.pending]：还没实测 —— 默认值，不许提前宣称可用。
class OcsCoursePlatform {
  const OcsCoursePlatform({
    required this.id,
    required this.name,
    required this.entryUrl,
    required this.hosts,
    required this.supportsEmbedding,
    required this.status,
    required this.note,
  });

  final String id;
  final String name;

  /// 平台首页/登录入口，一律用 HTTPS。
  final String entryUrl;

  /// 该平台的可信域名后缀（含子域）。
  final List<String> hosts;

  /// **能力**：这个平台的页面能不能在 WebView2 里正常用。
  ///
  /// 与 [status]（**验证**进度）分开记：能力是实现决定的事实，验证要走真实账号。
  /// 分开的好处是界面可以「已经在窗口内打开了」但仍如实标「登录/播放未实测」，
  /// 不必为了能内嵌而提前把状态改成已验证。
  final bool supportsEmbedding;

  final OcsPlatformStatus status;

  /// 面向学生的能力说明，直接显示在界面上。
  final String note;

  bool ownsHost(String host) {
    final h = host.toLowerCase();
    for (final allowed in hosts) {
      if (h == allowed || h.endsWith('.$allowed')) return true;
    }
    return false;
  }

  bool get embeddedReady => status == OcsPlatformStatus.verifiedEmbedded;
}

enum OcsPlatformStatus {
  verifiedEmbedded('已验证内嵌', '窗口内可打开'),
  externalOnly('仅外部打开', '用浏览器打开'),
  pending('待验证', '用浏览器打开');

  const OcsPlatformStatus(this.label, this.actionLabel);
  final String label;
  final String actionLabel;
}

/// 首批只放超星。**注意**：这里状态是 `pending` —— 真实登录与播放由持有测试
/// 账号的人按方案阶段 1 逐项登记后再改成 `verifiedEmbedded`。依赖能解析、页面
/// 能显示只是中间结果，不算通过。
const OcsCoursePlatform chaoxingPlatform = OcsCoursePlatform(
  id: 'chaoxing',
  name: '超星学习通',
  entryUrl: 'https://i.chaoxing.com',
  // host 只列平台自有域名。**不要加 edu.cn 这类公共后缀** —— 那等于把所有
  // 学校的域名都当成超星，书签和地址判定会一起失守。
  hosts: ['chaoxing.com', 'xuexitong.com'],
  // 超星是普通网页应用（登录、课程列表、章节播放都是 HTML 页面），WebView2
  // 能承载；「能不能内嵌」和「登录/播放有没有实测过」是两件事，见字段注释。
  supportsEmbedding: true,
  status: OcsPlatformStatus.pending,
  note: '登录、选课与播放都在平台自己的页面完成；密码只输入到平台页面。',
);

const List<OcsCoursePlatform> ocsPlatforms = [chaoxingPlatform];

OcsCoursePlatform? platformById(String id) {
  for (final p in ocsPlatforms) {
    if (p.id == id) return p;
  }
  return null;
}

/// 课程链接的归类结果。
class OcsCourseLink {
  const OcsCourseLink({
    required this.uri,
    required this.platformId,
    required this.isCoursePath,
  });

  final Uri uri;
  final String platformId;

  /// 命中课程路径规则 → 可作为书签；否则只能当普通页面打开。
  final bool isCoursePath;
}

/// 只保留能长期重开的课程地址。
///
/// 规则（保守）：
/// 1. 必须 http(s)，域名属于该平台；
/// 2. 路径要落在课程/章节/作业的白名单里，登录页、通行证页不算；
/// 3. query 只留课程 id 一类参数，票据（ticket / token / sign / sess 等）全部丢弃。
///
/// 返回 null 表示这个地址不值得存成书签。
OcsCourseLink? classifyCourseUrl(String raw, {String? platformId}) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;

  final platform = platformId != null
      ? platformById(platformId)
      : ocsPlatforms.cast<OcsCoursePlatform?>().firstWhere(
            (p) => p!.ownsHost(uri.host),
            orElse: () => null,
          );
  if (platform == null || !platform.ownsHost(uri.host)) return null;

  final path = uri.path.toLowerCase();
  final isCoursePath = _coursePathPatterns.any((re) => re.hasMatch(path));

  final kept = <String, String>{};
  uri.queryParameters.forEach((key, value) {
    if (_stableQueryKeys.contains(key.toLowerCase()) && value.isNotEmpty) {
      kept[key] = value;
    }
  });

  return OcsCourseLink(
    uri: Uri(
      scheme: 'https',
      host: uri.host,
      path: uri.path,
      queryParameters: kept.isEmpty ? null : kept,
    ),
    platformId: platform.id,
    isCoursePath: isCoursePath,
  );
}

final List<RegExp> _coursePathPatterns = [
  RegExp(r'^/mycourse/'),
  RegExp(r'^/course/'),
  RegExp(r'^/work/'),
  RegExp(r'^/mooc-ans/'),
  RegExp(r'^/knowledge/'),
  RegExp(r'^/chapter/'),
];

/// 只留这些参数：课程/班级/章节标识。`enc` 是平台自己的加密课程上下文，
/// 换机器会失效，**不存**。
const Set<String> _stableQueryKeys = {
  'courseid',
  'clazzid',
  'chapterid',
  'knowledgeid',
  'workid',
  'cpi',
};

/// 值得写进「上次学到哪」的地址：课程路径 + 至少带一个课程标识。
bool isResumableCourseUrl(String raw) {
  final link = classifyCourseUrl(raw);
  if (link == null || !link.isCoursePath) return false;
  return link.uri.queryParameters.keys
      .any((k) => _stableQueryKeys.contains(k.toLowerCase()));
}
