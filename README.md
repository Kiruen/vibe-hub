# VibeHub

**English** | [简体中文](README.zh-CN.md)

A multi-host **AI coding aggregation hub** for **Codex**, **T3 Code**, **Antigravity**, and **ChatGPT** — with smart **LAN / Tailscale Direct / HTTPS Relay** routing (`permessage-deflate`), **0ms instant-open caching**, **per-thread notebook & draft badges**, **hot SQLite backup/restore**, **elastic multi-observer groups**, and an **independent metadata sync service**.

## Highlights

- **Persistent Multi-Host Pool**: Maintain simultaneous Tailscale direct WebSockets to multiple Codex hosts (`Host-A`, `Host-B`, …) with an HTTPS relay fallback. Switching hosts is a 0ms context switch—never disconnects active machines.
- **Elastic Observer Groups**: Any number of mobile/desktop observers can join or leave the same host group at any time, concurrently subscribe to the same live thread, and receive real-time metadata broadcasts.
- **Same-Name Project Disambiguation**: Projects are keyed by `hostId::projectId`, displaying signature per-host color badges (`[Host-A]`, `[Host-B]`) in both the drawer and grouped views.
- **Independent Metadata & Cloud Backup**: Long-press any thread or project to pin, mark unread/read, set a custom alias, attach notes, add `#tags`, or hide locally. Synced via the relay's `meta.json` with one-tap cloud backup/restore and JSON import/export.
- **Rich Mobile Chat Experience**:
  - `reverse: true` timeline that opens directly at the latest message in 0ms
  - Multi-modal composer (`+` for gallery multi-image, camera, and arbitrary files) + pinch-to-zoom image lightbox
  - Collapsible quote/annotation pills (`💬 N notes`), interactive **Question** choice cards, and clickable web / local-file / `thread://` links
  - Relative time (`5m`) ↔ exact timestamp (`YYYY-MM-DD HH:mm:ss`) toggle + built-in **Demo Mode** for clean screenshots
- **Windows Host Tray & Self-Healing**: Built-in dark web admin panel (`http://127.0.0.1:17880/`), system tray icon, startup toggle, and 15-second watchdog auto-recovery.

## About ChatGPT Integration

- **Cloud ChatGPT History & `@` Cross-References**: VibeHub reads your ChatGPT cloud conversation list and history via your host's local `~/.codex/auth.json` OAuth session, allowing you to browse ChatGPT history natively and `@`-reference any ChatGPT conversation directly into Codex coding threads.
- **Native ChatGPT Mode (`~/.codex/chatgpt-chats`)**: Because OpenAI's web `POST /backend-api/conversation` endpoint enforces Sentinel/anti-bot attestation (which VibeHub strictly does **not** bypass), native in-app ChatGPT mode runs through the official `codex app-server` in an isolated `~/.codex/chatgpt-chats` workspace (reusing your existing subscription with zero 403 errors and no repo pollution).
- **Pure ChatGPT Web**: One-tap **"Pure ChatGPT Web"** and **"Continue in Web"** buttons are provided to open `https://chatgpt.com` directly in an in-app browser tab whenever you want pure ChatGPT Web quota & sidebar sync.

## Architecture

- `bridge/` — Node.js 24 dual-transport VibeHub Bridge (direct WS server + outbound deflated relay tunnel + Codex/T3/Antigravity/ChatGPT integration + hot SQLite backup)
- `relay/` — Zero-dependency Python 3.12 `asyncio` multi-host / multi-observer WebSocket relay (`permessage-deflate`, `TCP_NODELAY`) & metadata store
- `app/` — Flutter Android client (`VibeHub`)
- `tray/` — Windows system tray manager & self-healing watchdog
- `scripts/` — Deployment, APK build, E2E, and multi-observer group test scripts
- `docs/OPS_AND_ROLLBACK.md` — Firewall, Scheduled Task, systemd, and Nginx audit & rollback guide

## Quick Start

1. **Relay Server**: Deploy `relay/relay_server.py` behind HTTPS (Nginx/Caddy) with `ACCESS_TOKEN` and `BRIDGE_TOKEN`.
2. **Codex Host Bridge**: Copy `bridge/.env.example` to `bridge/.env`, set your token and `RELAY_URL`, then run `npm start` in `bridge/`.
3. **Android App**: Build with `flutter build apk --release` (passing `--dart-define=CODEX_DIRECT_URLS=...`, `CODEX_RELAY_URL=...`, `CODEX_TOKEN=...`) or configure endpoints directly in the in-app **Settings** page.
