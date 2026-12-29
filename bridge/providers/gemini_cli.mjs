import { execFile, spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';

export const GEMINI_CLI_FALLBACK_MODELS = [
  { slug: 'auto', name: 'Auto (2.5 Pro / 3.5 Flash)', efforts: [] },
  { slug: 'gemini-2.5-pro', name: 'Gemini 2.5 Pro', efforts: [] },
  { slug: 'gemini-3.5-flash', name: 'Gemini 3.5 Flash', efforts: [] },
  { slug: 'gemini-3.1-flash-lite', name: 'Gemini 3.1 Flash Lite', efforts: [] },
];

export function isTransientGeminiCliError(msg) {
  const s = String(msg || '');
  if (!s) return false;
  if (/please set an auth method|authentication required|oauth|login|unauthorized|401|403/i.test(s)) {
    return false;
  }
  return /econnreset|etimedout|econnrefused|socket hang up|network|timed out|timeout|429|502|503|504|rate limit|temporarily unavailable|overloaded/i.test(s);
}

/**
 * Parse a single JSONL event emitted by `@google/gemini-cli --output-format stream-json`.
 * Event types in Gemini CLI 0.74+:
 *   init | message | tool_use | tool_result | error | result
 */
export function parseGeminiCliStreamEvent(ev) {
  if (!ev || typeof ev !== 'object') return null;
  const type = String(ev.type || ev.event || '').toLowerCase();
  const sessionId = String(ev.session_id || ev.sessionId || '').trim();

  if (type === 'init') {
    return { kind: 'init', sessionId, model: String(ev.model || '').trim() };
  }
  if (type === 'message') {
    const role = String(ev.role || '').toLowerCase();
    if (role === 'user') return { kind: 'ignore', sessionId };
    const text = typeof ev.content === 'string'
      ? ev.content
      : (Array.isArray(ev.content)
          ? ev.content.filter((b) => b && (b.type === 'text' || typeof b.text === 'string')).map((b) => String(b.text || '')).join('')
          : '');
    if (!text) return { kind: 'ignore', sessionId };
    return {
      kind: 'delta',
      sessionId,
      text,
      replace: ev.delta === false,
    };
  }
  if (type === 'tool_use') {
    const id = String(ev.tool_id || ev.id || ev.call_id || '').trim();
    const name = String(ev.tool_name || ev.name || 'tool').trim();
    const params = ev.parameters && typeof ev.parameters === 'object'
      ? ev.parameters
      : (ev.input && typeof ev.input === 'object' ? ev.input : {});
    return { kind: 'tool_use', sessionId, id, name, params };
  }
  if (type === 'tool_result') {
    const id = String(ev.tool_id || ev.id || ev.call_id || '').trim();
    const status = String(ev.status || '').toLowerCase() === 'error' ? 'failed' : 'completed';
    const rawOut = ev.output ?? ev.result ?? ev.error ?? '';
    const output = typeof rawOut === 'string' ? rawOut : JSON.stringify(rawOut, null, 2);
    return { kind: 'tool_result', sessionId, id, status, output: output.trim() };
  }
  if (type === 'error') {
    const msg = String(ev.message || ev.error?.message || ev.error || '').trim();
    return { kind: 'error', sessionId, message: msg || 'Gemini CLI error' };
  }
  if (type === 'result') {
    const status = String(ev.status || '').toLowerCase();
    const errMsg = status === 'error'
      ? String(ev.error?.message || ev.error || 'Gemini CLI failed').trim()
      : '';
    const response = typeof ev.response === 'string'
      ? ev.response
      : (typeof ev.result === 'string' ? ev.result : '');
    return { kind: 'result', sessionId, status, response, error: errMsg, stats: ev.stats || null };
  }
  return null;
}

/**
 * Parse `gemini --list-models` stdout into VibeHub model descriptors.
 */
export function parseGeminiCliModelsOutput(stdout = '') {
  const models = [];
  let current = null;
  for (const rawLine of String(stdout || '').split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || /^available gemini models/i.test(line)) continue;
    const descMatch = line.match(/^Description:\s*(.+)$/i);
    if (descMatch && current) {
      current.description = descMatch[1].trim();
      continue;
    }
    const ctxMatch = line.match(/^Context limit:\s*([\d,]+)\s*input/i);
    if (ctxMatch && current) {
      const n = Number(ctxMatch[1].replace(/,/g, ''));
      if (Number.isFinite(n) && n > 0) current.contextLimit = n;
      continue;
    }
    const modelMatch = line.match(/^([a-z0-9][a-z0-9._:/-]*)\s+\((.+)\)$/i);
    if (modelMatch) {
      const slug = modelMatch[1].trim();
      const label = modelMatch[2].trim();
      current = {
        slug,
        name: label && label !== slug ? label : slug,
        efforts: [],
      };
      models.push(current);
    }
  }
  return models;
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

export function createGeminiCliProvider({
  spawnProcess = spawn,
  killProcess = null,
  idleMs = 180_000,
  backgroundIdleMs = 10 * 60_000,
  directPort = Number(process.env.DIRECT_PORT || 17880),
} = {}) {
  const terminateChild =
    typeof killProcess === 'function'
      ? killProcess
      : (spawnProcess === spawn ? defaultKillProcessTree : (child) => { try { child.kill(); } catch {} });

  let cachedModels = null;
  let cachedAt = 0;
  let cachedLoggedIn = false;
  const activeProcs = new Map(); // threadId -> { child, stopReason }
  const threadConvMap = new Map(); // threadId -> gemini sessionId

  function findBinaryOnPath(name) {
    const pathEnv = process.env.PATH || process.env.Path || '';
    const exts = process.platform === 'win32' ? ['.cmd', '.exe', '.bat', ''] : [''];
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
      process.env.GEMINI_BIN,
      process.env.APPDATA ? join(process.env.APPDATA, 'npm', 'gemini.cmd') : '',
      join(homedir(), '.npm-global', 'bin', 'gemini'),
    ].filter(Boolean);
    for (const c of candidates) {
      if (existsSync(c)) return c;
    }
    return findBinaryOnPath('gemini');
  }

  function isAvailable() {
    return Boolean(findBinary());
  }

  function hasAuthConfig() {
    if (process.env.GEMINI_API_KEY || process.env.GOOGLE_GENAI_USE_VERTEXAI || process.env.GOOGLE_GENAI_USE_GCA) {
      return true;
    }
    const gDir = join(homedir(), '.gemini');
    if (existsSync(join(gDir, 'oauth_creds.json'))) return true;
    try {
      const settingsPath = join(gDir, 'settings.json');
      if (existsSync(settingsPath)) {
        const s = JSON.parse(readFileSync(settingsPath, 'utf8'));
        if (s?.security?.auth?.selectedType || s?.selectedAuthType) return true;
      }
    } catch {}
    return false;
  }

  function buildSpawnTarget(bin, args) {
    // Prefer running the JS bundle via node directly on Windows to avoid cmd.exe quoting pitfalls.
    if (process.platform === 'win32' && /\.(cmd|bat)$/i.test(bin)) {
      const bundle = join(bin, '..', 'node_modules', '@google', 'gemini-cli', 'bundle', 'gemini.js');
      if (existsSync(bundle)) {
        return { command: process.execPath, args: [bundle, ...args], shell: false };
      }
      return { command: bin, args, shell: true };
    }
    return { command: bin, args, shell: false };
  }

  async function listModels(force = false) {
    const loggedIn = hasAuthConfig();
    const ttl = loggedIn ? 600_000 : 60_000;
    if (!force && cachedModels && cachedLoggedIn === loggedIn && Date.now() - cachedAt < ttl) {
      return { available: isAvailable(), loggedIn, models: cachedModels };
    }
    const bin = findBinary();
    if (!bin) {
      cachedModels = GEMINI_CLI_FALLBACK_MODELS;
      cachedLoggedIn = false;
      cachedAt = Date.now();
      return { available: false, loggedIn: false, models: cachedModels };
    }

    const target = buildSpawnTarget(bin, ['--list-models']);
    const parsed = await new Promise((resolve) => {
      execFile(
        target.command,
        target.args,
        { timeout: 15_000, windowsHide: true, shell: target.shell },
        (err, stdout) => {
          if (err) {
            resolve(GEMINI_CLI_FALLBACK_MODELS);
            return;
          }
          const list = parseGeminiCliModelsOutput(stdout);
          resolve(list.length ? list : GEMINI_CLI_FALLBACK_MODELS);
        },
      );
    });

    cachedModels = parsed;
    cachedLoggedIn = loggedIn;
    cachedAt = Date.now();
    return { available: true, loggedIn, models: cachedModels };
  }

  async function sendTurn(opts) {
    const maxAttempts = 2;
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await sendTurnOnce(opts);
      } catch (err) {
        const msg = err?.message || String(err || '');
        if (attempt < maxAttempts && err.retrySafe && isTransientGeminiCliError(msg)) {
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
    text,
    handoffContext,
    skipPermissions = false,
    onThinkingDelta,
    onToolStep,
    onDelta,
    onComplete,
  }) {
    const bin = findBinary();
    if (!bin) {
      throw new Error('当前主机未安装 Gemini CLI（npm install -g @google/gemini-cli）');
    }
    if (!hasAuthConfig()) {
      throw new Error(`当前主机 Gemini CLI 尚未登录 OAuth，请打开主机管理页 http://127.0.0.1:${directPort}/ 点「登录 Gemini CLI」完成 Google 登录`);
    }

    const promptText = handoffContext
      ? `${handoffContext}\n\n[Current User Message]:\n${text}`
      : text;

    const args = ['--output-format', 'stream-json', '--skip-trust'];
    if (skipPermissions) args.push('--approval-mode', 'yolo');
    const cleanModel = String(model || '').trim();
    if (cleanModel && cleanModel !== 'auto' && !cleanModel.startsWith('gemini-web-')) {
      args.push('-m', cleanModel);
    }
    const prevConvId = threadConvMap.get(threadId);
    if (prevConvId) args.push('-r', prevConvId);
    args.push('-p', promptText);

    const target = buildSpawnTarget(bin, args);

    return new Promise((resolve, reject) => {
      if (activeProcs.has(threadId)) {
        reject(new Error('Gemini CLI 正在执行该会话，请等待当前任务完成'));
        return;
      }
      const child = spawnProcess(target.command, target.args, {
        cwd: cwd && existsSync(cwd) ? cwd : homedir(),
        windowsHide: true,
        shell: target.shell,
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      const operation = { child, stopReason: '' };
      activeProcs.set(threadId, operation);

      let buf = '';
      let stderrText = '';
      let fullReply = '';
      let lastError = '';
      let stepSeq = 0;
      let settled = false;
      const runningTools = new Map(); // id -> { title, detail }

      let idleTimer = null;
      const resetIdleTimer = () => {
        if (idleTimer) clearTimeout(idleTimer);
        const limit = runningTools.size ? backgroundIdleMs : idleMs;
        idleTimer = setTimeout(() => {
          if (!settled && !child.killed) {
            operation.stopReason = `Gemini CLI 响应超时（${Math.round(limit / 1000)} 秒无新输出），已中断进程树`;
            terminateChild(child);
          }
        }, limit);
      };
      resetIdleTimer();

      const handleLine = (line) => {
        const trimmed = line.trim();
        if (!trimmed) return;
        let ev;
        try {
          ev = JSON.parse(trimmed);
        } catch {
          return;
        }
        const parsed = parseGeminiCliStreamEvent(ev);
        if (!parsed) return;
        if (parsed.sessionId) {
          threadConvMap.delete(threadId);
          if (threadConvMap.size >= 1000) threadConvMap.delete(threadConvMap.keys().next().value);
          threadConvMap.set(threadId, parsed.sessionId);
        }
        if (parsed.kind === 'delta') {
          if (parsed.replace) {
            if (parsed.text.length >= fullReply.length) {
              fullReply = parsed.text;
              onDelta?.(parsed.text, fullReply);
            }
          } else {
            fullReply += parsed.text;
            onDelta?.(parsed.text, fullReply);
          }
        } else if (parsed.kind === 'tool_use') {
          const stepId = parsed.id || `gcli-step-${++stepSeq}`;
          const cmd = String(parsed.params.command || parsed.params.CommandLine || '').trim();
          const fpath = String(parsed.params.file_path || parsed.params.path || '').trim();
          const shortTarget = cmd || (fpath ? (fpath.split(/[\\/]/).filter(Boolean).pop() || fpath) : '');
          const detail = cmd
            ? `$ ${cmd}`
            : (Object.keys(parsed.params).length
                ? JSON.stringify(parsed.params, null, 2).slice(0, 3000)
                : '');
          const title = shortTarget ? `${parsed.name} · ${shortTarget.slice(0, 60)}` : parsed.name.slice(0, 80);
          runningTools.set(stepId, { title, detail });
          onToolStep?.({ stepId, title, detail, status: 'inProgress' });
        } else if (parsed.kind === 'tool_result') {
          const stepId = parsed.id || `gcli-step-${stepSeq || 1}`;
          const prev = runningTools.get(stepId) || { title: 'tool', detail: '' };
          runningTools.delete(stepId);
          const mergedDetail = parsed.output
            ? (prev.detail ? `${prev.detail}\n\n--- 输出 ---\n${parsed.output}` : parsed.output)
            : prev.detail;
          onToolStep?.({
            stepId,
            title: prev.title,
            detail: mergedDetail.slice(0, 8000),
            status: parsed.status,
          });
        } else if (parsed.kind === 'error') {
          lastError = parsed.message;
        } else if (parsed.kind === 'result') {
          if (parsed.error) lastError = parsed.error;
          if (parsed.response && parsed.response.length >= fullReply.length) {
            fullReply = parsed.response;
            onDelta?.(parsed.response, fullReply);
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
        stderrText = (stderrText + chunk.toString('utf8')).slice(-16_384);
        resetIdleTimer();
      });

      child.on('error', (err) => {
        if (idleTimer) clearTimeout(idleTimer);
        settled = true;
        activeProcs.delete(threadId);
        reject(Object.assign(new Error(`启动 Gemini CLI 失败: ${err.message}`), { retrySafe: !child.pid }));
      });

      child.on('close', (code) => {
        if (settled) return;
        if (idleTimer) clearTimeout(idleTimer);
        settled = true;
        activeProcs.delete(threadId);
        if (buf.trim()) handleLine(buf);
        if (operation.stopReason || code !== 0) {
          const msg = operation.stopReason || lastError || stderrText.trim() || `Gemini CLI 退出码 ${code}`;
          if (/set an auth method|authentication required|please sign in|oauth/i.test(msg)) {
            cachedLoggedIn = false;
            reject(new Error(`当前主机 Gemini CLI 尚未登录 OAuth，请打开主机管理页 http://127.0.0.1:${directPort}/ 点「登录 Gemini CLI」`));
          } else {
            const retrySafe = !operation.stopReason && !fullReply && isTransientGeminiCliError(msg);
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
      operation.stopReason = '用户已中断 Gemini CLI 任务';
      terminateChild(operation.child);
      return true;
    }
    return false;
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
    id: 'gemini-cli',
    name: 'Gemini CLI',
    findBinary,
    isAvailable,
    isLoggedIn: hasAuthConfig,
    listModels,
    sendTurn,
    interrupt,
    isRunning,
    activeCount: () => activeProcs.size,
    hasConversation,
    resetConversation,
  };
}
