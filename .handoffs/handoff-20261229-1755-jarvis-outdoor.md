# Handoff: VibeHub Jarvis 户外语音第二阶段

> **Written:** 2026-12-29 17:55:25 UTC+08:00 | **Source:** Codex
> **Staleness notice:** 下列状态以交接时为准。操作前复核分支、HEAD、工作树、设备、服务和测试结果。

## Goal
蓝牙耳机下用自然语言查询状态和操作 VibeHub。至少 200 个真实独立意图，手机介入 <10%，免手成功 >90%，一句完成 ≥90%，追问 ≤10%，每次有意义的首声 <2 秒，零误执行。
优先阿里云 NLS 和用户指定的内网模型、向量服务；外部 LLM 只在必要时少量使用，计分器暂设 ≤1%。

## Recommended Next Session Setup
- **Model tier:** High，适合跨 Dart、Kotlin、蓝牙路由和异步时序排错。日志初筛可用快速模型。
- 用中文沟通，长任务约每 30 秒汇报具体进展；失败及时报告。

## Current State & Verification
- 主仓 `P:\Capable\vibe-hub`，`main`，`d600c96` 已推送。先读 AGENTS.md、docs/JARVIS_OUTDOOR.md。
- 其他任务：`MM bridge/gemini.mjs`、` M bridge/index.mjs`、`M  bridge/test/gemini.test.mjs`、未跟踪 `tray/VibeHubTray.exe`。保留暂存状态，不要全量 add 或整体提交。
- 旧隔离工作树 `../vibe-hub-jarvis-ride` 基于 123138d，已过时，勿重新合入。功能已迁回新版主线。
- 2026-12-29 在构建机 app 目录：`flutter test --no-pub -r expanded` 371/371（含 212 个场景），`node --test tool/jarvis_field.test.mjs` 3/3。
- `dart analyze --format machine lib test tool` 筛选 ERROR/WARNING 无输出。以上为本轮最近一次结果，交接时未重跑。
- 指定 Android 手机已同签名覆盖安装私有测试版，包名 com.capable.vibe_hub，仍为 2.22.1+110，非公开发版。不要只凭版本号认定构建内容。
- 17:48:36 设备日志 JARVIS_BENCH：212 场景，255 轮，0 失败，P95 112 µs，最大 11824 µs。仅本地调度，转写、服务及页面动作有替身。
- 早期真实目录只读基线 1007 条：限定主机和模拟相对时间首位 906/989，无范围片段 768/989，完整标题 881/1007，模拟错字 864/989。非自然口述，也非新版验收。

## Progress
- [x] 骑行简报、按标题和序号打开会话、首页筛选、聊天滚动和面板、可见会话绑定、同名保护、取消和确认。
- [x] 接入统一 HarnessRegistry；区分 Gemini、本地 ChatGPT 与只读云历史；保留新版超时清理和日志串行写入。
- [x] 慢请求分段播报、TTS 复用、首声回调、同一套桌面和 AOT 回放、独立外场计分器。
- [ ] 真实蓝牙、NLS、网络、模型、声学首声、实际完成率及手机介入率均未验收。无可核验的外场 JSONL。
- [ ] 无范围片段召回仍弱；语音打开菜单不等于完成菜单内操作。检查页面动作实际效果及误触发。

## What Worked & Key Decisions
- 本机终端缺 Flutter/ADB；用 shared-lan-ssh 在原构建机操作同一共享项目。核对当前 Flutter、Android SDK、授权手机及签名。
- 用户要求同包覆盖。核对 APK 包名、证书与已装版本，再用 `adb -s <目标> install -r <APK>`，不卸载、不清数据。
- 本地临时构建辅助文件 `app/build/ride.ps1` 和 `app/build/jarvis.init.gradle` 可先检查；不受版本控制，clean 后可能消失。私有 APK 不得发布。
- `tool/jarvis_device.dart` 启动正常应用后按 BENCH_RUN 执行一次，换批次要换标识。正常发行用 lib/main.dart。
- 合句通常 500 ms，调度 750 ms 后尝试进度播报。speech-start 从调度到 TTS onStart，不含 ASR 和耳机传输。

## What Didn't Work
- 独立包安装返回 INSTALL_FAILED_USER_RESTRICTED；默认构建证书也不同。用原项目 CI 对应的签名与原包覆盖才成功。
- 自动选中的 SDK 缺 NDK；原项目 SDK 有 26.3。离线缺 AndroidX 时先用已有临时镜像配置补缓存。远程命令可能在 115 秒超时，重跑前查产物。
- GitHub GH007 拒绝私有邮箱；沿用项目公开 noreply 署名，不改全局隐私。最终提交以 d600c96 为准。

## Relevant Artifacts
- `app/lib/jarvis/{controls,dispatcher,session}.dart`、`app/lib/screens/{home_screen,chat_screen}.dart`：动作与状态；Android JarvisVoice.kt：播报。
- `app/tool/jarvis_scenarios.dart`、`app/test/jarvis_controls_test.dart`：回放和 Widget 测试。
- `docs/JARVIS_OUTDOOR.md`：外场分层、口径和数据格式。脚本校验字段，不能自行证明数据来源。

## Open Questions / Blockers
- 上次未确认蓝牙耳机路由。需用户连接耳机并配合真实口述；无线调试端点可能变化，禁止自行更换手机。

## Next Steps (Start Here)
1. 在主仓运行 `git status -sb` 和 `git log -5 --oneline`，核对上述资料及并行任务。用授权 ADB 确认设备、耳机输入输出、NLS 可用性。
2. 先静止试跑 10 个意图，记录说完、ASR 定稿、调度、TTS、耳机首声和最终证据。看屏只在静止时测；写操作只用沙箱。
3. 冻结未调参的 200 个真实意图，按文档分层，记录失败、放弃、确认和追问。从 app 运行 `node tool/jarvis_field.mjs build/field.jsonl`。
4. 优先修复无范围检索、风噪和重连长尾；固定目录与时钟做对照，补回归，再用独立盲测集验收。不要用回放替代外场数据。

## Suggested Skills
- `shared-lan-ssh`：构建机和真机连接。模型推理与检索切勿外发私有语料。
