# OCS Desktop（随包组件）

本目录记录掌上锡院内置的 **原版 OCS Desktop** 的来源、许可与定制边界。实际运行文件在
仓库根目录的 `components/ocs-desktop/`，由 `scripts/vendor_ocs_desktop.py` 生成；
不要把这里的说明当作 OCS 源码，也不要把 `components/` 当成可独立分发的安装包。

## 固定版本

| 项 | 值 |
|---|---|
| 上游 | https://github.com/ocsjs/ocs-desktop |
| 发行标签 | `v3.9.1` |
| 提交 | `2e7cc244fe56b002f2c1ff89951ab3c18ee7cbc7` |
| Windows 资产 | `ocs-3.9.1-setup-win-x64.exe` |
| 资产大小 | 111,509,660 字节 |
| 资产 SHA256 | `28e1af3647f049a04f01484e7608c6ef203f13bd3f118c05c0c2d5d3788d23c2` |
| 内置浏览器 | Chrome for Testing 137.0.7151.55（随包，不首启联网下载） |

运行清单以生成后的 `components/ocs-desktop/ocs_build.json` 为准；该文件还记录打过补丁
的 `app.asar` 摘要与逐文件 `ocs_integrity.txt`，启动前由原生宿主校验。

## 与原版的差异（仅四处，均为共存与同窗所需）

1. `app.asar` 主进程在创建任何 store 之前，根据 `XIYUAN_OCS_DATA_ROOT` 设置
   `app.setPath('userData')`；单实例锁随独立数据目录隔离，不会连到学生自己安装的 OCS。
2. 本地接口端口从 `XIYUAN_OCS_PORT` 取，默认 15319 不再硬编码给内置实例；
   两个 OCS 可以同时运行。
3. 内置实例禁用自动更新、开机自启和关闭后藏到托盘。管理窗口先在屏幕外显示，再写
   `XIYUAN_OCS_READY_FILE`。宿主按用户选择将管理窗口内嵌或独立显示，并通过
   `WM_APP + 0x5A1` 通知 Electron 禁用或恢复管理窗口的拖动。
4. Electron Fuses 关闭 `EnableEmbeddedAsarIntegrityValidation` 与 `RunAsNode`，
   保留 `OnlyLoadAppFromAsar`。上游启用了 asar 完整性熔断，合法定制会被判定为篡改；
   关闭后仍只从 `app.asar` 加载应用代码。

原版界面、浏览器环境、脚本、配置、多窗口管理和托盘逻辑均未重写。掌上锡院只负责
进程生命周期、独立数据空间、原生宿主窗口与退出清理。

## 宿主侧追加的启动参数（不改上游代码）

同窗承载后 OCS 窗口是掌上锡院主窗口的子窗口，Chromium 原生的遮挡计算会把“被父窗口
里的 Flutter 画布盖住”判成不可见，渲染进程随即停止绘制，界面只剩白底。宿主启动
`OCS Desktop.exe` 时追加：

```
--disable-backgrounding-occluded-windows
--disable-renderer-backgrounding
--disable-features=CalculateNativeWinOcclusion
```

这三项只影响被遮挡时是否降频/停绘，不改变 OCS 自身的界面与功能。

## 随包内置浏览器

`components/ocs-desktop/resources/bin/chrome/chrome.zip` 是 Chrome for Testing
`137.0.7151.55`（`win64-137.0.7151.55/` 目录结构），随安装包分发，避免学生首次
打开 OCS 时联网下载 160 MB。当前随包文件为 OCS CDN 侧同名产物：

| 项 | 值 |
|---|---|
| 大小 | 174,835,179 字节 |
| SHA256 | `adc38233f52bb501a33e8bb65b90f6f0725db631fb743a4e25c80f783b9b5799` |

它与 `scripts/vendor_ocs_desktop.py` 里固定的官方下载地址（171,065,107 字节）内容等价、
打包方式不同，因此脚本重新生成时会用自己的固定件覆盖。`ocs_integrity.txt` 只覆盖
主程序、`app.asar` 与配套 dll/资源，不含这个 160 MB 的浏览器包；浏览器包缺失时
OCS 会按自身逻辑重新下载，不影响启动。


## 许可

上游 `package.json` 声明 MIT。随包目录保留 Electron 的 `LICENSE.electron.txt` 与
`LICENSES.chromium.html`；本目录的 `LICENSE` 为 OCS Desktop 的 MIT 声明。发布时三者
必须一起随安装包分发。

## 重新生成

```powershell
python scripts/vendor_ocs_desktop.py --force
```

脚本会下载并核对官方安装包、解包、下载并核对内置浏览器、打补丁、写 Electron Fuses、
生成完整性清单，最后复制到 `components/ocs-desktop`。缺少 7-Zip、Node/npx 或网络
时会明确失败，不会拿一个未校验的客户端继续打包。
