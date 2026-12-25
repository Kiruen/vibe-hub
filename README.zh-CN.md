# VibeHub（多引擎 AI 编程聚合工作台）

[English](README.md) | **简体中文**

面向多台主机与多观察端的 **AI 编程聚合工作台**，统一接入 **Codex、T3 Code、Antigravity 与 ChatGPT**：支持 **局域网 / Tailscale 智能 RTT 选路直连 + 压缩 HTTPS 中转无缝切换**、**0ms 会话秒开缓存**、**对话笔记本与首页草稿/笔记徽标**、**各端 SQLite 热快照一键备份与跨设备恢复**，以及独立元数据同步（别名、备注、标签、置顶、未读、本地隐藏）。

## 核心特性

- **多主机持久连接池**：同时保持多台 Codex 主机的 Tailscale 直连长连接与 HTTPS 中转兜底通道，切换主机 0ms 秒切且绝不断线。
- **弹性观察组（Multi-Observer Group）**：任意数量的观察端可随时加入/退出同一组主机，并发订阅同一条会话互不干扰，备注/标签/置顶/未读状态在观察组内实时广播同步。
- **同名项目精准分项**：所有项目按 `hostId::projectId` 独立索引，在侧边抽屉与「按项目」视图中通过专属机器色标清晰区分。
- **独立元数据与云端备份**：长按任意对话或项目可独立置顶、标为未读/已读、自定义别名、写备注、打 `#标签` 或本地隐藏；独立设置页支持一键备份到云端、云端恢复及 JSON 导出/导入。
- **超越原版的移动聊天体验**：
  - 打开对话 `reverse: true` 0ms 精准落底
  - 多形式发送（相册多图、拍照、任意文件）与图片全屏双指缩放预览
  - 引述/注释折叠胶囊、交互式「问题」选择卡片、网页/本地文档内嵌阅读器/`thread://` 会话跳转
  - 简洁相对时间 ↔ 精确年月日时分秒一键切换，内置「演示模式」方便真机宣传截屏
- **Windows 发送端托盘与自愈**：每台主机自带暗黑本地管理面板（`http://127.0.0.1:17880/`）、系统托盘图标、开机自启动开关与 15 秒断线自动拉起自愈守护。

## 关于 ChatGPT 集成说明

- **云端 ChatGPT 历史阅读与 `@` 跨端引用**：Codex Hub 通过主机本地已登录的 `~/.codex/auth.json` OAuth 会话读取云端 ChatGPT 对话列表与历史内容，支持在 App 内原生阅读，并可随时通过 `@` 引用到任意主机的 Codex 编程对话中。
- **原生 ChatGPT 聊天模式（`~/.codex/chatgpt-chats`）**：由于 OpenAI 网页版发消息接口（`POST /backend-api/conversation`）存在 Sentinel 反机器人风控校验（本项目严格遵守规范，**不做任何风控绕过**），App 内原生 ChatGPT 聊天模式通过官方 `codex app-server` 在独立干净的 `~/.codex/chatgpt-chats` 工作区运行——零 403、不花额外 API 费用、不污染任何代码仓库，且完整支持流式输出、附件、语音、模型滑动条与 `@` 引用。
- **纯 ChatGPT 网页直达**：主页 ChatGPT 视图与云端历史阅读器均提供一键**「纯 ChatGPT 网页」** / **「网页继续」**入口（应用内浏览器标签页直达 `https://chatgpt.com`），需要走纯 ChatGPT 网页额度并同步网页侧边栏历史时可一键切换。

## 目录结构

- `bridge/`：Node.js 24 双通道 VibeHub Bridge（本地直连 WS + 压缩中转隧道 + Codex/T3/Antigravity/ChatGPT 接入 + 热快照备份）
- `relay/`：零依赖 Python 3.12 `asyncio` 多主机/多观察端中转（`permessage-deflate`、`TCP_NODELAY`）与独立元数据存储服务
- `app/`：Flutter Android 客户端（VibeHub）
- `tray/`：Windows 系统托盘管理与自愈守护脚本
- `scripts/`：一键部署、APK 构建与全链路/多观察端并发压测脚本
- `docs/OPS_AND_ROLLBACK.md`：防火墙、计划任务、systemd 与 Nginx 运维留痕及一键回滚手册
