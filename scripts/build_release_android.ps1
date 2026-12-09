#requires -Version 5.1
# Build Android release APK.
# Signing: create android/key.properties + keystore (NOT committed). Without them
# Gradle falls back to debug signing, and the output is named *_test.apk so that
# it is obvious the package is for self-testing only.
[CmdletBinding()]
param([string]$ReleaseRepository)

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
  # 中文路径会让 Rust 的 ld.lld 与 Flutter 的 impellerc 拿到 GBK 编码的路径，
  # 报 `cannot find version script` / `cannot open ...rcgu.o` 之类看不懂的错。
  # 用 subst 映射一个纯 ASCII 盘符再跑，工具链就正常了。
  if ($root -match '[^\x20-\x7E]') {
    throw @"
仓库路径含非 ASCII 字符，交叉编译的 linker 会解析失败：
  $root
请先映射盘符再构建（示例）：
  subst W: "$root"
  powershell -ExecutionPolicy Bypass -File W:\scripts\build_release_android.ps1
完成后可用 `subst W: /D` 解除映射。
"@
  }

  $match = Select-String -Path pubspec.yaml -Pattern '^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$'
  if (-not $match) { throw 'pubspec.yaml must declare versionName+versionCode' }
  $versionName = $match.Matches[0].Groups[1].Value
  $versionCode = $match.Matches[0].Groups[2].Value
  $version = "$versionName+$versionCode"
  $signed = Test-Path 'android\key.properties'
  $githubRepo = '[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+'
  if (-not $ReleaseRepository) {
    $origin = git config --get remote.origin.url 2>$null
    if ($origin -match "^(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)(?<repo>$githubRepo?)(?:\.git)?/?$") {
      $ReleaseRepository = $Matches['repo']
    }
  }
  if ($ReleaseRepository -and $ReleaseRepository -notmatch "^$githubRepo$") {
    throw '-ReleaseRepository must use GitHub owner/repo form'
  }
  $sdk = $env:ANDROID_HOME
  if (-not $sdk) { $sdk = "$env:LOCALAPPDATA\Android\Sdk" }
  & (Join-Path $PSScriptRoot 'build_rust_android.ps1')
  $flutterArgs = @('--no-version-check', 'build', 'apk', '--release', '--target-platform', 'android-arm64')
  if ($ReleaseRepository) { $flutterArgs += "--dart-define=XIYUAN_RELEASE_REPOSITORY=$ReleaseRepository" }
  Invoke-Native flutter $flutterArgs
  $apk = 'build\app\outputs\flutter-apk\app-release.apk'
  $aapt = Join-Path $sdk 'build-tools\35.0.0\aapt.exe'
  Invoke-Native python @('scripts/android_release_metadata.py', $apk, $aapt)
  $metadata = Get-Content -Raw (Join-Path (Split-Path $apk) 'android-arm64.json') | ConvertFrom-Json
  if ($metadata.version -ne $versionName -or $metadata.versionCode -ne [int]$versionCode) {
    throw 'APK version does not match pubspec.yaml'
  }
  $signer = Join-Path $sdk 'build-tools\35.0.0\apksigner.bat'
  if (-not (Test-Path $signer)) { throw "APK signer not found at $signer" }
  Invoke-Native $signer @('verify', '--print-certs', $apk)
  New-Item -ItemType Directory -Force -Path dist | Out-Null
  $suffix = if ($signed) { 'signed' } else { 'test' }
  $out = "dist\掌上锡院_v${version}_arm64_${suffix}.apk"
  Copy-Item $apk $out -Force
  Write-Host "APK: $out"
  Write-Host "APK SHA-256: $((Get-FileHash -Algorithm SHA256 -LiteralPath $out).Hash.ToLowerInvariant())"
  if (-not $signed) {
    Write-Host 'NOTE: no android\key.properties -> debug signing, self-test only.' -ForegroundColor Yellow
  }
} finally {
  Pop-Location
}
