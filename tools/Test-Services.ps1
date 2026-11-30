param([switch]$Online)
$ErrorActionPreference = 'Stop'

$appRoot = Split-Path -Parent $PSScriptRoot
$framework = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
$compiler = Join-Path $framework 'csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Run these checks in Windows PowerShell 5.1.' }
. (Join-Path $PSScriptRoot 'Windows-References.ps1')

$test = Join-Path ([IO.Path]::GetTempPath()) ('CtrlAltChill-Services-' + [guid]::NewGuid().ToString('N') + '.exe')
$compilerArguments = @(
    '/nologo', '/utf8output', '/target:exe', ('/out:' + $test),
    '/reference:System.Net.Http.dll', '/reference:System.Runtime.Serialization.dll',
    ('/reference:' + (Join-Path $framework 'WPF\WindowsBase.dll')),
    ('/resource:' + (Join-Path $appRoot 'assets\movenet-lightning.onnx') + ',movenet.onnx')
)
$compilerArguments += @(Get-WindowsMediaCompilerReferences)
foreach ($file in @('OnlineQuotes', 'OnlineTips', 'StandGate', 'DeskStandGate', 'WinRtTask', 'PoseModel', 'StandCamera')) {
    $compilerArguments += Join-Path $appRoot "native\$file.cs"
}
$compilerArguments += Join-Path $PSScriptRoot 'ServiceChecks.cs'
try {
    & $compiler $compilerArguments
    if ($LASTEXITCODE) { throw "Service test compilation failed ($LASTEXITCODE)." }
    if ($Online) { & $test --online } else { & $test }
    if ($LASTEXITCODE) { throw "Services did not pass ($LASTEXITCODE)." }
} finally { [IO.File]::Delete($test) }
