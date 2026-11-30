function Get-WindowsMediaCompilerReferences {
    $metadata = Join-Path $env:WINDIR 'System32\WinMetadata'
    foreach ($file in @('AI', 'Foundation', 'Graphics', 'Media', 'Storage', 'Devices')) {
        $path = Join-Path $metadata ('Windows.' + $file + '.winmd')
        if (-not (Test-Path -LiteralPath $path)) { throw "Required Windows metadata was not found: $path" }
        '/reference:' + $path
    }
    $gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL'
    foreach ($assembly in @('System.Runtime', 'System.Collections', 'System.ObjectModel', 'System.Runtime.InteropServices.WindowsRuntime')) {
        $match = Get-ChildItem -LiteralPath (Join-Path $gac $assembly) -Recurse -Filter ($assembly + '.dll') | Select-Object -First 1
        if (-not $match) { throw "Required Windows .NET assembly was not found: $assembly" }
        '/reference:' + $match.FullName
    }
}
