# Codex Hub（Codex 聚合）项目记忆与工程规范

## 仓库与同步规范
- **项目定位**：Codex Hub（Codex 聚合）——支持任意扩缩主机组与观察组的跨端 Codex 聚合工作台。
- **GitHub 公仓**：`https://github.com/Kiruen/codex-hub`（分支 `main`）
- **提交与发版规则**：每次有代码或文档修改，完成后必须立即 `git commit` 并 `git push origin main`；每次发版按语义化版本递增（功能里程碑升 minor/major，小修复升 patch）并同步发布 GitHub Release（公仓 Release 产物严禁内置个人真实 IP/Token）。
- **安全边界**：严禁将 `.secrets.json`、`.local-config.json`、`bridge/.env`、`*.apk`、`*.log` 以及真实公网/内网 IP、真实主机名、SSH Profile ID 提交到公仓。

## 运维留痕规范
- 任何涉及防火墙规则、Windows 计划任务、Linux systemd 服务或 Nginx 配置的改动，必须同步记录在 [docs/OPS_AND_ROLLBACK.md](docs/OPS_AND_ROLLBACK.md) 中，并保留回滚命令与原配置备份。

## 核心架构约定
- **多主机持久连接池**：客户端同时维持多台主机的 Tailscale 直连 WebSocket，同时保持 HTTPS 中转作为降级与聚合通道。切换主机仅切换视图上下文，绝不断开已连通的机器。
- **桌面发送端管理**：每台 Windows 主机运行常驻 Bridge + 托盘管理程序（`tray/CodexBridgeTray.ps1`），提供本地暗黑管理面板（`http://127.0.0.1:17880/`）、开机自启动开关及 15 秒断线自动自愈守护。
- **双机同步发布约定**：每次涉及 Bridge 改动或发布时，除重启本机 `168` Bridge 外，**必须同步更新并重启 `126` 主机 Bridge**，确保两端协议与功能一致。
- **客户端体验标准**：1:1 复刻 ChatGPT Codex 暗黑界面；打开对话使用 `reverse: true` 精准落底；完整支持图片/文件收发与缩放预览、引述/注释折叠胶囊、交互式「问题」选择卡片、以及网页/本地文档/引用会话链接跳转。
