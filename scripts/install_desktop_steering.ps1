param([switch]$Enable, [switch]$Disable)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $env:LOCALAPPDATA 'VibeHub\desktop-steering'
$override = Join-Path $target 'codex.exe'
$previousPath = Join-Path $target 'previous-cli-path.txt'
if ($Enable -and $Disable) { throw 'Choose Enable or Disable' }
if ($Disable) {
    if ([Environment]::GetEnvironmentVariable('CODEX_CLI_PATH', 'User') -eq $override) {
        $previous = if (Test-Path $previousPath) { Get-Content -LiteralPath $previousPath -Raw } else { '' }
        [Environment]::SetEnvironmentVariable('CODEX_CLI_PATH', $previous, 'User')
    }
    Write-Host 'Desktop steering disabled. The original launcher is restored on the next desktop restart.'
    return
}
$node = Join-Path $env:ProgramFiles 'nodejs\node.exe'
if (-not (Test-Path $node)) { throw 'Node.js is required on the desktop host' }
$ws = Join-Path $root 'bridge\node_modules\ws'
if (-not (Test-Path $ws)) { throw 'Install Bridge dependencies first' }
New-Item -ItemType Directory -Path $target -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $target 'node_modules') -Force | Out-Null
foreach ($file in @('desktop_launcher.mjs','desktop_owner.mjs','rpc.mjs')) {
    Copy-Item -LiteralPath (Join-Path $root "bridge\$file") -Destination $target -Force
}
Copy-Item -LiteralPath $ws -Destination (Join-Path $target 'node_modules') -Recurse -Force
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $compiler)) { throw 'Windows C# compiler is missing' }
& $compiler /nologo /target:exe "/out:$override" (Join-Path $PSScriptRoot 'desktop-steering-launcher.cs')
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $override)) { throw 'Failed to build desktop launcher' }
& $override --version
if ($LASTEXITCODE -ne 0) { throw 'Desktop launcher version check failed' }
if ($Enable) {
    $previous = [Environment]::GetEnvironmentVariable('CODEX_CLI_PATH','User')
    if ($previous -ne $override) {
        [IO.File]::WriteAllText($previousPath, [string]$previous)
        [Environment]::SetEnvironmentVariable('CODEX_CLI_PATH',$override,'User')
    }
    Write-Host 'Desktop steering enabled for the next desktop restart. Use -Disable to restore the official launcher.'
} else {
    Write-Host 'Desktop steering launcher staged. Use -Enable to opt in, or -Disable to restore.'
}
