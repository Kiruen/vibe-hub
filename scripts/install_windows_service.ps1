param(
    [string]$BridgeDir = '',
    [int]$Port = 17880,
    [switch]$CleanLegacyTasks = $true,
    [switch]$Headless = $false,
    [switch]$NoLaunch = $false,
    [switch]$Uninstall = $false
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $BridgeDir) {
    $BridgeDir = Join-Path $repoRoot 'bridge'
}
$trayDir = Join-Path $repoRoot 'tray'
$csPath = Join-Path $trayDir 'VibeHubTray.cs'
$exePath = Join-Path $trayDir 'VibeHubTray.exe'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runName = 'VibeHubTray'
$shortcutPath = Join-Path ([Environment]::GetFolderPath('Programs')) 'VibeHub Bridge.lnk'

$legacyTasks = @(
    'CodexMobileBridgeLocal',
    'CodexMobileTrayLocal',
    'CodexMobileBridge',
    'CodexMobileTray',
    'VibeHubBridge',
    'VibeHubTray'
)

if ($Uninstall) {
    Get-Process -Name 'VibeHubTray' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction SilentlyContinue
    Write-Output "Uninstalled VibeHubTray autostart and shortcut."
    exit 0
}

# 1. Compile native zero-dependency VibeHubTray.exe using built-in .NET csc.exe
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (Test-Path $csPath) {
    if (-not (Test-Path $csc)) {
        throw "Missing .NET Framework compiler: $csc"
    }
    Get-Process -Name 'VibeHubTray' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
    & $csc /nologo /target:winexe /optimize+ /out:$exePath `
        /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll `
        $csPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exePath)) {
        throw "Failed to compile $exePath"
    }
    Write-Output "Compiled $exePath ($((Get-Item $exePath).Length) bytes)"
}

if (-not (Test-Path $exePath)) {
    throw "VibeHubTray.exe not found at $exePath"
}

# 2. Clean up legacy flaky Scheduled Tasks
if ($CleanLegacyTasks) {
    foreach ($tn in $legacyTasks) {
        $task = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
        if ($null -ne $task) {
            Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction SilentlyContinue
            Write-Output "Removed legacy scheduled task: $tn"
        }
    }
}

# 3. Register HKCU Run autostart (zero UAC, always launches tray + watchdog on logon)
$argsList = "--bridge-dir `"$BridgeDir`" --port $Port"
if ($Headless) {
    $argsList += " --headless"
}
$runCmd = "`"$exePath`" $argsList"
Set-ItemProperty -Path $runKey -Name $runName -Value $runCmd
Write-Output "Registered autostart: $runCmd"

# 4. Create Start Menu shortcut
$wsh = New-Object -ComObject WScript.Shell
$lnk = $wsh.CreateShortcut($shortcutPath)
$lnk.TargetPath = $exePath
$lnk.Arguments = "--bridge-dir `"$BridgeDir`" --port $Port"
$lnk.WorkingDirectory = $BridgeDir
$lnk.Description = 'VibeHub Bridge Tray & Watchdog'
$lnk.Save()
Write-Output "Created Start Menu shortcut: $shortcutPath"

# 5. Launch now unless -NoLaunch
if (-not $NoLaunch) {
    Start-Process -FilePath $exePath -ArgumentList $argsList -WorkingDirectory $BridgeDir
    Start-Sleep -Seconds 3
    $health = $null
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 5 -NoProxy
    } catch {}
    if ($null -ne $health) {
        Write-Output "Bridge healthy: $($health | ConvertTo-Json -Compress)"
    } else {
        Write-Output "Tray launched; bridge is warming up on port $Port."
    }
}
