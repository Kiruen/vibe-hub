# Handoff: Jarvis 稀疏对话、原声与户外验收

> **Written:** 2026-12-29 22:32 UTC+08:00 | **Source:** Codex / T3 Code
> **时效提醒：** 分支、工作区、手机安装包、服务和测试均可能变化。先实时核验，不要把历史测量当成当前结果。

## Goal
用户反馈隔一段时间再说一句时几乎不可用。下一轮并行考虑两类失效：收音/转写缺字，以及转写正确但 AI 未理解目标。要求短、自然、有用的口语答复。
至少 200 个不同户外场景；一句话成功率 ≥90%，骑行语音操作 >90%，看手机 <10%，追问 ≤10%，首响 <2 秒。优先阿里云 NLS 和用户指定的自有模型服务。不要以测试数替代体验指标。

## Recommended Next Session Setup
- **模型：** 高推理强模型。涉及 Android 音频路由、Flutter 异步竞态、跨轮语义消歧和真机证据关联。

## Current State & Verification
- 仓库：工作区下 `vibe-hub`；`main` HEAD `375c488`，已推送 origin/main。另有并行开发，避免覆盖其修改。
- 交接前 `git status --short --branch` 仅未跟踪 `.handoffs/`、`tray/VibeHubTray.exe`；已查最近 5 条提交。交接文档保留本地，不入公仓。
- 上轮在构建机的 `app/` 跑 `flutter test --no-pub -r expanded --dart-define=NLS_REPLAY=true --dart-define=NLS_UI_REPLAY=true`：778 项通过。需本机回放数据。本次交接未重跑。
- `dart analyze --format machine lib test tool` 筛选无 ERROR/WARNING；私测 Android 构建成功。无公开发版。
- 108：22:19:30 同签名覆盖安装 2.22.13+122，APK SHA-256 与构建物一致。多包同版本号，必须对安装时间和哈希。新版实际对话体验 (unverified)。

## Progress
- [x] `34b1749`：松手保留尾帧并等待 NLS 流完成；原声、额度、项目计数与追问；修复部分无回复与反复播报。
- [x] `375c488`：授权后开麦和联网并行，缓存至多 8 秒，松手留 160 ms、建连再等至多 1200 ms；中途断线不切换引擎拼接。全零不派发。长按走语音入口，额度慢主机限时，项目可见范围匹配。
- [x] 已有离线 lpinyin、界面回调和非文字内容折叠。新增 UI 是否自动可发现仍须逐项验证。
- [ ] 验证更新后的真实短句、隔分钟追问、连续监听、蓝牙冷启动、噪声和真实语义目标。未证明户外达标。

## What Worked & Key Decisions
- 22:15 诊断包端内扫描得 45 个 WAV 文件，不等于 45 条有效人声。只看波形统计和日志，未听原声。
- 21:55 至 21:56 的 6 次长按：2 段 300 ms 全零，2 段 3300 ms 有信号但项目检索失败，2 次系统识别无 PCM。不能由全零断定硬件原因。22:19 更新后未再看到启动清单，旧文件留存 (unverified)。
- 早先 12 条合成语音经真实 NLS：650 ms 时中间稿仍缺字，主动收尾后完整定稿。不能据此归因每次真人吞字。209 条加噪回放首次 193 条成功，恢复后 207 条；200 组新增测试只是延迟与帧数组合。
- 端内原声开关：Jarvis 波形入口。私测参数 `JARVIS_PRIVATE_CLIPS=true` 只初始化未选择过的用户；最多 100 段，不自动上传。长按与连续监听留存边界不同，系统识别无 PCM。勿主动开麦、导出或提交私人语音。

## What Didn't Work
- 正式签名包 `run-as` 报 package not debuggable。用应用自己的原声记录及私测统计，不绕过权限。启动日志为空不等于录音被删。
- 短句等联网后才录音会丢开头；只改拼音、补词或换 LLM 救不了零采样。进度提示不能当有效答案。
- 构建机 Git 凭据存储曾报 wincredman 错误，当前工作站推送成功。无线调试端口会变，勿复用旧地址或切到其他设备。

## Relevant Artifacts
- `docs/JARVIS_OUTDOOR.md:1`：各轮分母、测量边界、复测命令。旧交接 `.handoffs/handoff-20261229-1755-jarvis-outdoor.md` 仅供历史参考。
- `app/lib/jarvis/session.dart`：listen、finishPushToTalk、event、ask、_auditClips；`nls.dart`：finish；`recordings.dart`：keepPress、diagnostics。
- `app/android/app/src/main/kotlin/com/capable/vibe_hub/`：JarvisPcm.kt、JarvisVoice.kt、JarvisAudioRoute.kt、VibeFloatingBallOverlay.kt。
- `app/lib/jarvis/dispatcher.dart`、`live_queries.dart`、`attention.dart`、`utterance.dart`、`search.dart`：路由、追问门控、拼接和召回。
- `app/test/jarvis_voice_test.dart`、`jarvis_live_regression_test.dart`、`jarvis_recordings_test.dart`；`app/tool/jarvis_bridge.mjs`：只读日志入口。
- 构建机隔离副本 `app/build/jarvis-candidate/app/` 内 `build/ride.ps1` 与 `build/jarvis-update.apk` 是本地私测产物。构建前同步最新源码，勿打印私有参数。

## Next Steps (Start Here)
1. 读 AGENTS.md；核验 git status、git log、108 身份、包时间、SHA-256、录音活动。设备使用中不覆盖、不重启。
2. 用 bridge 工具的 urls/connect 调 `jarvis.journal.read`，每端 limit 200，按 id 去重、at 排序，只看安装后数据。关联 pcm、ptt-*、recognized、request、result、speech-start；无日志先查 journal 出队和连接，不猜测用户没测试。
3. 在用户实际说话后核验端内录音和转写。对照耳机/内置麦、冷启动/热启动、长按/免唤醒，记录按下、首 PCM、首非零、路由就绪、ASR 定稿、首响和有效答复。检查松手早于 start 完成、重按、断网、空帧和迟到回调。
4. 理解端用真实目录及可见会话构造候选，支持短句、省略主语、隔分钟补充、改口、同名跨主机。用自有模型对受限候选消歧，明确上下文失效边界；写操作和确认不得模糊修正。优先复测项目进度、额度、活跃会话和界面操作。
5. 独立统计无声、漏字、错目标、漏答、追问、误执行、首响与最终答案延迟，保留首次失败。回归通过后仍须真机实测并说明未覆盖项。

## Suggested Skills
- `shared-lan-ssh`：定位已授权的 108 和构建机，优先直接 ADB。不要在交接中保存地址、设备标识、凭据或私密日志。
