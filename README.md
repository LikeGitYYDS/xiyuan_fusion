# 掌上锡院融合版

面向无锡学院学生的非官方校园助手。当前发布版本为 **Android ARM64 1.1.0（构建 15）**。

[发行说明与下载](https://github.com/LikeGitYYDS/xiyuan_fusion/releases/tag/v1.1.0%2B15) · [Android 全功能指南](docs/ANDROID_FEATURES.md)

## 手机版

- 首页与课表支持教务、PDF 和实验课导入、多课表方案、待办月历、提醒与 Android 桌面小组件。
- 教务服务包括成绩、学业进度、考试、教材、空教室和校历。消息页支持公告与资讯订阅。
- 校园网支持 Portal 认证、定时任务、后台重连、Wi-Fi 规则、网络质量检查和校外 WebVPN。
- 校园生活服务提供一卡通流水、宿舍电费、官方充值、云打印、扫描件和倒数日。
- 资源中心支持搜索、分类、PDF／DOCX 预览、离线下载、分享、上传审核及资源反馈。
- 「用户 → 设置」提供布局、主题、日志与诊断、隐私说明和 GitHub 更新检查。

安装包使用调试证书签名，架构为 `arm64-v8a`。学生手册、校园路网与预置资讯使用可选本地资料。[数据说明](docs/ASSETS.md)

## 构建与测试

使用 Flutter 3.24.3、Dart 3.5.3、JDK 17 和 Rust stable。Android 构建需要 SDK 35、Build Tools 35.0.0 与 NDK 28.2.13676358。

```text
flutter pub get
flutter analyze lib test
flutter test
cargo test --locked --workspace --manifest-path rust/Cargo.toml
```

在 Windows PowerShell 中运行 Android ARM64 打包脚本。包含非 ASCII 字符的源码路径可先用 `subst` 映射。

```powershell
./scripts/build_release_android.ps1
```

GitHub Actions 提供 Android ARM64 构建。详细的数据用途见[手机版隐私说明](assets/legal/privacy_policy.md)。

## 许可与致谢

融合版采用 [GNU GPL v3.0](LICENSE)。项目基于 [douge0906/xiyuan_pocket](https://github.com/douge0906/xiyuan_pocket)，上游版本与原始版权见[来源记录](third_party/xiyuan-pocket/README.md)。

Rust 校园网核心保留 [Wxxy-CampusLogin 的 MIT 声明](third_party/wxxy-campuslogin/README.md)。随源码提供的第三方组件保留各自许可，详见 [third_party](third_party)。
