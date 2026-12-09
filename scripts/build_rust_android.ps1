# Build the Android Rust core from an ASCII path. -Emulator stages x86_64 for debug.
[CmdletBinding()]
param([switch]$Emulator)
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$asciiPathPattern = '[^\x20-\x7E]'
if ($repo -match $asciiPathPattern) {
    throw "Android Rust builds require an ASCII path. Run subst W: `"$repo`", then W:\scripts\build_rust_android.ps1."
}
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\Sdk" }
$ndkVersion = '28.2.13676358'
$ndkRoot = Join-Path $sdk "ndk\$ndkVersion"
$toolchain = Join-Path $ndkRoot 'toolchains\llvm\prebuilt\windows-x86_64\bin'
if (-not (Test-Path $toolchain)) {
    throw "NDK toolchain not found: $toolchain  (install via sdkmanager: ndk;$ndkVersion)"
}

$env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
$target = if ($Emulator) { 'x86_64-linux-android' } else { 'aarch64-linux-android' }
$abi = if ($Emulator) { 'x86_64' } else { 'arm64-v8a' }
$targetEnv = $target.Replace('-', '_')
$linker = Join-Path $toolchain "$($target)21-clang.cmd"
[Environment]::SetEnvironmentVariable("CARGO_TARGET_$($targetEnv.ToUpperInvariant())_LINKER", $linker, 'Process')
[Environment]::SetEnvironmentVariable("CC_$targetEnv", $linker, 'Process')
[Environment]::SetEnvironmentVariable("AR_$targetEnv", (Join-Path $toolchain 'llvm-ar.exe'), 'Process')

Push-Location (Join-Path $repo 'rust')
try {
    $ErrorActionPreference = 'Continue'
    cargo build --locked --release --target $target -p campus_network_ffi
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}

$so = Join-Path $repo "rust/target/$target/release/libcampus_network_ffi.so"
if (-not (Test-Path $so)) { throw "built library not found: $so" }
$destDir = Join-Path $repo "android/app/src/main/jniLibs/$abi"
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
Copy-Item -Force $so (Join-Path $destDir 'libcampus_network_ffi.so')
$size = (Get-Item (Join-Path $destDir 'libcampus_network_ffi.so')).Length
Write-Host "OK: android/app/src/main/jniLibs/$abi/libcampus_network_ffi.so ($size bytes)"
