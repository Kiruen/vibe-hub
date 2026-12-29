import { execFile, spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';

const FALLBACK_MODELS = [
  { slug: 'gemini-4-neon', name: 'Gemini 4 Neon', efforts: ['low', 'medium', 'high', 'xhigh'] },
  { slug: 'gemini-4-carbon', name: 'Gemini 4 Carbon', efforts: ['low', 'medium', 'high', 'xhigh'] },
  { slug: 'gemini-4-hydrogen', name: 'Gemini 4 Hydrogen', efforts: ['low', 'medium', 'high'] },
  { slug: 'claude-opus-5.5', name: 'Claude Opus 5.5', efforts: ['low', 'medium', 'high', 'xhigh'] },
  { slug: 'claude-sonnet-5.5', name: 'Claude Sonnet 5.5', efforts: ['low', 'medium', 'high'] },
];

export function isTransientAgyError(msg) {
  const s = String(msg || '');
  if (!s) return false;
  if (/please sign in|authentication required|尚未登录/i.test(s)) return false;
  return /econnreset|etimedout|econnrefused|socket hang up|network|timed out|timeout|429|502|503|504|rate limit|temporarily unavailable|overloaded/i.test(s);
}

export function normalizeAgyModelAndEffort(model, effort) {
  let m = String(model || '').trim();
  let e = String(effort || '').trim();
  const suffixMatch = m.match(/^(.*)-(low|medium|high|xhigh|max)$/i);
  if (suffixMatch) {
    if (e) {
      // Explicit effort requested: strip embedded suffix so --model and --effort never conflict
      m = suffixMatch[1];
    } else {
      // No explicit effort: keep embedded suffix and omit --effort
      e = '';
    }
  }
  return { model: m, effort: e };
}

export function extractStreamJsonText(ev) {
  if (!ev || typeof ev !== 'object') return { text: '', replace: false };
  // 0. Antigravity CLI native stream-json schema:
  //    {"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"..."}}
  //    {"event":"result","result":{"status":"SUCCESS","response":"..."}}
  if (ev.event === 'step_update' && ev.step_update) {
    if (
      ev.step_update.step_type === 'agent_response' &&
      typeof ev.step_update.text_delta === 'string' &&
      ev.step_update.text_delta
    ) {
      return { text: ev.step_update.text_delta, replace: false };
    }
    return { text: '', replace: false };
  }
  if (ev.event === 'result' && ev.result && typeof ev.result === 'object') {
    if (typeof ev.result.response === 'string' && ev.result.response) {
      return { text: ev.result.response, replace: true };
    }
    return { text: '', replace: false };
  }
  // 1. Streaming delta (generic stream-json)
  const streamDelta =
    ev.event?.delta?.text ??
    (typeof ev.delta === 'object' ? ev.delta?.text : ev.delta);
  if (typeof streamDelta === 'string' && streamDelta) {
    return { text: streamDelta, replace: false };
  }
  // 2. Full assistant message with content blocks: { type: 'assistant', message: { content: [{ type: 'text', text }] } }
  const msgContent = ev.message?.content;
  if (Array.isArray(msgContent)) {
    const joined = msgContent
      .filter((b) => b && (b.type === 'text' || typeof b.text === 'string'))
      .map((b) => String(b.text || ''))
      .join('');
    if (joined) return { text: joined, replace: true };
  }
  // 3. Direct content array on event
  if (Array.isArray(ev.content)) {
    const joined = ev.content
      .filter((b) => b && (b.type === 'text' || typeof b.text === 'string'))
      .map((b) => String(b.text || ''))
      .join('');
    if (joined) return { text: joined, replace: true };
  }
  // 4. Direct text / content / result strings
  if (typeof ev.text === 'string' && ev.text) {
    return { text: ev.text, replace: false };
  }
  if (typeof ev.content === 'string' && ev.content) {
    return { text: ev.content, replace: false };
  }
  if (typeof ev.result === 'string' && ev.result) {
    return { text: ev.result, replace: true };
  }
  return { text: '', replace: false };
}

function defaultKillProcessTree(child) {
  if (!child || child.killed) return;
  if (process.platform === 'win32' && child.pid) {
    try {
      const killer = spawn('taskkill', ['/T', '/F', '/PID', String(child.pid)], {
        windowsHide: true,
        stdio: 'ignore',
      });
      killer.on('error', () => {
        try { child.kill(); } catch {}
      });
      killer.unref?.();
      return;
    } catch {}
  }
  try { child.kill(); } catch {}
}

export function createAntigravityProvider({
  spawnProcess = spawn,
  killProcess = null,
  idleMs = 180_000,
  backgroundIdleMs = 10 * 60_000,
  skipPermissions = process.env.VIBEHUB_AGY_SKIP_PERMISSIONS !== '0',
  directPort = Number(process.env.DIRECT_PORT || 17880),
} = {}) {
  const terminateChild =
    typeof killProcess === 'function'
      ? killProcess
      : (spawnProcess === spawn ? defaultKillProcessTree : (child) => { try { child.kill(); } catch {} });
  let cachedModels = null;
  let cachedAt = 0;
  let cachedLoggedIn = false;
  let cachedUsage = null;
  let cachedUsageAt = 0;
  const activeProcs = new Map(); // threadId -> ChildProcess
  const threadConvMap = new Map(); // threadId -> agy conversationId

  function findBinaryOnPath(name) {
    const pathEnv = process.env.PATH || process.env.Path || '';
    const exts = process.platform === 'win32' ? ['.exe', '.cmd', '.bat', ''] : [''];
    for (const dir of pathEnv.split(delimiter)) {
      if (!dir) continue;
      for (const ext of exts) {
        const candidate = join(dir, `${name}${ext}`);
        if (existsSync(candidate)) return candidate;
      }
    }
    return '';
  }

  function findBinary() {
    const candidates = [
      process.env.AGY_BIN,
      join(homedir(), 'AppData', 'Local', 'agy', 'bin', 'agy.exe'),
    ].filter(Boolean);
    for (const c of candidates) {
      if (existsSync(c)) return c;
    }
    return findBinaryOnPath('agy');
  }

  function isAvailable() {
    return Boolean(findBinary());
  }

  async function listModels(force = false) {
    const ttl = cachedLoggedIn ? 600_000 : 60_000;
    if (!force && cachedModels && Date.now() - cachedAt < ttl) {
      return {
        available: isAvailable(),
        loggedIn: cachedLoggedIn,
        models: cachedModels,
      };
    }
    const bin = findBinary();
    if (!bin) {
      cachedModels = FALLBACK_MODELS;
      cachedLoggedIn = false;
      cachedAt = Date.now();
      return { available: false, loggedIn: false, models: cachedModels };
    }

    const parsed = await new Promise((resolve) => {
      execFile(bin, ['models'], { timeout: 10_000, windowsHide: true }, (err, stdout, stderr) => {
        const out = `${stdout || ''}\n${stderr || ''}`;
        if (err || /please sign in|authentication required/i.test(out)) {
          resolve({ loggedIn: false, models: FALLBACK_MODELS });
          return;
        }
        const rawModels = [];
        for (const rawLine of String(stdout || '').split(/\r?\n/)) {
          const line = rawLine.trim();
          if (!line || /^fetching/i.test(line) || /^available/i.test(line) || /^-+$/.test(line)) {
            continue;
          }
          // Parse lines like: "gemini-4-neon   Gemini 4 Neon" or "* gemini-4-neon (default)"
          const clean = line.replace(/^[*•\-\s]+/, '').trim();
          const m = clean.match(/^([a-zA-Z0-9._:/-]+)(?:\s+(.*))?$/);
          if (!m) continue;
          const slug = m[1];
          const display = (m[2] || slug).replace(/\(default\)/i, '').trim() || slug;
          const suffixMatch = slug.match(/^(.*)-(low|medium|high|xhigh|max)$/i);
          rawModels.push({
            slug,
            name: display,
            ...(suffixMatch
              ? { baseSlug: suffixMatch[1], embeddedEffort: suffixMatch[2].toLowerCase() }
              : {}),
          });
        }
        const effortOrder = ['low', 'medium', 'high', 'xhigh', 'max'];
        const siblingEfforts = new Map();
        for (const item of rawModels) {
          if (!item.baseSlug || !item.embeddedEffort) continue;
          if (!siblingEfforts.has(item.baseSlug)) siblingEfforts.set(item.baseSlug, new Set());
          siblingEfforts.get(item.baseSlug).add(item.embeddedEffort);
        }
        const models = rawModels.map((item) => {
          if (item.baseSlug) {
            const avail = siblingEfforts.get(item.baseSlug);
            return {
              ...item,
              efforts: effortOrder.filter((e) => avail?.has(e)),
            };
          }
          return {
            ...item,
            efforts: [],
          };
        });
        resolve({
          loggedIn: true,
          models: models.length ? models : FALLBACK_MODELS,
        });
      });
    });

    cachedModels = parsed.models;
    cachedLoggedIn = parsed.loggedIn;
    cachedAt = Date.now();
    return {
      available: true,
      loggedIn: cachedLoggedIn,
      models: cachedModels,
    };
  }

  async function sendTurn(opts) {
    const maxAttempts = 2;
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await sendTurnOnce(opts);
      } catch (err) {
        const msg = err?.message || String(err || '');
        if (attempt < maxAttempts && err.retrySafe && isTransientAgyError(msg)) {
          opts.onThinkingDelta?.(
            `\n[自愈重试 ${attempt}/${maxAttempts - 1}] 检测到临时波动（${msg.slice(0, 80)}），2.5 秒后自动重试...\n`,
            `[自愈重试 ${attempt}/${maxAttempts - 1}] 检测到临时波动，正在自动重试...`,
          );
          await new Promise((r) => setTimeout(r, 2500));
          continue;
        }
        throw err;
      }
    }
  }

  async function sendTurnOnce({
    threadId,
    cwd,
    model,
    effort,
    text,
    handoffContext,
    onThinkingDelta,
    onToolStep,
    onDelta,
    onComplete,
  }) {
    const bin = findBinary();
    if (!bin) {
      throw new Error('当前主机未安装 Antigravity CLI (agy)');
    }

    const promptText = handoffContext
      ? `${handoffContext}\n\n[Current User Message]:\n${text}`
      : text;

    const args = ['--output-format', 'stream-json'];
    if (skipPermissions) args.push('--dangerously-skip-permissions');
    const norm = normalizeAgyModelAndEffort(model, effort);
    if (norm.model) args.push('--model', norm.model);
    if (norm.effort) args.push('--effort', norm.effort);
    const prevConvId = threadConvMap.get(threadId);
    if (prevConvId) args.push('--conversation', prevConvId);
    args.push('-p', promptText);

    return new Promise((resolve, reject) => {
      if (activeProcs.has(threadId)) {
        reject(new Error('Antigravity 正在执行该会话，请等待当前任务完成'));
        return;
      }
      const child = spawnProcess(bin, args, {
        cwd: cwd && existsSync(cwd) ? cwd : homedir(),
        windowsHide: true,
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      const operation = { child, stopReason: '' };
      activeProcs.set(threadId, operation);

      let buf = '';
      let stderrText = '';
      let fullReply = '';
      let fullThinking = '';
      let stepSeq = 0;
      let settled = false;
      let waitingForBackground = false;
      const runningCommands = new Set();

      // Background commands may be silent for several minutes (e.g. Gradle builds).
      let idleTimer = null;
      const resetIdleTimer = () => {
        if (idleTimer) clearTimeout(idleTimer);
        const limit = waitingForBackground || runningCommands.size ? backgroundIdleMs : idleMs;
        idleTimer = setTimeout(() => {
          if (!settled && !child.killed) {
            operation.stopReason = `Antigravity 响应超时（${Math.round(limit / 1000)} 秒无新输出），已中断进程树；请检查后台任务状态后继续`;
            terminateChild(child);
          }
        }, limit);
      };
      resetIdleTimer();

      const handleLine = (line) => {
        const trimmed = line.trim();
        if (!trimmed) return;
        try {
          const ev = JSON.parse(trimmed);
          waitingForBackground = false;
          const cid =
            ev.conversation_id ||
            ev.conversationId ||
            ev.session_id ||
            ev.step_update?.conversation_id ||
            ev.result?.conversation_id;
          if (cid) {
            threadConvMap.delete(threadId);
            if (threadConvMap.size >= 1000) threadConvMap.delete(threadConvMap.keys().next().value);
            threadConvMap.set(threadId, String(cid));
          }
          // Stream live thinking & tool execution steps from agy step_update events
          if (ev.event === 'step_update' && ev.step_update) {
            const su = ev.step_update;
            const st = String(su.step_type || '').toLowerCase();
            if (st && st !== 'agent_response' && st !== 'user_input' && st !== 'system_message') {
              const isThinking =
                st.includes('thought') ||
                st.includes('think') ||
                st.includes('reason');
              if (isThinking) {
                const delta = String(su.text_delta || su.thought_delta || '');
                const snapshot = String(su.thought || su.text || su.summary || '');
                if (delta) {
                  fullThinking += delta;
                  onThinkingDelta?.(delta, fullThinking);
                } else if (snapshot && snapshot !== fullThinking) {
                  const nextDelta =
                    fullThinking && snapshot.startsWith(fullThinking)
                      ? snapshot.slice(fullThinking.length)
                      : snapshot;
                  fullThinking = snapshot;
                  if (nextDelta) onThinkingDelta?.(nextDelta, fullThinking);
                }
              } else {
                const stepId = String(
                  su.step_id ||
                    su.id ||
                    su.call_id ||
                    (su.step_index !== undefined && su.step_index !== null
                      ? `agy-step-${su.step_index}`
                      : `agy-step-${++stepSeq}`),
                );
                const toolInfo = (su.tool_info && typeof su.tool_info === 'object') ? su.tool_info : {};
                const nested = (su[st] && typeof su[st] === 'object') ? su[st] : {};
                const params =
                  (toolInfo.parameters && typeof toolInfo.parameters === 'object')
                    ? toolInfo.parameters
                    : ((su.parameters && typeof su.parameters === 'object') ? su.parameters : {});
                const toolName = String(
                  su.tool_name || toolInfo.name || su.name || nested.tool_name || nested.name || st,
                ).trim();
                const rawCmd = String(
                  params.CommandLine ||
                    params.command_line ||
                    params.command ||
                    su.command_line ||
                    su.command ||
                    nested.command_line ||
                    nested.command ||
                    '',
                ).trim();
                const rawPath = String(
                  params.Path ||
                    params.path ||
                    params.TargetFile ||
                    params.file_path ||
                    nested.path ||
                    '',
                ).trim();
                const rawQuery = String(
                  params.query || params.Query || params.Pattern || nested.query || '',
                ).trim();
                const shortTarget = (() => {
                  if (rawCmd) return rawCmd;
                  if (rawPath) {
                    const base = rawPath.split(/[\\/]/).filter(Boolean).pop() || rawPath;
                    const range =
                      params.StartLine || params.EndLine
                        ? ` (L${params.StartLine ?? 1}${params.EndLine ? `-${params.EndLine}` : ''})`
                        : '';
                    return `${base}${range}`;
                  }
                  if (rawQuery) return rawQuery;
                  return '';
                })();
                const outText = String(
                  toolInfo.output ||
                    toolInfo.result ||
                    toolInfo.error ||
                    su.output ||
                    su.stdout ||
                    su.result ||
                    nested.output ||
                    nested.stdout ||
                    nested.result ||
                    su.text_delta ||
                    su.text ||
                    '',
                ).trim();
                const parts = [];
                if (rawCmd) {
                  parts.push(`$ ${rawCmd}`);
                } else if (rawPath) {
                  const range =
                    params.StartLine || params.EndLine
                      ? ` (L${params.StartLine ?? 1}${params.EndLine ? `-${params.EndLine}` : ''})`
                      : '';
                  parts.push(`文件: ${rawPath}${range}`);
                }
                const paramKeys = Object.keys(params);
                if (paramKeys.length && !rawCmd) {
                  try {
                    parts.push('--- 参数 ---\n' + JSON.stringify(params, null, 2).slice(0, 3000));
                  } catch {}
                } else if (!parts.length) {
                  const argsRaw = su.arguments || su.input || nested.arguments || nested.input;
                  if (argsRaw) {
                    parts.push(typeof argsRaw === 'string' ? argsRaw : JSON.stringify(argsRaw, null, 2));
                  }
                }
                if (typeof su.duration_seconds === 'number' && Number.isFinite(su.duration_seconds)) {
                  parts.push(`耗时: ${su.duration_seconds.toFixed(2)}s`);
                }
                if (outText) {
                  parts.push(`--- 输出 ---\n${outText}`);
                }
                const stateUpper = String(su.state || su.status || '').toUpperCase();
                const status =
                  stateUpper === 'DONE' || stateUpper === 'COMPLETED' || stateUpper === 'SUCCESS' || su.done === true
                    ? 'completed'
                    : (stateUpper === 'FAILED' || stateUpper === 'ERROR' ? 'failed' : 'inProgress');
                if (/run_command|execute_command|shell_command/i.test(toolName)) {
                  if (status === 'inProgress') runningCommands.add(stepId);
                  else runningCommands.delete(stepId);
                }
                onToolStep?.({
                  stepId,
                  title: shortTarget ? `${toolName} · ${shortTarget.slice(0, 60)}` : toolName.slice(0, 80),
                  detail: parts.join('\n\n').slice(0, 8000),
                  status,
                });
              }
            }
          }
          const extracted = extractStreamJsonText(ev);
          if (extracted.text) {
            if (extracted.replace) {
              if (extracted.text.length >= fullReply.length) {
                fullReply = extracted.text;
                onDelta?.(extracted.text, fullReply);
              }
            } else {
              fullReply += extracted.text;
              onDelta?.(extracted.text, fullReply);
            }
          }
        } catch {
          // Non-JSON plain text fallback
          if (!/^fetching/i.test(trimmed)) {
            const chunk = fullReply ? `\n${trimmed}` : trimmed;
            fullReply += chunk;
            onDelta?.(chunk, fullReply);
          }
        }
      };

      child.stdout.on('data', (chunk) => {
        buf += chunk.toString('utf8');
        let nl;
        while ((nl = buf.indexOf('\n')) >= 0) {
          const line = buf.slice(0, nl);
          buf = buf.slice(nl + 1);
          handleLine(line);
        }
        resetIdleTimer();
      });

      child.stderr.on('data', (chunk) => {
        const s = chunk.toString('utf8');
        stderrText = (stderrText + s).slice(-16_384);
        if (!waitingForBackground && /root agent idle;\s*waiting for \d+ background task\(s\) to finish/i.test(stderrText.slice(-1024))) {
          waitingForBackground = true;
          const notice = '\n正在等待 Antigravity 后台任务完成，请稍候。\n';
          fullThinking += notice;
          onThinkingDelta?.(notice, fullThinking);
        }
        resetIdleTimer();
        if (/authentication required|please sign in/i.test(stderrText) && !child.killed) {
          cachedLoggedIn = false;
          terminateChild(child);
        }
      });

      child.on('error', (err) => {
        if (idleTimer) clearTimeout(idleTimer);
        settled = true;
        activeProcs.delete(threadId);
        reject(Object.assign(new Error(`启动 Antigravity 失败: ${err.message}`), { retrySafe: !child.pid }));
      });

      child.on('close', (code) => {
        if (settled) return;
        if (idleTimer) clearTimeout(idleTimer);
        settled = true;
        activeProcs.delete(threadId);
        if (buf.trim()) handleLine(buf);
        if (operation.stopReason || code !== 0) {
          const msg = operation.stopReason || stderrText.trim() || `Antigravity 退出码 ${code}`;
          if (/sign in|authentication required/i.test(msg)) {
            cachedLoggedIn = false;
            reject(new Error(`当前主机 Antigravity CLI 尚未登录，请打开主机管理页 http://127.0.0.1:${directPort}/ 点「登录 Antigravity」`));
          } else {
            const retrySafe = !operation.stopReason && !fullReply && !fullThinking && isTransientAgyError(msg);
            reject(Object.assign(new Error(msg.slice(0, 260)), { retrySafe }));
          }
          return;
        }
        onComplete?.(fullReply.trim());
        resolve({ reply: fullReply.trim(), conversationId: threadConvMap.get(threadId) || '' });
      });
    });
  }

  function interrupt(threadId) {
    const operation = activeProcs.get(threadId);
    if (operation && !operation.child.killed) {
      operation.stopReason = '用户已中断 Antigravity 任务';
      terminateChild(operation.child);
      return true;
    }
    return false;
  }

  async function getUsage(force = false) {
    if (!force && cachedUsage && Date.now() - cachedUsageAt < 300_000) {
      return cachedUsage;
    }
    const bin = findBinary();
    if (!bin) {
      return { available: false, loggedIn: false, lines: [] };
    }
    const res = await new Promise((resolve) => {
      execFile(bin, ['usage'], { timeout: 12_000, windowsHide: true }, (err, stdout, stderr) => {
        const out = `${stdout || ''}\n${stderr || ''}`;
        if (/please sign in|authentication required/i.test(out)) {
          resolve({ available: true, loggedIn: false, lines: [] });
          return;
        }
        const lines = out
          .split(/\r?\n/)
          .map((l) => l.replace(/\x1b\[[0-9;]*m/g, '').trim())
          .filter((l) => l && !/^fetching/i.test(l) && !/^error:/i.test(l));
        resolve({
          available: true,
          loggedIn: !err,
          lines: lines.slice(0, 12),
        });
      });
    });
    cachedUsage = res;
    cachedUsageAt = Date.now();
    return res;
  }

  function isRunning(threadId) {
    return activeProcs.has(threadId);
  }

  function hasConversation(threadId) {
    return Boolean(threadConvMap.get(threadId));
  }

  function resetConversation(threadId) {
    threadConvMap.delete(threadId);
  }

  return {
    id: 'antigravity',
    name: 'Antigravity (Gemini)',
    findBinary,
    isAvailable,
    listModels,
    sendTurn,
    interrupt,
    isRunning,
    activeCount: () => activeProcs.size,
    hasConversation,
    resetConversation,
    getUsage,
  };
}
