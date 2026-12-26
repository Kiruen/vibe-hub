"""Deploy VibeHub dual-mode Bridge to remote Windows host (reads .local-config.json)."""
import base64
import io
import json
import os
import subprocess
import sys
import time
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLIENT = Path.home() / ".codex/skills/shared-lan-ssh/scripts/shared_ssh.py"
LOCAL_CFG = json.loads((ROOT / ".local-config.json").read_text("utf-8"))
PROFILE_126 = LOCAL_CFG["bridge126ProfileId"]
SECRETS_FILE = ROOT / ".secrets.json"
WS_SRC = Path(r"C:\Projects\Capable\codex-pocket\node_modules\ws")


def ssh_ps(cmd: str, timeout: int = 30) -> str:
    proc = subprocess.run(
        [sys.executable, str(CLIENT), "exec", "--profile-id", PROFILE_126, "--command", cmd, "--timeout", str(timeout)],
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        env={**os.environ, "PYTHONIOENCODING": "utf-8"},
    )
    if proc.returncode != 0 and not proc.stdout.strip():
        raise RuntimeError(f"SSH helper failed: {proc.stderr[:1000]}")
    res = json.loads(proc.stdout)
    if res.get("timedOut") or res.get("exitCode") != 0:
        raise RuntimeError(f"Remote error (exit {res.get('exitCode')}): {(res.get('stderr') or res.get('stdout'))[-2000:]}")
    return res.get("stdout", "")


def build_zip() -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for fname in [
            "index.mjs",
            "rpc.mjs",
            "delivery.mjs",
            "branches.mjs",
            "diagnostics.mjs",
            "jarvis_journal.mjs",
            "jarvis_nls.mjs",
            "recall.mjs",
            "semantic_index.mjs",
            "desktop_owner.mjs",
            "presentation.mjs",
            "chatgpt.mjs",
            "t3_store.mjs",
            "event_bus.mjs",
            "history_lag.mjs",
            "package.json",
            "providers/handoff.mjs",
            "providers/antigravity.mjs",
        ]:
            zf.write(ROOT / "bridge" / fname, fname)
        tray_file = ROOT / "tray" / "CodexBridgeTray.ps1"
        if tray_file.exists():
            zf.write(tray_file, "CodexBridgeTray.ps1")
        assert WS_SRC.exists(), f"Missing ws package at {WS_SRC}"
        for p in WS_SRC.rglob("*"):
            if p.is_file():
                rel = Path("node_modules/ws") / p.relative_to(WS_SRC)
                zf.write(p, rel.as_posix())
    return buf.getvalue()


def upload_zip(data: bytes, remote_zip: str) -> None:
    b64 = base64.b64encode(data).decode("ascii")
    ssh_ps(
        f"New-Item -ItemType Directory -Force -Path 'C:\\VibeHubBridge' | Out-Null; "
        f"Set-Content -LiteralPath '{remote_zip}.b64' -Value '' -NoNewline -Encoding Ascii"
    )
    chunk_size = 5500
    for i in range(0, len(b64), chunk_size):
        chunk = b64[i : i + chunk_size]
        ssh_ps(f"Add-Content -LiteralPath '{remote_zip}.b64' -Value '{chunk}' -NoNewline -Encoding Ascii")
    ssh_ps(
        f"$b64 = Get-Content -LiteralPath '{remote_zip}.b64' -Raw; "
        f"[IO.File]::WriteAllBytes('{remote_zip}', [Convert]::FromBase64String($b64)); "
        f"Remove-Item -LiteralPath '{remote_zip}.b64' -Force"
    )


def deploy():
    token = json.loads(SECRETS_FILE.read_text("utf-8"))["token"]
    payload = build_zip()
    print(f"[1/5] Uploading bridge bundle ({len(payload):,} bytes) to 126...")
    upload_zip(payload, r"C:\VibeHubBridge\bundle.zip")

    print("[2/5] Stopping old bridge (if any) and extracting bundle...")
    ssh_ps(
        r"""
Stop-ScheduledTask -TaskName 'CodexMobileBridge' -EA SilentlyContinue;
Stop-ScheduledTask -TaskName 'CodexMobileTray' -EA SilentlyContinue;
Unregister-ScheduledTask -TaskName 'CodexMobileBridge' -Confirm:$false -EA SilentlyContinue;
Unregister-ScheduledTask -TaskName 'CodexMobileTray' -Confirm:$false -EA SilentlyContinue;
Stop-ScheduledTask -TaskName 'VibeHubBridge' -EA SilentlyContinue;
Stop-ScheduledTask -TaskName 'VibeHubTray' -EA SilentlyContinue;
Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object { $_.CommandLine -like '*CodexMobileBridge*' -or $_.CommandLine -like '*VibeHubBridge*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue };
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*CodexBridgeTray.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue };
Start-Sleep -Milliseconds 300;
Expand-Archive -LiteralPath 'C:\VibeHubBridge\bundle.zip' -DestinationPath 'C:\VibeHubBridge' -Force;
Remove-Item -LiteralPath 'C:\VibeHubBridge\bundle.zip' -Force
"""
    )

    print("[3/5] Writing .env and opening firewall port 17880...")
    env_b64 = base64.b64encode(
        (
            f"ACCESS_TOKEN={token}\n"
            f"BRIDGE_TOKEN={token}\n"
            f"RELAY_URL={LOCAL_CFG['relayUrl']}\n"
            f"DIRECT_PORT=17880\n"
            f"DIRECT_HOST=0.0.0.0\n"
            f"BRIDGE_ID={LOCAL_CFG['bridge126Id']}\n"
            f"BRIDGE_NAME={LOCAL_CFG['bridge126Name']}\n"
        ).encode("utf-8")
    ).decode("ascii")
    ssh_ps(
        f"[IO.File]::WriteAllBytes('C:\\VibeHubBridge\\.env', [Convert]::FromBase64String('{env_b64}')); "
        f"Remove-NetFirewallRule -DisplayName 'CodexMobileBridge' -EA SilentlyContinue; "
        f"if (-not (Get-NetFirewallRule -DisplayName 'VibeHubBridge' -EA SilentlyContinue)) {{ "
        f"New-NetFirewallRule -DisplayName 'VibeHubBridge' -Direction Inbound -Protocol TCP -LocalPort 17880 -Action Allow | Out-Null }}"
    )

    print("[4/5] Starting VibeHubBridge daemon & registering startup task...")
    runner_b64 = base64.b64encode(
        (
            "@echo off\r\n"
            "cd /d C:\\VibeHubBridge\r\n"
            "\"C:\\Program Files\\nodejs\\node.exe\" --env-file=.env index.mjs >> C:\\VibeHubBridge\\bridge.log 2>&1\r\n"
        ).encode("ascii")
    ).decode("ascii")
    ssh_ps(
        f"[IO.File]::WriteAllBytes('C:\\VibeHubBridge\\run-bridge.cmd', [Convert]::FromBase64String('{runner_b64}')); "
        r"""
$action = New-ScheduledTaskAction -Execute 'C:\Program Files\nodejs\node.exe' -Argument '--env-file=C:\VibeHubBridge\.env C:\VibeHubBridge\index.mjs' -WorkingDirectory 'C:\VibeHubBridge';
$trigger = New-ScheduledTaskTrigger -AtLogOn;
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Days 365);
Register-ScheduledTask -TaskName 'VibeHubBridge' -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null;
Start-ScheduledTask -TaskName 'VibeHubBridge';
$trayAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\VibeHubBridge\CodexBridgeTray.ps1 -TaskName VibeHubBridge -BridgeDir C:\VibeHubBridge -Port 17880';
$trayTrigger = New-ScheduledTaskTrigger -AtLogOn;
Register-ScheduledTask -TaskName 'VibeHubTray' -Action $trayAction -Trigger $trayTrigger -Force | Out-Null;
Start-ScheduledTask -TaskName 'VibeHubTray' -EA SilentlyContinue;
Start-Sleep -Seconds 2;
Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object { $_.CommandLine -like '*VibeHubBridge*' } | Select-Object ProcessId, CommandLine
"""
    )

    print("[5/5] Verifying Direct Tailscale & 1.15 Relay health...")
    time.sleep(1.5)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(LOCAL_CFG["bridge126HealthUrl"], timeout=5) as r:
        print("Direct Tailscale:", r.read().decode("utf-8"))
    with opener.open(LOCAL_CFG["relayUrl"].rstrip("/") + "/health", timeout=8) as r:
        print("Relay:", r.read().decode("utf-8"))


if __name__ == "__main__":
    deploy()
