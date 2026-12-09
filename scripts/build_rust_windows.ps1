# Build the Rust campus-network core for Windows (release).
# Usage: powershell -ExecutionPolicy Bypass -File scripts/build_rust_windows.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$rustDir = Join-Path $root 'rust'

if (-not (Test-Path $rustDir)) { throw "rust dir not found: $rustDir" }

# cargo is installed under %USERPROFILE%\.cargo\bin but may be missing from PATH.
$cargoBin = Join-Path $env:USERPROFILE '.cargo\bin'
if (Test-Path $cargoBin) { $env:PATH = "$cargoBin;$env:PATH" }

Push-Location $rustDir
try {
    cargo build --release
    if ($LASTEXITCODE -ne 0) { throw "cargo build --release failed ($LASTEXITCODE)" }
    cargo test -p campus_network
    if ($LASTEXITCODE -ne 0) { throw "cargo test -p campus_network failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$dll = Join-Path $rustDir 'target\release\campus_network_ffi.dll'
if (-not (Test-Path $dll)) { throw "missing artifact: $dll" }
Write-Host "OK: $dll"
