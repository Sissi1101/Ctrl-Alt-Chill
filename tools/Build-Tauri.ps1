param(
    [string]$OutputDirectory,
    [string]$Cargo = 'cargo.exe'
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$desktop = Join-Path $root 'desktop\src-tauri'
$spec = Get-Content -LiteralPath (Join-Path $desktop 'tauri.conf.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$version = $spec.version
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root ("dist\v" + $version) }
$output = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
$appName = $spec.productName
$target = 'x86_64-pc-windows-msvc'
$model = Join-Path $root 'assets\movenet-lightning.onnx'
if ((Get-FileHash -LiteralPath $model).Hash -ne '1AD4F8D6C2F776A9967DB3993C9CA740BC350104F9D37C151DC183FC29A464AD') {
    throw 'The camera model does not match its pinned digest.'
}

function Write-RustNotices($metadata, [string]$destination) {
    $nodes = @{}
    foreach ($node in $metadata.resolve.nodes) { $nodes[$node.id] = $node }
    $seen = [Collections.Generic.HashSet[string]]::new()
    $pending = [Collections.Generic.Queue[string]]::new()
    $pending.Enqueue($metadata.resolve.root)
    while ($pending.Count) {
        $id = $pending.Dequeue()
        if (-not $seen.Add($id)) { continue }
        foreach ($dependency in $nodes[$id].deps) {
            if ($dependency.dep_kinds | Where-Object { -not $_.kind }) { $pending.Enqueue($dependency.pkg) }
        }
    }
    [void][IO.Directory]::CreateDirectory($destination)
    $summary = foreach ($crate in ($metadata.packages | Sort-Object name,version)) {
        if ($crate.id -eq $metadata.resolve.root -or -not $seen.Contains($crate.id)) { continue }
        $crateRoot = [IO.Path]::GetDirectoryName($crate.manifest_path)
        $notices = @(Get-ChildItem -LiteralPath $crateRoot -File | Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|COPYRIGHT)($|[-_.])' })
        if ($crate.license_file) {
            $specified = Join-Path $crateRoot $crate.license_file
            if (Test-Path -LiteralPath $specified -PathType Leaf) { $notices += Get-Item -LiteralPath $specified }
        }
        if ($notices.Count -gt 0) {
            $crateNotices = [IO.Directory]::CreateDirectory((Join-Path $destination ($crate.name + '-' + $crate.version))).FullName
            foreach ($file in $notices) { Copy-Item -LiteralPath $file.FullName -Destination $crateNotices }
        }
        "$($crate.name) $($crate.version)  $($crate.license)"
    }
    [IO.File]::WriteAllLines((Join-Path $destination 'Rust dependencies.txt'), [string[]]$summary)
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $PSScriptRoot 'Icon-Resources.ps1')
. (Join-Path $PSScriptRoot 'Windows-References.ps1')
$icons = [IO.Directory]::CreateDirectory((Join-Path $desktop 'icons')).FullName
$theme = [IO.File]::ReadAllText((Join-Path $root 'ui\Theme.xaml'))
$icon = New-AppIconStream $theme @(16, 20, 24, 32, 40, 48, 64, 128, 256)
try { [IO.File]::WriteAllBytes((Join-Path $icons 'icon.ico'), $icon.ToArray()) } finally { $icon.Dispose() }
$mark = New-AppIconStream $theme @(256)
try {
    $bytes = $mark.ToArray()
    $offset = [BitConverter]::ToInt32($bytes, 18)
    $image = [byte[]]$bytes[$offset..($bytes.Length - 1)]
    [IO.File]::WriteAllBytes((Join-Path $icons 'icon.png'), $image)
    [IO.File]::WriteAllBytes((Join-Path $root 'desktop\web\icon.png'), $image)
} finally { $mark.Dispose() }

$stage = [IO.Directory]::CreateDirectory((Join-Path $output ('.staging-' + [guid]::NewGuid().ToString('N')))).FullName
try {
    $package = [IO.Directory]::CreateDirectory((Join-Path $stage $appName)).FullName
    $runtime = [IO.Directory]::CreateDirectory((Join-Path $package 'runtime')).FullName
    $framework = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
    $csc = Join-Path $framework 'csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) { throw 'Run the script with Windows PowerShell 5.1.' }
    $helper = Join-Path $runtime 'MY Reminder Runtime.exe'
    $arguments = @('/nologo', '/utf8output', '/platform:x64', '/target:exe', '/optimize+',
        ('/out:' + $helper), ('/win32manifest:' + (Join-Path $root 'native\app.manifest')),
        '/reference:System.Net.Http.dll', '/reference:System.Runtime.Serialization.dll', '/reference:System.Web.Extensions.dll',
        '/reference:Microsoft.CSharp.dll', ('/reference:' + (Join-Path $framework 'WPF\WindowsBase.dll')))
    $arguments += @(Get-WindowsMediaCompilerReferences)
    $arguments += Join-Path $root 'desktop\windows-runtime\PortableRuntime.cs'
    foreach ($name in @('OnlineQuotes','OnlineTips','StandGate','DeskStandGate','WinRtTask','PoseModel','StandCamera')) {
        $arguments += Join-Path $root "native\$name.cs"
    }
    & $csc $arguments
    if ($LASTEXITCODE) { throw 'The Windows runtime failed to compile.' }
    Copy-Item -LiteralPath $model, (Join-Path $root 'assets\Apache-2.0.txt'), (Join-Path $root 'assets\MoveNet.NOTICE.txt') -Destination $runtime
    & $helper self-test
    if ($LASTEXITCODE) { throw 'The separate camera model did not pass its inference test.' }

    $targetRoot = if ($env:CARGO_TARGET_DIR) { [IO.Path]::GetFullPath($env:CARGO_TARGET_DIR) } else { Join-Path $desktop 'target' }
    Push-Location -LiteralPath $desktop
    try {
        & $Cargo build --locked --release --target $target
        if ($LASTEXITCODE) { throw 'The Tauri application failed to compile.' }
        $metadata = & $Cargo metadata --locked --format-version 1 --filter-platform $target
        if ($LASTEXITCODE) { throw 'The locked dependency inventory was not available.' }
        Write-RustNotices (($metadata -join "`n") | ConvertFrom-Json) (Join-Path $package 'licenses')
    } finally { Pop-Location }
    Copy-Item -LiteralPath (Join-Path $targetRoot "$target\release\my-reminder.exe") -Destination (Join-Path $package ($appName + '.exe'))
    Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $package
    [IO.File]::WriteAllLines((Join-Path $package '使用说明.txt'), @(
        "MY Reminder $version",
        '将整个文件夹解压到可写目录，再双击 MY Reminder.exe。请让 runtime 文件夹与 EXE 保持同级。',
        '需要 Windows 10/11 x64 和系统 WebView2 Evergreen 运行时。',
        '从旧版升级时，把同目录的 config.json、wallpapers、videos 复制到新程序目录。',
        '点击「启动提醒」后程序收起到托盘。右键托盘可以立即休息、暂停提醒或退出。',
        '使用「扩展」显示模式时，所有屏幕同步显示休息界面。任一屏结束休息，所有休息窗口关闭。',
        '开启摄像头后，起身开始计时，坐下暂停，再起身继续。离开镜头可以继续休息。休息结束后关闭摄像头。'
    ), [Text.UTF8Encoding]::new($true))
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = Join-Path $output "$appName-v$version-windows-x64.zip"
    $newZip = Join-Path $stage 'portable.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($package, $newZip, [IO.Compression.CompressionLevel]::Optimal, $true)
    Move-Item -LiteralPath $newZip -Destination $zip -Force
    Write-Output "Portable ZIP: $zip"
    Write-Output ("SHA256: " + (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash)
} finally {
    $normalized = [IO.Path]::GetFullPath($stage)
    $parent = [IO.Path]::GetFullPath($output).TrimEnd([IO.Path]::DirectorySeparatorChar)
    if ([IO.Path]::GetDirectoryName($normalized) -eq $parent -and [IO.Path]::GetFileName($normalized).StartsWith('.staging-')) {
        Remove-Item -LiteralPath $normalized -Recurse -Force
    }
}
