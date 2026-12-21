param([string]$Version, [switch]$AndroidOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $root 'app'
$distDir = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $distDir | Out-Null
. (Join-Path $PSScriptRoot 'verify_apk.ps1')
$versionLine = Select-String -LiteralPath (Join-Path $appDir 'pubspec.yaml') -Pattern '^version:\s*([^+\s]+)'
$appVersion = 'v' + $versionLine.Matches[0].Groups[1].Value
if (!$Version) { $Version = $appVersion }
if ($Version -ne $appVersion) { throw 'Release tag must match pubspec.yaml version' }
$privateValues = @()
if (Test-Path (Join-Path $root '.local-config.json')) {
    $cfg = Get-Content -LiteralPath (Join-Path $root '.local-config.json') -Raw | ConvertFrom-Json
    $privateValues += @($cfg.bridge126DirectUrl, $cfg.relayWsUrl) + @($cfg.directUrls)
}
if (Test-Path (Join-Path $root '.secrets.json')) {
    $privateValues += @((Get-Content -LiteralPath (Join-Path $root '.secrets.json') -Raw | ConvertFrom-Json).token)
}

Push-Location $appDir
try {
    Write-Output "[1/2] Building sanitized public Android APK ($Version)..."
    flutter build apk --release
    if ($LASTEXITCODE -ne 0) { throw 'Android build failed' }
    $apk = Join-Path $appDir 'build\app\outputs\flutter-apk\app-release.apk'
    Assert-ApkConfig -Path $apk -Values $privateValues
    $apkOut = Join-Path $distDir "VibeHub-$Version-android.apk"
    Copy-Item -LiteralPath $apk -Destination $apkOut -Force
    Write-Output "Public Android APK: $apkOut ($([math]::Round((Get-Item $apkOut).Length / 1MB, 2)) MB)"

    if ($AndroidOnly) { return }
    Write-Output "[2/2] Building sanitized public Windows Desktop x64 ($Version)..."
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw 'Windows build failed' }
    $winRel = Join-Path $appDir 'build\windows\x64\runner\Release'
    $zipOut = Join-Path $distDir "VibeHub-$Version-windows-x64.zip"
    if (Test-Path $zipOut) { Remove-Item -LiteralPath $zipOut -Force }
    Compress-Archive -Path "$winRel\*" -DestinationPath $zipOut -Force
    Write-Output "Public Windows ZIP: $zipOut ($([math]::Round((Get-Item $zipOut).Length / 1MB, 2)) MB)"
} finally {
    Pop-Location
}
