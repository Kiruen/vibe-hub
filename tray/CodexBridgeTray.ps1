param(
    [string]$TaskName = 'CodexMobileBridge',
    [string]$BridgeDir = 'C:\CodexMobileBridge',
    [int]$Port = 17880
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Single-instance guard
$mutexName = "Local\CodexBridgeTray_$TaskName"
$createdNew = $false
$mutex = [Threading.Mutex]::new($true, $mutexName, [ref]$createdNew)
if (-not $createdNew) { exit 0 }

function New-CodexIcon([bool]$Online) {
    $bmp = [System.Drawing.Bitmap]::new(32, 32)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    $bgBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 20, 20, 24))
    $g.FillEllipse($bgBrush, 1, 1, 30, 30)

    $ringPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(255, 165, 180, 252), 2.8)
    $g.DrawArc($ringPen, 7, 7, 18, 18, 40, 280)

    $dotColor = if ($Online) { [System.Drawing.Color]::FromArgb(255, 52, 211, 153) } else { [System.Drawing.Color]::FromArgb(255, 239, 68, 68) }
    $dotBrush = [System.Drawing.SolidBrush]::new($dotColor)
    $g.FillEllipse($dotBrush, 21, 21, 9, 9)

    $g.Dispose()
    $hIcon = $bmp.GetHicon()
    return [System.Drawing.Icon]::FromHandle($hIcon)
}

$iconOnline = New-CodexIcon $true
$iconOffline = New-CodexIcon $false

$tray = [System.Windows.Forms.NotifyIcon]::new()
$tray.Icon = $iconOffline
$tray.Text = "Codex Bridge · 检测中..."
$tray.Visible = $true

$menu = [System.Windows.Forms.ContextMenuStrip]::new()

$itemStatus = [System.Windows.Forms.ToolStripMenuItem]::new("状态: 检测中...")
$itemStatus.Enabled = $false
[void]$menu.Items.Add($itemStatus)
[void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

$itemOpen = [System.Windows.Forms.ToolStripMenuItem]::new("打开管理面板")
$itemOpen.Add_Click({ Start-Process "http://127.0.0.1:$Port/" })
[void]$menu.Items.Add($itemOpen)

$userStopped = $false
$failCount = 0

$itemRestart = [System.Windows.Forms.ToolStripMenuItem]::new("重启 Bridge 服务")
$itemRestart.Add_Click({
    $script:userStopped = $false
    $script:failCount = 0
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
        Where-Object { $_.CommandLine -like "*$BridgeDir*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue }
    Start-Sleep -Milliseconds 300
    Start-ScheduledTask -TaskName $TaskName -EA SilentlyContinue
})
[void]$menu.Items.Add($itemRestart)

$itemStop = [System.Windows.Forms.ToolStripMenuItem]::new("停止 Bridge 服务")
$itemStop.Add_Click({
    $script:userStopped = $true
    Stop-ScheduledTask -TaskName $TaskName -EA SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
        Where-Object { $_.CommandLine -like "*$BridgeDir*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue }
})
[void]$menu.Items.Add($itemStop)

$itemAutoStart = [System.Windows.Forms.ToolStripMenuItem]::new("开机自启动")
$itemAutoStart.CheckOnClick = $true
try {
    $t = Get-ScheduledTask -TaskName $TaskName -EA SilentlyContinue
    $itemAutoStart.Checked = ($null -ne $t -and $t.State -ne 'Disabled')
} catch { $itemAutoStart.Checked = $true }
$itemAutoStart.Add_Click({
    $trayTaskName = $TaskName -replace 'Bridge', 'Tray'
    if ($itemAutoStart.Checked) {
        Enable-ScheduledTask -TaskName $TaskName -EA SilentlyContinue | Out-Null
        Enable-ScheduledTask -TaskName $trayTaskName -EA SilentlyContinue | Out-Null
    } else {
        Disable-ScheduledTask -TaskName $TaskName -EA SilentlyContinue | Out-Null
        Disable-ScheduledTask -TaskName $trayTaskName -EA SilentlyContinue | Out-Null
    }
})
[void]$menu.Items.Add($itemAutoStart)

$itemLog = [System.Windows.Forms.ToolStripMenuItem]::new("打开目录")
$itemLog.Add_Click({ Start-Process explorer.exe $BridgeDir })
[void]$menu.Items.Add($itemLog)

[void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

$itemLoginCodex = [System.Windows.Forms.ToolStripMenuItem]::new("登录 Codex / ChatGPT…")
$itemLoginCodex.Add_Click({ Start-Process powershell.exe -ArgumentList "-NoExit", "-Command", "codex login" })
[void]$menu.Items.Add($itemLoginCodex)

$itemLoginAgy = [System.Windows.Forms.ToolStripMenuItem]::new("登录 Antigravity (Gemini)…")
$itemLoginAgy.Add_Click({ Start-Process powershell.exe -ArgumentList "-NoExit", "-Command", "agy" })
[void]$menu.Items.Add($itemLoginAgy)

[void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

$itemExit = [System.Windows.Forms.ToolStripMenuItem]::new("退出托盘图标")
$itemExit.Add_Click({
    $tray.Visible = $false
    $tray.Dispose()
    [System.Windows.Forms.Application]::Exit()
})
[void]$menu.Items.Add($itemExit)

$tray.ContextMenuStrip = $menu
$tray.Add_DoubleClick({ Start-Process "http://127.0.0.1:$Port/" })

$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = 15000
$updateStatus = {
    try {
        $req = [System.Net.WebRequest]::Create("http://127.0.0.1:$Port/health")
        $req.Proxy = $null
        $req.Timeout = 4000
        $resp = $req.GetResponse()
        $sr = [System.IO.StreamReader]::new($resp.GetResponseStream())
        $json = $sr.ReadToEnd() | ConvertFrom-Json
        $sr.Close(); $resp.Close()
        $script:failCount = 0
        $relayTag = if ($json.relayConnected) { "中转在线" } else { "中转重连" }
        $msgPart = if ($json.messages -and [int]$json.messages -gt 0) { "/$($json.messages)句" } else { "" }
        $itemStatus.Text = "$($json.hostName) · $($json.projects)项目/$($json.threads)对话$msgPart · $relayTag"
        $tray.Text = "VibeHub ($($json.hostName)) · $relayTag"
        $tray.Icon = $iconOnline
    } catch {
        $script:failCount++
        $alive = $null -ne (Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -EA SilentlyContinue |
            Where-Object { $_.CommandLine -like "*$BridgeDir*" } | Select-Object -First 1)
        if ($alive) {
            # Process is alive (just briefly busy); don't spam or restart
            $script:failCount = 0
            return
        }
        $itemStatus.Text = if ($script:userStopped) { "Bridge 已手动停止" } else { "Bridge 未运行（正在静默恢复）" }
        $tray.Text = "VibeHub · 未运行"
        $tray.Icon = $iconOffline
        if (-not $script:userStopped -and $script:failCount -ge 2) {
            $script:failCount = 0
            Start-ScheduledTask -TaskName $TaskName -EA SilentlyContinue
        }
    }
}
$timer.Add_Tick($updateStatus)
$timer.Start()
& $updateStatus

[System.Windows.Forms.Application]::Run()
$mutex.ReleaseMutex()
$mutex.Dispose()
