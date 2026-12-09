import argparse
import hashlib
import json
import re
import subprocess
import zipfile
from pathlib import Path


def metadata(apk: Path, aapt: Path) -> dict:
    if apk.name != "app-release.apk":
        raise ValueError("Expected the Android release artifact app-release.apk")
    with zipfile.ZipFile(apk) as package:
        abis = {name.split("/")[1] for name in package.namelist()
                if name.startswith("lib/") and name.endswith(".so")}
        if abis != {"arm64-v8a"} or "lib/arm64-v8a/libcampus_network_ffi.so" not in package.namelist():
            raise ValueError("APK must contain only the ARM64 ABI and its Rust core")
    badging = subprocess.run([str(aapt), "dump", "badging", str(apk)],
                             capture_output=True, text=True, encoding="utf-8", check=True).stdout
    match = re.search(r"^package: .*?versionCode='(\d+)' versionName='(\d+\.\d+\.\d+)'", badging, re.M)
    if not match or int(match[1]) < 1:
        raise ValueError("The APK does not declare a supported version")
    with apk.open("rb") as source:
        digest = hashlib.sha256()
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"apk": apk.name, "abi": "arm64-v8a", "version": match[2],
            "versionCode": int(match[1]), "sha256": digest.hexdigest()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("apk", type=Path)
    parser.add_argument("aapt", type=Path)
    args = parser.parse_args()
    result = metadata(args.apk, args.aapt)
    args.apk.with_name("android-arm64.json").write_text(
        json.dumps(result, indent=2) + "\n", encoding="utf-8")
