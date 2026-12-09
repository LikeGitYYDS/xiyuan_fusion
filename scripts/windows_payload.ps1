param([Parameter(Mandatory)][string]$OutputFile)
$ErrorActionPreference = 'Stop'

# 安装与卸载共用同一份明细。Release 里的 Flutter 产物和随包 OCS Desktop
# 一起进安装包；OCS 不复制进 build 目录，避免每次 Flutter 构建都搬 500 MB。
$release = (Resolve-Path (Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release')).Path
$component = (Resolve-Path (Join-Path $PSScriptRoot '..\components\ocs-desktop')).Path
$excluded = @(
    'data\flutter_assets\kernel_blob.bin',
    'data\flutter_assets\isolate_snapshot_data',
    'data\flutter_assets\vm_snapshot_data'
)

$entries = [System.Collections.Generic.List[object]]::new()
Get-ChildItem -LiteralPath $release -Recurse -File -Force | ForEach-Object {
    $target = $_.FullName.Substring($release.Length + 1)
    if ($target -notin $excluded) {
        $entries.Add([pscustomobject]@{ Target = $target; Source = $_.FullName })
    }
}
Get-ChildItem -LiteralPath $component -Recurse -File -Force | ForEach-Object {
    $relative = $_.FullName.Substring($component.Length + 1)
    $entries.Add([pscustomobject]@{
        Target = 'components\ocs-desktop\' + $relative
        Source = $_.FullName
    })
}

$files = @($entries | ForEach-Object { $_.Target } | Sort-Object)
foreach ($required in @(
    'xiyuan_pocket.exe',
    'flutter_windows.dll',
    'data\app.so',
    'campus_network_ffi.dll',
    'components\ocs-desktop\OCS Desktop.exe',
    'components\ocs-desktop\resources\app.asar',
    'components\ocs-desktop\resources\bin\chrome\chrome.zip',
    'components\ocs-desktop\ocs_integrity.txt'
)) {
    if ($required -notin $files) { throw "Release payload missing: $required" }
}

$lines = [System.Collections.Generic.List[string]]::new()
$dirs = [System.Collections.Generic.HashSet[string]]::new()
$lines.Add('!macro InstallPayload')
foreach ($dirGroup in ($entries | Group-Object { [IO.Path]::GetDirectoryName($_.Target) })) {
    $dir = $dirGroup.Name
    $outDir = if ($dir) { '$INSTDIR\' + $dir.Replace('$', '$$') } else { '$INSTDIR' }
    $lines.Add('  SetOutPath "' + $outDir + '"')
    foreach ($entry in $dirGroup.Group) {
        $lines.Add('  File "' + $entry.Source.Replace('$', '$$') + '"')
    }
    while ($dir) {
        [void]$dirs.Add($dir)
        $dir = [IO.Path]::GetDirectoryName($dir)
    }
}
$lines.Add('!macroend')
$lines.Add('!macro UninstallPayload')
foreach ($file in $files) {
    $lines.Add('  Delete "$INSTDIR\' + $file.Replace('$', '$$') + '"')
}
foreach ($dir in ($dirs | Sort-Object Length -Descending)) {
    $lines.Add('  RMDir "$INSTDIR\' + $dir.Replace('$', '$$') + '"')
}
$lines.Add('!macroend')
[IO.File]::WriteAllLines($OutputFile, $lines, [Text.UTF8Encoding]::new($true))
