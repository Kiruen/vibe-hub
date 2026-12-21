$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$secrets = Get-Content -LiteralPath (Join-Path $root '.secrets.json') -Raw | ConvertFrom-Json
$cfg = Get-Content -LiteralPath (Join-Path $root '.local-config.json') -Raw | ConvertFrom-Json
$token = $secrets.token
if (-not $token -or -not $cfg.bridge126DirectUrl -or -not $cfg.relayWsUrl -or @($cfg.directUrls).Count -eq 0) {
    throw 'Missing private connection settings'
}
$directUrlsCsv = ($cfg.directUrls -join ',')
. (Join-Path $PSScriptRoot 'verify_apk.ps1')

Push-Location (Join-Path $root 'app')
try {
    flutter build apk --release `
        "--dart-define=CODEX_DIRECT_URL=$($cfg.bridge126DirectUrl)" `
        "--dart-define=CODEX_DIRECT_URLS=$directUrlsCsv" `
        "--dart-define=CODEX_RELAY_URL=$($cfg.relayWsUrl)" `
        "--dart-define=CODEX_TOKEN=$token"
    if ($LASTEXITCODE -ne 0) { throw 'Android build failed' }
} finally {
    Pop-Location
}
$apk = Join-Path $root 'app\build\app\outputs\flutter-apk\app-release.apk'
Assert-ApkConfig -Path $apk -Private -Values @($token, $cfg.bridge126DirectUrl, $cfg.relayWsUrl, $directUrlsCsv)
$out = Join-Path $root 'vibe-hub-release.apk'
Copy-Item -LiteralPath $apk -Destination $out -Force
Write-Output "APK ready: $out ($([math]::Round((Get-Item $out).Length / 1MB, 2)) MB)"
