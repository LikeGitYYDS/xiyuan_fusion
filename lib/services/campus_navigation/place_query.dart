import 'campus_graph.dart';

/// 地点搜索：全半角、空格、别名容忍，同时把「敏学楼 301」里的房间号留下来。
///
/// 匹配只影响「选哪个地点」，不重写用户原文——进楼后还要靠 301 找教室。

/// 一次查询的拆解结果。
class PlaceQuery {
  const PlaceQuery({required this.raw, required this.keyword, this.room});

  /// 用户输入的原文。
  final String raw;

  /// 去掉房间号、做过归一化的关键词。
  final String keyword;

  /// 房间号原文（如 `301`）。只有房间号时 [keyword] 为空。
  final String? room;

  bool get hasRoom => room != null && room!.isNotEmpty;

  /// 只有房间号（如直接搜「301」），此时得让用户先选地点。
  bool get roomOnly => hasRoom && keyword.isEmpty;
}

class PlaceMatch {
  const PlaceMatch({required this.place, required this.score});

  final CampusPlace place;
  final int score;
}

class CampusSearchResult {
  const CampusSearchResult({
    required this.query,
    required this.places,
    required this.entrances,
  });

  final PlaceQuery query;
  final List<PlaceMatch> places;
  final List<CampusNode> entrances;

  bool get isEmpty => places.isEmpty && entrances.isEmpty;
}

/// 全角 → 半角，去所有空白，转小写。
/// 中文不受影响，主要解决「敏 学 楼」「ＭＸ」这类输入法差异。
String normalizeCampusText(String input) {
  final buf = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0x3000) continue; // 全角空格
    if (rune == 0x20 || rune == 0x09) continue;
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buf.writeCharCode(rune - 0xFEE0); // ！～ → !~
    } else {
      buf.writeCharCode(rune);
    }
  }
  return buf.toString().toLowerCase();
}

final RegExp _roomSuffix = RegExp(r'^(.*?)[\s\-－—·]*([0-9]{2,4})$');

/// 把「敏学楼 301」拆成地点关键词 + 房间号。
PlaceQuery parsePlaceQuery(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const PlaceQuery(raw: '', keyword: '');

  // 先把全角数字/空格归一，再在归一后的串上找尾随房间号，
  // 保证「敏学楼 ３０１」也能识别。
  final normalized = normalizeCampusText(text);
  final m = _roomSuffix.firstMatch(normalized);
  if (m == null) {
    return PlaceQuery(raw: text, keyword: normalized);
  }
  final room = m.group(2)!;
  final keyword = m.group(1)!.trim();
  // 「301」单独出现时 keyword 为空，交给上层提示选地点。
  return PlaceQuery(raw: text, keyword: keyword, room: room);
}

/// 在路网里搜地点与入口。[raw] 原样用于拆房间号。
CampusSearchResult searchCampus(CampusGraphData graph, String raw) {
  final query = parsePlaceQuery(raw);
  final kw = query.keyword;

  if (kw.isEmpty) {
    // 只有房间号：把全部地点按名称列出来让学生挑。
    final all = graph.places.values
        .map((p) => PlaceMatch(place: p, score: 0))
        .toList()
      ..sort((a, b) => a.place.name.compareTo(b.place.name));
    return CampusSearchResult(query: query, places: all, entrances: const []);
  }

  final places = <PlaceMatch>[];
  for (final place in graph.places.values) {
    final score = _scorePlace(graph, place, kw);
    if (score > 0) places.add(PlaceMatch(place: place, score: score));
  }
  places.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : a.place.name.compareTo(b.place.name);
  });

  final entrances = graph.entrances
      .where((n) => normalizeCampusText(n.name).contains(kw))
      .toList();

  return CampusSearchResult(query: query, places: places, entrances: entrances);
}

int _scorePlace(CampusGraphData graph, CampusPlace place, String kw) {
  final name = normalizeCampusText(place.name);
  final aliases = place.aliases.map(normalizeCampusText).toList();

  if (name == kw) return 100;
  if (aliases.contains(kw)) return 95;
  if (name.startsWith(kw)) return 85;
  if (aliases.any((a) => a.startsWith(kw))) return 78;
  if (name.contains(kw)) return 62;
  if (aliases.any((a) => a.contains(kw))) return 55;

  // 入口名里带关键词也算命中（「敏学楼南门」→ 敏学楼）。
  final entranceHit = graph.entrancesOfPlace(place.placeId).any(
        (n) => normalizeCampusText(n.name).contains(kw),
      );
  if (entranceHit) return 45;

  // 兜底：分类词（教学、dining）不当主匹配，避免「楼」搜出全部建筑。
  if (normalizeCampusText(place.category) == kw) return 20;
  return 0;
}
