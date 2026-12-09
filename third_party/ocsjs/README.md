# 第三方声明 · OCS（ocsjs）

掌上锡院的「OCS 题目记录兼容」是按上游数据结构**重写**的 Dart 适配器，不包含
上游 JavaScript 代码，也不运行上游用户脚本。上游项目按 MIT 许可发布，本目录
保存其许可证原文与移植范围说明。

## 上游

| 项目 | 取值 |
|---|---|
| 仓库 | https://github.com/ocsjs/ocsjs |
| 分支 | `5.0`（锁定快照，不跟随上游滚动） |
| 提交 | `09628b7c5df3e91317cb758e7f38b8bcf49e2ff6` |
| 许可证 | MIT（见本目录 `LICENSE`） |
| 版权 | Copyright (c) 2022 enncy |

## 移植了什么

只移植**数据结构与去重语义**，逐条对照
`packages/scripts/src/projects/background.ts`（`QuestionCache`、`addToLocalQuestionCaches`、
`findInLocalQuestionCaches`）：

| 上游行为 | 本地实现 | 位置 |
|---|---|---|
| `QuestionCache = { title, answer, from, homepage, ai? }` | `OcsQuestionRecord` | `lib/services/ocs/question_records.dart` |
| 写入去重只比较 `title` 与 `answer`（严格相等，不 trim） | `cards` 表 `UNIQUE(title, answer)` | `lib/services/ocs/ocs_database.dart` |
| `from`、`homepage` 不参与去重 | `card_sources` 表，联合唯一 | 同上 |
| `ai?: boolean` 可缺省 | `OcsAiState` 三态（是 / 否 / 未标注） | `question_records.dart` |
| 查找时 `trim()` 后比较 | `search_text` 折叠空白，原文另存 | 同上 |
| 缓存条数 200 / 总量 1 MB / 单条 64 KB 上限 | **不移植**：本地题库落盘，不做会话内缓存淘汰 | — |

## 本地差异（有意为之）

1. **多了来源合并**。上游缓存只保留最先插入的那一条，不同来源的同一题答会被丢弃；
   掌上锡院把来源单独成表，复习时一张卡展示全部来源 —— 这是方案里的明确要求。
2. **多了掌握状态与练习位置**。上游没有这两项；本地放在 `review_state` /
   `review_session`，导出时与 OCS 题目 JSON 分开。
3. **没有自动答题、自动刷课、代提交**。工作台只读学生主动录入或导入的记录，
   网页侧不注入脚本。
4. **不清理 `【题库缓存】` 前缀**。上游写入时会把来源名里的该前缀去掉；本地只在
   校验阶段原样保留来源文字，避免改写用户数据。

## 合规要求

- 分发安装包时必须带上本目录（`LICENSE` 与本文）。
- 应用内「OCS 网课 → 开源许可」展示同一份声明。
- 升级上游快照时，同步更新本文件的提交号，并重跑
  `test/ocs_question_records_test.dart` 的对齐用例。
