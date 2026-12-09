# 掌上锡院融合版

面向无锡学院学生的非官方校园助手，支持 Android ARM64 和 Windows。

## 功能

- 教务课表、桌面小组件、成绩、考试、教材和学业进度
- 校园网认证、网络诊断、校外 WebVPN、空教室查询
- 一卡通消费、电费余额、校方充值入口和图书馆云打印
- 资源中心的搜索、预览、下载、上传审核和资源反馈
- 校园公告、倒数日、待办和本地提醒
- Windows OCS Desktop 集成

教务和校园网凭据通过设备端连接对应的学校系统，并由设备安全存储管理。资源中心使用单独的设备身份连接上游资源服务。详细数据用途见[手机版隐私说明](assets/legal/privacy_policy.md)。

## 开发与构建

使用 Flutter 3.24.3、Dart 3.5.3、JDK 17 和 Rust stable。Android 构建需要 SDK 35、Build Tools 35.0.0 与 NDK 28.2.13676358。

```text
flutter pub get
flutter analyze lib test
flutter test
cargo test --locked --workspace --manifest-path rust/Cargo.toml
```

在 Windows PowerShell 中运行 Android ARM64 打包脚本。Windows 桌面打包需要 Visual Studio 的 C++ 桌面开发组件和 NSIS。仓库通过 GitHub Actions 提供检查与构建流程。

```powershell
./scripts/build_release_android.ps1
./scripts/build_release_windows.ps1
```

Android 脚本从应用版本生成 ARM64 APK，没有本地发行签名时使用调试证书。Windows 上的 Android 构建须使用纯 ASCII 路径，可通过 `subst` 映射源码目录。

## 公开源码的数据

校园公告可联网刷新。学生手册、校园总图及实地路网使用可选本地资料，详见[数据说明](docs/ASSETS.md)。

## 许可与致谢

融合版整体采用 [GNU GPL v3.0](LICENSE)。项目基于 [douge0906/xiyuan_pocket](https://github.com/douge0906/xiyuan_pocket)，融合了后续的 Android 校园生活功能并加入 Windows 与 Rust 网络模块。上游版本、原有版权和许可见[来源记录](third_party/xiyuan-pocket/README.md)。

Rust 校园网核心保留 [Wxxy-CampusLogin 的 MIT 声明](third_party/wxxy-campuslogin/README.md)。OCS Desktop、OCS 脚本和 Flutter 本地通知依赖保留各自的许可，详见 [third_party](third_party)。
