#!/usr/bin/env python3
"""把官方 OCS Desktop v3.9.1 固定、校验并内置到 components/ocs-desktop。

为什么需要这个脚本：
- 官方发行包必须按摘要固定，不能用“最新版”；
- 内置实例要和用户自己安装的 OCS 共存，必须在 Electron 创建 store 之前改
  userData、端口与单实例身份，并关掉内置实例的自动更新/开机自启；
- 发行包里的 app.asar 是已编译代码，补丁只修改内置实例的启动和窗口行为。

脚本不会改官方安装包本身，也不会启动客户端。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.request
from typing import Any

VERSION = "3.9.1"
COMMIT = "2e7cc244fe56b002f2c1ff89951ab3c18ee7cbc7"
ASSET = "ocs-3.9.1-setup-win-x64.exe"
ASSET_URL = (
    "https://github.com/ocsjs/ocs-desktop/releases/download/"
    f"v{VERSION}/{ASSET}"
)
ASSET_SIZE = 111_509_660
ASSET_SHA256 = "28e1af3647f049a04f01484e7608c6ef203f13bd3f118c05c0c2d5d3788d23c2"

CHROME_VERSION = "137.0.7151.55"
CHROME_URL = (
    "https://storage.googleapis.com/chrome-for-testing-public/"
    f"{CHROME_VERSION}/win64/chrome-win64.zip"
)
CHROME_SIZE = 171_065_107
CHROME_SHA256 = "186efa65df60a8062ff4e7f8430c860b8ef0d298db160d973b68dfe430e9e48a"

PATCH_MARKER = "XIYUAN_OCS_DATA_ROOT"
# 6：RunAsNode 由 off 改为 on（v5 及更早的内置实例点「启动」只会转圈，起不来
# chrome）。补丁版本参与“是否已内置”的判断，改 fuses 必须同步加一，否则已有
# 的 components 会被误判为最新而跳过重建。
PATCH_VERSION = 6


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(8 * 1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(installer: pathlib.Path) -> None:
    if installer.exists():
        if (
            installer.stat().st_size == ASSET_SIZE
            and sha256_file(installer) == ASSET_SHA256
        ):
            print(f"[ocs] 使用已校验安装包 {installer}")
            return
        raise SystemExit(
            f"{installer} 与固定的官方摘要不一致，请删除后重下（不自动覆盖）"
        )

    installer.parent.mkdir(parents=True, exist_ok=True)
    print(f"[ocs] 下载官方 v{VERSION} 安装包（{ASSET_SIZE / 1024 / 1024:.1f} MiB）")
    for attempt in range(1, 9):
        have = installer.stat().st_size if installer.exists() else 0
        if have >= ASSET_SIZE:
            break
        headers = {"User-Agent": "xiyuan-fusion-build"}
        if have:
            headers["Range"] = f"bytes={have}-"
        request = urllib.request.Request(ASSET_URL, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                mode = "ab" if have and response.status == 206 else "wb"
                with installer.open(mode) as handle:
                    while True:
                        block = response.read(1024 * 1024)
                        if not block:
                            break
                        handle.write(block)
            print(f"[ocs] 第 {attempt} 次下载到 {installer.stat().st_size} 字节")
        except Exception as error:  # 网络中断时保留已下载部分，下一轮续传
            print(f"[ocs] 下载中断（第 {attempt} 次）：{error}")
    if installer.stat().st_size != ASSET_SIZE:
        raise SystemExit(
            f"安装包大小不匹配：{installer.stat().st_size}/{ASSET_SIZE}"
        )
    actual = sha256_file(installer)
    if actual != ASSET_SHA256:
        raise SystemExit(f"安装包 SHA256 不匹配：{actual}")


def seven_zip() -> pathlib.Path:
    for candidate in (
        pathlib.Path(r"C:\Program Files\7-Zip\7z.exe"),
        pathlib.Path(r"C:\Program Files (x86)\7-Zip\7z.exe"),
    ):
        if candidate.exists():
            return candidate
    found = shutil.which("7z")
    if found:
        return pathlib.Path(found)
    raise SystemExit("缺少 7-Zip，无法解包官方 NSIS 安装包")


def extract_app(installer: pathlib.Path, work: pathlib.Path) -> pathlib.Path:
    seven = seven_zip()
    nsis_dir = work / "nsis"
    app_dir = work / "app"
    if app_dir.exists():
        shutil.rmtree(app_dir)
    subprocess.run(
        [str(seven), "x", "-y", f"-o{nsis_dir}", str(installer)],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    inner = nsis_dir / "$PLUGINSDIR" / "app-64.7z"
    if not inner.exists():
        raise SystemExit("官方安装包内没有 app-64.7z")
    subprocess.run(
        [str(seven), "x", "-y", f"-o{app_dir}", str(inner)],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    exe = app_dir / "OCS Desktop.exe"
    asar = app_dir / "resources" / "app.asar"
    if not exe.exists() or not asar.exists():
        raise SystemExit("解包结果缺少 OCS Desktop.exe 或 resources/app.asar")
    return app_dir


def read_asar(path: pathlib.Path) -> tuple[bytes, dict[str, Any], int]:
    raw = path.read_bytes()
    # ASAR 头：4 字节常量 4 + 4 字节 pickle 长度 + 4 字节剩余长度 +
    # 4 字节 JSON 长度，随后是 JSON，再按 4 字节对齐，之后才是文件数据。
    if len(raw) < 16 or struct.unpack("<I", raw[:4])[0] != 4:
        raise SystemExit("app.asar 头格式异常")
    payload_size = struct.unpack("<I", raw[4:8])[0]
    json_size = struct.unpack("<I", raw[12:16])[0]
    if 16 + json_size > 8 + payload_size:
        raise SystemExit("app.asar 头长度自相矛盾")
    header_text = raw[16 : 16 + json_size].decode("utf-8")
    header = json.loads(header_text)
    return raw, header, 8 + payload_size


def asar_entry(header: dict[str, Any], path: str) -> dict[str, Any]:
    node: Any = header
    for part in path.split("/"):
        node = node["files"][part]
    if "files" in node:
        raise SystemExit(f"{path} 不是文件")
    return node


def replace_once(text: str, old: str, new: str) -> str:
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"补丁锚点出现 {count} 次（预期 1）：{old[:60]!r}")
    return text.replace(old, new)


def patch_index(source: bytes) -> bytes:
    try:
        text = source.decode("utf-8")
    except UnicodeDecodeError as error:
        raise SystemExit(f"主进程入口不是 UTF-8：{error}") from error

    if PATCH_MARKER in text:
        return source

    # 必须在 require('./store') 执行之前改 userData：electron-store 一实例化
    # 就会读 config.json，晚了就会读到用户独立安装 OCS 的配置。
    text = replace_once(
        text,
        '"use strict";\n',
        '"use strict";\n'
        '(()=>{const __e=require("electron");const __r=process.env.'
        "XIYUAN_OCS_DATA_ROOT"
        ';if(__r){__e.app.setPath("userData",__r);}})();\n',
    )

    # 独立安装的 OCS 默认占 15319；内置实例由宿主分配空闲端口，避免连错后台。
    text = replace_once(
        text,
        '  store.set("server", {\n    port: browser.DEFAULT_SERVER_PORT,',
        '  store.set("server", {\n'
        '    port: Number(process.env.XIYUAN_OCS_PORT)||browser.DEFAULT_SERVER_PORT,',
    )

    # 内置实例的更新随掌上锡院发布，不能再让 OCS 自己替换目录。
    text = replace_once(
        text,
        "            if (electron.app.isPackaged) {\n"
        '              task("软件更新", () => updater());',
        "            if (electron.app.isPackaged && "
        "!process.env.XIYUAN_OCS_EMBEDDED) {\n"
        '              task("软件更新", () => updater());',
    )

    # 开机自启属于独立客户端；内置实例由掌上锡院决定是否启动。
    text = replace_once(
        text,
        '      task("初始化自动启动", () => autoLaunch()),',
        '      process.env.XIYUAN_OCS_EMBEDDED ? Promise.resolve() : '
        'task("初始化自动启动", () => autoLaunch()),',
    )

    # 内置实例的关闭必须是真退出，不能受“后台运行”偏好影响而藏进托盘。
    text = replace_once(
        text,
        "            const quitting = isAppQuitting();\n"
        '            window.webContents.send(quitting ? "quit" : "close");',
        "            const quitting = isAppQuitting() || "
        'Boolean(process.env.XIYUAN_OCS_EMBEDDED);\n'
        '            window.webContents.send(quitting ? "quit" : "close");',
    )

    # 管理窗口先在屏幕外出帧，再由宿主显示到用户选择的位置。窗口移动由
    # WM_APP + 0x5A1 控制，并在宿主收到 ready 前锁定。
    text = replace_once(
        text,
        "        window.show();\n      })\n    ])\n  );\n}",
        "        if (process.env.XIYUAN_OCS_EMBEDDED) {\n"
        "          window.setMovable(false);\n"
        "          window.hookWindowMessage(0x85A1, (wParam) => {\n"
        "            window.setMovable(wParam[0] !== 0);\n"
        "          });\n"
        "          window.setBounds({ x: -32000, y: -32000 });\n"
        "        }\n"
        "        window.show();\n"
        "        if (process.env.XIYUAN_OCS_READY_FILE) {\n"
        "          try {\n"
        '            require("fs").writeFileSync(process.env.XIYUAN_OCS_READY_FILE, '
        "String(process.pid));\n"
        "          } catch {}\n"
        "        }\n"
        "      })\n    ])\n  );\n}",
    )

    return text.encode("utf-8")


def patch_asar(asar: pathlib.Path) -> dict[str, Any]:
    raw, header, data_start = read_asar(asar)
    entry = asar_entry(header, "out/main/index.js")
    old_offset = int(entry["offset"])
    old_size = int(entry["size"])
    original = raw[data_start + old_offset : data_start + old_offset + old_size]
    patched = patch_index(original)
    if patched == original:
        return {
            "patched": False,
            "indexSize": old_size,
            "indexSha256": hashlib.sha256(original).hexdigest(),
        }

    # 只把新的 index.js 追加到数据区末尾，并改这一个目录项。其余文件的偏移
    # 完全不动，避免重排 47 MB asar 时引入与本次改动无关的风险。
    new_offset = len(raw) - data_start
    padding = (-new_offset) % 4
    if padding:
        raw += b"\0" * padding
        new_offset += padding
    raw += patched

    entry["offset"] = str(new_offset)
    entry["size"] = len(patched)
    block_size = int(entry.get("integrity", {}).get("blockSize", 4 * 1024 * 1024))
    digest = hashlib.sha256(patched).hexdigest()
    blocks = [
        hashlib.sha256(patched[i : i + block_size]).hexdigest()
        for i in range(0, len(patched), block_size)
    ] or [hashlib.sha256(b"").hexdigest()]
    entry["integrity"] = {
        "algorithm": "SHA256",
        "hash": digest,
        "blockSize": block_size,
        "blocks": blocks,
    }

    payload_size = struct.unpack("<I", raw[4:8])[0]
    capacity = payload_size - 8
    new_json = json.dumps(header, ensure_ascii=False, separators=(",", ":"))
    encoded = new_json.encode("utf-8")
    # 头部 JSON 的 4 字节长度字段保持原容量，JSON 右侧仍用空格补齐。
    if len(encoded) > capacity:
        raise SystemExit(
            "app.asar 头部容量不足，需升级 vendor 脚本的 asar 重排实现"
        )
    padded = encoded.ljust(capacity, b" ")
    raw = raw[:12] + struct.pack("<I", len(encoded)) + padded + raw[
        8 + payload_size :
    ]
    asar.write_bytes(raw)
    return {
        "patched": True,
        "indexSize": len(patched),
        "indexOffset": new_offset,
        "indexSha256": digest,
    }


def download_chrome(
    app_dir: pathlib.Path, reuse_from: list[pathlib.Path] | None = None
) -> None:
    """把内置浏览器随包，避免机房断网时首次启动无法初始化环境。

    官方精简包默认联网下载 Chrome for Testing；这里使用上游同一个版本和
    SHA256，放到它本来就优先读取的 resources/bin/chrome/chrome.zip。

    重建组件时会先尝试复用本地已校验的压缩包（上一版 components 或 build 缓存），
    这样重复打包不需要再下 170 MiB，也不受 storage.googleapis.com 连通性影响。
    """
    target = app_dir / "resources" / "bin" / "chrome" / "chrome.zip"
    if target.exists():
        if (
            target.stat().st_size == CHROME_SIZE
            and sha256_file(target) == CHROME_SHA256
        ):
            return
        raise SystemExit(f"{target} 与固定 Chrome 摘要不一致")
    for candidate in reuse_from or []:
        if not candidate.is_file() or candidate.stat().st_size != CHROME_SIZE:
            continue
        if sha256_file(candidate) != CHROME_SHA256:
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(candidate, target)
        print(f"[ocs] 复用已校验的内置浏览器包 {candidate}")
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    print(f"[ocs] 下载内置浏览器 {CHROME_VERSION}（{CHROME_SIZE / 1024 / 1024:.0f} MiB）")
    for attempt in range(1, 7):
        have = target.stat().st_size if target.exists() else 0
        if have >= CHROME_SIZE:
            break
        headers = {"User-Agent": "xiyuan-fusion-build"}
        if have:
            headers["Range"] = f"bytes={have}-"
        request = urllib.request.Request(CHROME_URL, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                mode = "ab" if have and response.status == 206 else "wb"
                with target.open(mode) as handle:
                    while True:
                        block = response.read(1024 * 1024)
                        if not block:
                            break
                        handle.write(block)
        except Exception as error:
            print(f"[ocs] 浏览器下载中断（第 {attempt} 次）：{error}")
    if target.stat().st_size != CHROME_SIZE:
        raise SystemExit(
            f"浏览器压缩包大小不匹配：{target.stat().st_size}/{CHROME_SIZE}"
        )
    actual = sha256_file(target)
    if actual != CHROME_SHA256:
        raise SystemExit(f"浏览器压缩包 SHA256 不匹配：{actual}")


def apply_electron_fuses(exe: pathlib.Path) -> None:
    """只关闭内嵌 asar 校验，RunAsNode 必须保持开启。

    上游启用了 enableEmbeddedAsarIntegrityValidation；只要改 app.asar，Electron
    就会在启动时判定 header 被篡改并 FATAL，所以这一项要关。

    RunAsNode 不能关：OCS 启动浏览器时，渲染进程用 child_process.fork 拉起
    out/main/script.js 作为 worker（stdio: ["ipc"]），这个子进程靠 RunAsNode
    以纯 node 身份运行。一旦熔断关掉，fork 出来的是第二个完整 OCS 实例，撞上
    单实例锁后立刻退出，worker 永远为空——点“启动”只会停在 launching 转圈，
    既不起 chrome 也不报错。父进程泄漏的 ELECTRON_RUN_AS_NODE 由宿主在创建
    进程时剔除，不依赖这里熔断。
    """
    npx = shutil.which("npx")
    if not npx:
        raise SystemExit("缺少 npx，无法写入 Electron Fuses")
    env = dict(os.environ)
    env.pop("ELECTRON_RUN_AS_NODE", None)
    env.pop("NODE_OPTIONS", None)
    subprocess.run(
        [
            npx,
            "--yes",
            "@electron/fuses",
            "write",
            "--app",
            str(exe),
            "RunAsNode=on",
            "EnableEmbeddedAsarIntegrityValidation=off",
        ],
        check=True,
        env=env,
        stdout=subprocess.DEVNULL,
    )


def write_integrity(app_dir: pathlib.Path, metadata: dict[str, Any]) -> None:
    lines = []
    for path in sorted(p for p in app_dir.rglob("*") if p.is_file()):
        relative = path.relative_to(app_dir).as_posix()
        if relative == "ocs_integrity.txt":
            continue
        lines.append(f"{sha256_file(path)}\t{relative}")
    (app_dir / "ocs_integrity.txt").write_text(
        "\n".join(lines) + "\n", encoding="utf-8", newline="\n"
    )
    all_bytes = sum(
        path.stat().st_size for path in app_dir.rglob("*") if path.is_file()
    )
    metadata["componentFiles"] = len(lines)
    metadata["componentBytes"] = all_bytes


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--installer",
        type=pathlib.Path,
        default=pathlib.Path("build/ocs-v3.9.1") / ASSET,
    )
    parser.add_argument(
        "--output",
        type=pathlib.Path,
        default=pathlib.Path("components/ocs-desktop"),
    )
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    project = pathlib.Path(__file__).resolve().parent.parent
    os.chdir(project)
    installer = args.installer.resolve()
    output = args.output.resolve()

    if output.exists() and not args.force:
        marker = output / "ocs_build.json"
        if marker.exists():
            info = json.loads(marker.read_text(encoding="utf-8"))
            if info.get("patchVersion") == PATCH_VERSION:
                print(f"[ocs] 已内置 v{info.get('version')}：{output}")
                return 0
        raise SystemExit(f"{output} 已存在但不是当前补丁版本，使用 --force 重建")

    download(installer)
    work = project / "build" / "ocs-v3.9.1" / "vendor"
    work.mkdir(parents=True, exist_ok=True)
    app_dir = extract_app(installer, work)
    download_chrome(
        app_dir,
        reuse_from=[
            project / "build" / "ocs-v3.9.1" / "chrome.zip",
            output / "resources" / "bin" / "chrome" / "chrome.zip",
        ],
    )
    asar = app_dir / "resources" / "app.asar"
    original_asar_sha = sha256_file(asar)
    patch_info = patch_asar(asar)
    apply_electron_fuses(app_dir / "OCS Desktop.exe")

    metadata = {
        "name": "OCS Desktop",
        "version": VERSION,
        "upstreamRepository": "https://github.com/ocsjs/ocs-desktop",
        "upstreamTag": f"v{VERSION}",
        "upstreamCommit": COMMIT,
        "asset": ASSET,
        "assetUrl": ASSET_URL,
        "assetSize": ASSET_SIZE,
        "assetSha256": ASSET_SHA256,
        "chromeVersion": CHROME_VERSION,
        "chromeUrl": CHROME_URL,
        "chromeSize": CHROME_SIZE,
        "chromeSha256": CHROME_SHA256,
        "originalAppAsarSha256": original_asar_sha,
        "patchedAppAsarSha256": sha256_file(asar),
        "patchVersion": PATCH_VERSION,
        "patch": patch_info,
        "fuses": {
            "runAsNode": "on",
            "enableEmbeddedAsarIntegrityValidation": "off",
            "enableNodeOptionsEnvironmentVariable": "off",
            "enableNodeCliInspectArguments": "off",
            "onlyLoadAppFromAsar": "on",
        },
        "patches": [
            "userData 由 XIYUAN_OCS_DATA_ROOT 指定，单实例锁随空间隔离",
            "服务端口由 XIYUAN_OCS_PORT 指定，避免与独立安装冲突",
            "内置实例禁用自动更新、开机自启与托盘隐藏关闭",
            "管理窗口在屏幕外就绪，宿主按选择显示并控制是否可拖动",
            "关闭 asar 校验熔断，保留 RunAsNode 与 OnlyLoadAppFromAsar",
            "Chrome for Testing 137.0.7151.55 随包，首启不依赖联网",
        ],
    }
    write_integrity(app_dir, metadata)
    (app_dir / "ocs_build.json").write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
        newline="\n",
    )

    if output.exists():
        shutil.rmtree(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(app_dir, output)
    print(
        f"[ocs] 已内置 {output}：{metadata['componentFiles']} 个文件，"
        f"{metadata['componentBytes'] / 1024 / 1024:.1f} MiB"
    )
    print(f"[ocs] patched app.asar SHA256 {metadata['patchedAppAsarSha256']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
