param([string]$OutputDirectory = (Join-Path $PSScriptRoot '..\dist'))
$ErrorActionPreference = 'Stop'

$appRoot = Split-Path -Parent $PSScriptRoot
$framework = [System.Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
$compiler = Join-Path $framework 'csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Run this build in Windows PowerShell 5.1.' }
$automation = [System.Management.Automation.PowerShell].Assembly.Location
$uiFiles = @('Theme.xaml', 'Settings.xaml', 'Warning.xaml', 'Break.xaml')
$appScript = Join-Path $appRoot 'CtrlAltChill.ps1'
$poseModel = Join-Path $appRoot 'assets\movenet-lightning.onnx'
$poseHash = '1AD4F8D6C2F776A9967DB3993C9CA740BC350104F9D37C151DC183FC29A464AD'
if ((Get-FileHash -LiteralPath $poseModel -Algorithm SHA256).Hash -ne $poseHash) {
    throw 'The MoveNet model digest does not match the pinned version.'
}
$scriptText = [IO.File]::ReadAllText($appScript)
$nameMatch = [regex]::Match($scriptText, '\$script:AppName\s*=\s*''([A-Za-z0-9 ]+)''')
if (-not $nameMatch.Success) { throw 'Application name was not found.' }
$appName = $nameMatch.Groups[1].Value
$versionMatch = [regex]::Match($scriptText, '\$script:Version\s*=\s*''v([0-9]+(?:\.[0-9]+)*)''')
if (-not $versionMatch.Success) { throw 'Application version was not found.' }
$versionParts = $versionMatch.Groups[1].Value.Split('.') + @('0', '0', '0')
$version = $versionParts[0..3] -join '.'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $PSScriptRoot 'Icon-Resources.ps1')
. (Join-Path $PSScriptRoot 'Windows-References.ps1')

$output = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
$result = Join-Path $output ($appName + '.exe')
$build = [IO.Directory]::CreateDirectory((Join-Path $output ('.build-' + [guid]::NewGuid().ToString('N')))).FullName
$exe = Join-Path $build ($appName + '.exe')
$icon = Join-Path $build ($appName + '.ico')
$versionSource = Join-Path $build 'Version.cs'
try {
    $theme = [IO.File]::ReadAllText((Join-Path $appRoot 'ui\Theme.xaml'))
    $iconStream = New-AppIconStream $theme @(16, 20, 24, 32, 40, 48, 64, 128, 256)
    try { [IO.File]::WriteAllBytes($icon, $iconStream.ToArray()) } finally { $iconStream.Dispose() }
    [IO.File]::WriteAllLines($versionSource, @(
        '[assembly: System.Reflection.AssemblyVersion("' + $version + '")]'
        '[assembly: System.Reflection.AssemblyFileVersion("' + $version + '")]'
    ))
    $compilerArguments = @(
        '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', ('/out:' + $exe),
        ('/win32manifest:' + (Join-Path $appRoot 'native\app.manifest')), ('/win32icon:' + $icon),
        ('/reference:' + $automation), '/reference:System.Windows.Forms.dll', '/reference:System.Drawing.dll',
        '/reference:System.Net.Http.dll', '/reference:System.Runtime.Serialization.dll',
        ('/reference:' + (Join-Path $framework 'WPF\WindowsBase.dll')),
        ('/reference:' + (Join-Path $framework 'WPF\PresentationCore.dll')),
        ('/resource:' + $appScript + ',CtrlAltChill.ps1'),
        ('/resource:' + (Join-Path $appRoot 'LICENSE') + ',LICENSE'),
        ('/resource:' + $poseModel + ',movenet.onnx'),
        ('/resource:' + (Join-Path $appRoot 'assets\Apache-2.0.txt') + ',Apache-2.0.txt'),
        ('/resource:' + (Join-Path $appRoot 'assets\MoveNet.NOTICE.txt') + ',MoveNet.NOTICE.txt')
    )
    foreach ($file in $uiFiles) {
        $compilerArguments += '/resource:' + (Join-Path $appRoot "ui\$file") + ",ui.$file"
    }
    $compilerArguments += @(Get-WindowsMediaCompilerReferences)
    $compilerArguments += $versionSource
    foreach ($file in @('Program', 'Desktop', 'OnlineQuotes', 'OnlineTips', 'StandGate', 'DeskStandGate', 'WinRtTask', 'PoseModel', 'StandCamera')) {
        $compilerArguments += Join-Path $appRoot "native\$file.cs"
    }
    & $compiler /utf8output $compilerArguments
    if ($LASTEXITCODE -ne 0) { throw "C# compilation failed ($LASTEXITCODE)." }
    Move-Item -LiteralPath $exe -Destination $result -Force
} finally {
    foreach ($file in @($exe, $icon, $versionSource)) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($build)
}
Write-Output "Portable application: $result"
Write-Output ("SHA256: " + (Get-FileHash -LiteralPath $result -Algorithm SHA256).Hash)
