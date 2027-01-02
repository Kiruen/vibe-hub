# Handoff | VibeHub 会话资源预览与真机验收

> 写于 2026-12-31 16:21:24 +08:00，续接于 2026-12-31 17:33 +08:00 · Codex / handoff-pro
> 分支、工作树、设备、进程和测试结果均可能变化。接手前重新核验，历史实测单独标注。

## 当前目标
让手机从聊天正文和「会话详情 → 资源」打开主机产物，在资源列表直接看图片和视频缩略图，并精确跳回资源原文。上下文提醒复用 Handoff Pro 快捷命令。

## 推荐配置
中等推理档即可完成验收。若两个入口结果不一致，再提高推理档排查跨端协议。

## 当前状态与验证
- 仓库 C:/Projects/Capable/vibe-hub，main，HEAD 与 origin/main 均为 b558948。
- 工作树非空。App 已修改 codex_models、chat_screen、codex_client、thread_notes、notebook_menu、rich_markdown 和对应测试。
- Bridge 已修改 activity_usage、desktop_launcher、index、notes_store、t3_store。index.mjs 仍有本次提交之外的改动。
- 未跟踪项包括 .handoffs/、composer_placeholders.dart 及测试、t3_scheduled_tasks.test.mjs、tray/VibeHubTray.exe。保留现场，按差异分开处理。
- 本次重跑 node --test bridge/test/file_preview.test.mjs bridge/test/session_artifacts.test.mjs，7/7 通过。Flutter 在隔离检出上运行资源、Markdown 和主界面测试，22/22 通过。
- 本机 /health 的 ok 和 relayConnected 均为 true。目标脚本及同目录 PNG 通过真实 HTTP Range 请求，均返回 206 且字节与磁盘一致。
- app/pubspec.yaml 为 2.22.34+143，手机已安装版本为 2.22.34+143（`adb shell dumpsys package` 已核验）。隔离构建目录为 C:/Projects/Capable/_build_temp/vibe-resource-22233。

## 进展
- [x] b558948 点击已发送或草稿引用会定位并闪烁。长按查看全文或编辑草稿。按引用文字查找最近的前文，最多向前翻 5 页。引用、资源和主界面测试 14 项通过，临时聊天页点击测试通过。手机锁屏，真机点击待验。
- [x] ace2573 会话详情分为概览、工作区、资源。资源支持搜索、分类多选、去重、回到出处。
- [x] c0df969 显示精确时间，统一 Windows 路径，过滤误识别的代码表达式。
- [x] ccd21c3 补足 Antigravity 会话 scratch 产物和 T3 附件的只读预览授权。
- [x] 80dde73、77175e6 在资源列表显示图片和视频首帧；定位到匹配地址的 Markdown 链接、附件或带路径的原文，并在约 2.8 秒后清除闪烁高亮。聊天提醒和上下文详情复用 `QuickCommandsStore.defaultHandoffProContent`。
- [x] 上轮本机和第二台 Windows 主机均已更新重启并通过健康检查，中继已连接。第二台当前状态 (unverified)。
- [x] 上轮本机真实接口验证，目标目录 20 个文件全部通过 file.read，目标脚本为 11124 字节，分片返回 48 字节，图片读取成功，HTTP Range 返回 206 且前 32 字节与磁盘一致。
- [ ] 手机端点击与第二台主机真实样本验收。上轮第二台没有同类 scratch 样本。

## 关键决策与踩坑
- 仅修正 /C:/、反斜杠和 file URI 仍会遇到「无权访问该文件路径」或 HTTP 403，原因是 scratch 位于项目工作区之外。
- 保留原工作区规则，另按固定目录结构、文件类型和真实路径校验普通文件。拒绝敏感名称、隐藏项、链接等，不扩大写权限。
- 新规则按主机目录匹配，未绑定当前会话 ID。不要把整个用户目录或 provider 配置目录加入白名单。
- PowerShell 的 [int]($img.Width * 0.22) 曾被当作 Markdown 链接。调整解析时同时回归 Height 和真实链接。
- 优先按链接目标辨认同名链接，普通工具输出按实际渲染的文本位置定位。Android 视频使用静态帧；纯中继使用有限大小的文件读取。

## 关键位置
- bridge/session_artifacts.mjs:13 — 新增只读范围判断，测试在 bridge/test/session_artifacts.test.mjs。
- bridge/index.mjs:2309、3544、4026、4032、5360 — 预览授权、媒体、整文件、分片、HTTP 入口。
- bridge/file_preview.mjs — 路径规范化、内容分类和 Range。
- app/lib/widgets/thread_resource_tab.dart:222 — 资源列表与筛选。
- app/lib/widgets/resource_source_flash.dart、app/lib/widgets/thread_resource_thumbnail.dart — 原文定位与缩略图。
- app/lib/widgets/file_preview_sheet.dart:202 — 未授权提示与重试。
- AGENTS.md — 项目约定。以上行号对应当前工作树。

## Next Steps
1. 在项目根目录执行 git status -sb、git log -5 --oneline、adb devices -l。核对 APK 和手机安装的版本号。
2. 在手机上打开原主机的 Colab&ComfyUI，分别从正文和资源页点 run_person2_16s.py。确认显示代码正文，再测图片缩略图、视频首帧及拖动、复制路径、同一链接重复定位后自动消除高亮。
3. 若仍失败，记录脱敏路径形态、主机、入口、接口与错误码，区分文件不存在、授权、媒体读取及渲染问题。避免把令牌和文件内容写进日志。
4. 第二台有样本后重复验证。回归测试应保持通过，敏感路径仍拒绝。没有新故障时无需重复部署。

## 建议技能
- shared-lan-ssh 用于第二台主机的状态核验。
- handoff-pro 用于后续更新本交接。
