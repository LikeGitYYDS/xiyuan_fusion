#requires -Version 5.1
# Build Windows release artifacts: Flutter release build + Rust DLL + NSIS installer.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root

# Windows PowerShell 5.1 treats any native stderr line as a terminating error when
# ErrorActionPreference=Stop, and cargo/flutter both write progress to stderr.
# Run them with Continue and judge the result by exit code instead.
function Invoke-Native([string]$exe, [string[]]$argv) {
  $ErrorActionPreference = 'Continue'
  & $exe @argv
  if ($LASTEXITCODE -ne 0) { throw "$exe failed with exit code $LASTEXITCODE" }
}

try {
  # 中文路径会让 Flutter 的 impellerc 写 shader 失败（ink_sparkle.frag 那类报错），
  # 现象看起来像「环境坏了」，其实是路径编码。用 subst 映射 ASCII 盘符即可。
  if ($root -match '[^\x20-\x7E]') {
    throw @"
仓库路径含非 ASCII 字符，构建工具链可能报错：
  $root
请先映射盘符再构建（示例）：
  subst W: "$root"
  powershell -ExecutionPolicy Bypass -File W:\xiyuan_fusion\scripts\build_release_windows.ps1
完成后可用 `subst W: /D` 解除映射。
"@
  }

  $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
  if (-not (Test-Path -LiteralPath 'components/ocs-desktop/ocs_build.json')) {
    Invoke-Native python @('scripts/vendor_ocs_desktop.py')
  }
  Push-Location rust
  Invoke-Native cargo @('build', '--release')
  Pop-Location
  Invoke-Native flutter @('build', 'windows', '--release')
  $version = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([0-9.]+)\+([0-9]+)' ).Matches[0].Groups[1].Value
  $makensis = 'C:\Program Files (x86)\NSIS\makensis.exe'
  if (-not (Test-Path $makensis)) { throw 'NSIS not found: install NSIS 3.x first (choco install nsis or https://nsis.sourceforge.io)' }
  New-Item -ItemType Directory -Force -Path dist | Out-Null
  Invoke-Native $makensis @('/V2', "/DAPP_VERSION=$version", 'scripts\windows_installer.nsi')
  Write-Host "Installer: dist\掌上锡院_${version}_x64_setup.exe"
} finally {
  Pop-Location
}
