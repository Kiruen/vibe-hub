# Codex Hub 运维留痕与回滚手册

本文档记录 `Codex Hub` 在 Windows 发送端主机与 Linux 中转服务器上所做的防火墙、计划任务、systemd 与 Nginx 变更，以及对应的一键回滚命令（实际节点 IP 与主机名存放在本地 `.gitignore` 的 `.local-config.json` 中）。

## 1. 远程 Windows 主机（Host-A）

- **部署目录**：`C:\CodexMobileBridge`
- **Windows 防火墙规则**：
  - 名称：`CodexMobileBridge`
  - 方向：Inbound，协议：TCP，端口：`17880`，动作：Allow
- **Windows 计划任务**：
  - `CodexMobileBridge`：开机登录自启 Node.js Bridge（失败自动重启）
  - `CodexMobileTray`：开机登录自启托盘图标与 15s 自愈守护
- **一键回滚**：
  ```powershell
  Stop-ScheduledTask -TaskName 'CodexMobileBridge','CodexMobileTray' -EA SilentlyContinue
  Unregister-ScheduledTask -TaskName 'CodexMobileBridge','CodexMobileTray' -Confirm:$false -EA SilentlyContinue
  Remove-NetFirewallRule -DisplayName 'CodexMobileBridge' -EA SilentlyContinue
  ```

## 2. 本地 Windows 主机（Host-B）

- **部署目录**：`<repo>\bridge`
- **Windows 防火墙规则**：
  - 名称：`CodexMobileBridgeLocal`
  - 方向：Inbound，协议：TCP，端口：`17880`，动作：Allow
- **Windows 计划任务**：
  - `CodexMobileBridgeLocal`：开机登录自启本机 Node.js Bridge
  - `CodexMobileTrayLocal`：开机登录自启本机托盘图标与自愈守护
- **一键回滚**：
  ```powershell
  Stop-ScheduledTask -TaskName 'CodexMobileBridgeLocal','CodexMobileTrayLocal' -EA SilentlyContinue
  Unregister-ScheduledTask -TaskName 'CodexMobileBridgeLocal','CodexMobileTrayLocal' -Confirm:$false -EA SilentlyContinue
  Remove-NetFirewallRule -DisplayName 'CodexMobileBridgeLocal' -EA SilentlyContinue
  ```

## 3. Linux 中转服务器（Relay）

- **部署目录**：`/opt/codex-mobile-relay`
- **systemd 服务**：`/etc/systemd/system/codex-mobile-relay.service`（监听 `127.0.0.1:17881`）
- **Nginx 反代变更**：
  - 新增 `location ^~ /codex-relay/` 反代至 `http://127.0.0.1:17881/`
  - 原配置备份：`/etc/nginx/conf.d/capable-https.conf.bak.codex-mobile`
- **一键回滚**：
  ```bash
  systemctl disable --now codex-mobile-relay
  rm -f /etc/systemd/system/codex-mobile-relay.service
  systemctl daemon-reload
  cp /etc/nginx/conf.d/capable-https.conf.bak.codex-mobile /etc/nginx/conf.d/capable-https.conf
  nginx -t && systemctl reload nginx
  ```

## 4. VibeHub 2.4.3 发布与诊断

- 手机私有安装包使用 `scripts/build_apk.ps1`。脚本先检查 Flutter 退出码，再核验编译后的连接配置，成功后更新仓库根目录的 `vibe-hub-release.apk`。
- 公共 Release 使用 `scripts/build_release.ps1 -AndroidOnly`。从 pubspec.yaml 读取版本，并校验 APK 不含本地私有连接参数。
- 独立部署的 Bridge 在程序目录寻找已授权下载的 APK。仓库内运行的 Bridge 同时支持仓库根目录的 APK。
- 每台主机的 Codex 数据目录内新增 `vibe-hub-diagnostics.jsonl`，2 MiB 后轮转，保留三份备份。记录消息 ID、会话 ID、送达结果、耗时、控制权交接和连接状态。内容、图片数据和令牌均不进入该诊断文件。
- 健康接口返回 `bridgeActiveTurns` 和 `busySends`。部署前确认两项均为 0，有运行中的 Bridge 任务时等待完成再更新。
- 更新 Bridge 时备份旧模块，复制本次修改的运行文件并重启原计划任务。回滚时将备份模块复制回原部署目录，重启同一任务并验证 `/health`。配置文件继续由私有本地文件管理。

## 5. Jarvis 2.6.0

- Bridge 新增 `jarvis_nls.mjs`、`semantic_index.mjs`，更新 `index.mjs`、`recall.mjs`。将四个模块部署到现有 Bridge 目录。更新前确认健康接口无在途发送和 Bridge 任务，备份原 index 与 recall，再重启原计划任务。回滚复制备份的两个模块后重启。
- 模型配置、NLS 凭据与向量 SQLite 均保存在本机 Codex 数据目录中。公共安装包没有这些配置。
- 为避免索引占用推理测试资源，创建 `jarvis-index.pause` 文件暂停后续批次。恢复时删除此文件并调用 `history.index`，已缓存向量继续使用。
- Android 前台麦克风服务由用户进入 Jarvis 启动。悬浮窗为可选权限，可在应用内关闭，通知栏或浮窗可停止语音。

## 6. Jarvis 2.7.0

- 部署更新的 `index.mjs`、`recall.mjs`、`semantic_index.mjs`，备份原模块并按第 4 节检查健康状态后重启。回滚时恢复三份原模块并重启同一计划任务。
- 向量索引缓存兼容旧版，默认扩大为 48 条每批，异常时自动缩小批量并重试。索引在 Bridge 中持续运行，手机退出后仍能构建。
- 评测脚本 `app/tool/jarvis_benchmark.mjs` 记录实际模型选择、语义召回以及原文位置命中统计。

## 7. 桌面会话实时插话（Windows，可选）

- Bridge 部署新增 `desktop_owner.mjs` 和更新后的 `index.mjs`，按第 4 节进行备份、健康检查和重启。
- 桌面启动实测发现组织设置读取出现协议错误，已撤销两台主机的 CLI 路径覆盖，并暂停 `-Enable`。待兼容正式桌面启动协议后再启用。
- 桌面运行中的回合由适配器记录在 Codex 数据目录的本机端点文件内，Bridge 优先向当前回合提交补充指令。普通会话仍可发送，端点不可用时沿用原有投递逻辑。
- 若桌面启动异常，在同一用户下运行 `powershell -ExecutionPolicy Bypass -File scripts/install_desktop_steering.ps1 -Disable` 并重新启动 Codex 应用，恢复原 CLI 路径设置。

## 分支目标与队列续发（2.11.0）

- 目标主机的 Bridge 需一并更新 `index.mjs`、`delivery.mjs`、`desktop_owner.mjs` 和新增的 `branches.mjs`。保留原配置和启动方式，按第 4 节检查空闲状态并备份，再重启原任务。回滚时恢复原模块并重启同一任务，新增模块可留在目录中。无需启用桌面适配器。
- 跨机分支只传递用户和助手的文字。导入记录通过 `thread/inject_items` 写入目标会话，并存入目标 Bridge 的会话历史显示缓存。手机等待续发仅在当前聊天页处于前台时生效；取消等待不会删除原排队消息。

## 8. Antigravity 后台任务超时

- Bridge 部署更新 `index.mjs` 与 `providers/antigravity.mjs`，备份原文件后重启原计划任务。回滚时恢复两个文件并重启。
- 普通静默超时为 180 秒。运行中的命令或 CLI 明确报告等待后台任务时，静默上限延长到 30 分钟，界面显示等待状态。中断或超时后保留已输出内容，避免重新执行可能已产生副作用的命令。
- `/health` 新增 `antigravityActiveTurns`，更新前与 `bridgeActiveTurns`、`busySends` 一起确认无在途工作。

## 9. Windows Codex 运行时自动恢复

- Bridge 自动选择同一目录内同时包含 `codex.exe`、`codex-code-mode-host.exe` 和 `codex-command-runner.exe` 的桌面缓存。握手失败时尝试其他候选。显式设置的 `CODEX_BIN` 仍优先使用。
- 空闲后的下一次请求会检查运行时是否更新。进行中的回合和在途请求会延后切换。消息送达后发生连接中断时，遵循原有送达状态检查流程。
- 按第 4 节备份并更新 `rpc.mjs` 和 `presentation.mjs`，重启现有 Bridge 计划任务。回滚时复制备份模块回原目录并重启同一个任务。
- 健康接口可用后，用手机直连协议分别验证实际命令和联网搜索。桌面内置浏览器依赖桌面客户端提供的宿主连接，应单独验证。

## 10. 从手机继续 Codex 队列

- 手机点「继续队列」时，Bridge 用服务端已有的排队 ID 启动队首消息。中断后暂停的队列需要显式继续。桌面仍持有写入权时，手机会提示桌面继续，原消息留在队列中。
- 按第 4 节备份和更新 `index.mjs`、`delivery.mjs` 后重启原 Bridge 任务，手机使用 2.10.2 或更新版本。回滚时恢复备份模块并重启同一个任务。
- 验收时在测试会话中断正在执行的轮次，确认排队消息跨断开保留，再从手机继续。检查原消息 ID 只出现在一个已接受的轮次中，且已从队列移除。
- Windows 桌面验证使用一次性交互计划任务，每次检查后已注销。若检查被中途终止，可用 `Unregister-ScheduledTask -TaskName '<当次检查任务名>' -Confirm:$false` 清理该任务。
- 2.10.3 起，手机在显示「运行中」时仍可请求继续队首。Bridge 按实际执行和占用状态回执，并在会话快照中提供已记录的回合开始时间。滚动升级或回滚时沿用本节的模块备份流程。

## 11. Windows 托盘健康检查与恢复

- 托盘每 8 秒探测本机健康接口。进程退出时自动拉起。同一进程连续 4 次失败且启动满 30 秒后，守护程序复查健康状态和进程身份，仍无响应时重启。查看 Bridge 目录的 `watchdog.log` 可核对失败次数、旧 PID 和新 PID。
- 远程更新前备份原托盘程序。通过一次性的 `VibeHub-Tray-Refresh-<GUID>` 交互计划任务在已登录桌面启动托盘，启动后立即注销临时任务。原登录启动项和常驻计划任务配置沿用原值。若部署中断，用 `Unregister-ScheduledTask -TaskName '<当次临时任务名>' -Confirm:$false` 清理。
- 回滚时先确认服务空闲，在托盘选择「退出并停止 Bridge」，用 `Copy-Item -LiteralPath '<升级前的托盘备份>' -Destination '<原托盘程序路径>' -Force` 恢复程序，按原登录启动项的参数启动。核对健康接口、父子进程和中转连接。
