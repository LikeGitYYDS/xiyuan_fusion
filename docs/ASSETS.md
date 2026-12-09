# 公开源码的数据文件

公开仓库提供应用源码与构建脚本。发布快照移除了实测截图、学校系统原始测试样本，以及完整手册、校园总图、实地路网和新闻正文快照。消息页可以联网刷新公告，资源中心按应用内隐私说明连接上游资源服务。

## 可选的本地资料

使用你有权使用的资料，按以下路径补充。校园路网从可信数据生成后再使用导航功能。

| 功能 | 文件 |
|---|---|
| 学生手册 | `assets/seed/handbook_2026.json`，解析格式见 `lib/services/handbook_repository.dart` |
| Windows 校园总图 | `assets/images/campus_map.jpg`，同时在 `pubspec.yaml` 的 `flutter.assets` 中登记 |
| Android 离线路网 | `android/app/src/main/assets/campus_nav/campus_graph.geojson`，格式测试样例见 `test/fixtures/campus_graph_synthetic.geojson` |
| 公告与资讯初始缓存 | `assets/seed/app_seed.json`，字段见 `lib/services/seed_data.dart` |

生成路网的脚本与格式检查保存在 `tools`。校方公开地图见[无锡学院校园地图](https://www.cwxu.edu.cn/xxgk/xydt.htm)。使用 OpenStreetMap 数据时请附[来源和 ODbL 许可](https://www.openstreetmap.org/copyright)。
