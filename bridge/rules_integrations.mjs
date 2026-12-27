import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { WebSocket } from 'ws';

/**
 * Safely interpolates {{path.to.value}} placeholders against a context object.
 * Missing values render as empty strings to avoid leaking template syntax.
 */
export function interpolateTemplate(template, ctx = {}) {
  if (typeof template !== 'string' || !template.includes('{{')) return String(template ?? '');
  return template.replace(/\{\{\s*([a-zA-Z0-9_.-]+)\s*\}\}/g, (_, keyPath) => {
    const parts = keyPath.split('.');
    let cur = ctx;
    for (const part of parts) {
      if (cur == null || typeof cur !== 'object') return '';
      cur = cur[part];
    }
    if (cur == null) return '';
    if (typeof cur === 'object') return JSON.stringify(cur);
    return String(cur);
  });
}

/**
 * Reads Jarvis LLM config from `<codexHome>/jarvis-model.json`.
 * Never exposes apiKey to callers outside the Bridge.
 */
export function readJarvisModelConfig(codexHome) {
  const path = join(codexHome, 'jarvis-model.json');
  if (!existsSync(path)) return null;
  try {
    const raw = JSON.parse(readFileSync(path, 'utf8'));
    if (!raw || typeof raw !== 'object' || !raw.base || !raw.model) return null;
    return {
      base: String(raw.base).replace(/\/+$/, ''),
      model: String(raw.model),
      embedding: raw.embedding ? String(raw.embedding) : '',
      apiKey: raw.apiKey || raw.api_key || raw.key || '',
    };
  } catch {
    return null;
  }
}

export async function callJarvisLlm({
  codexHome,
  overrideConfig = null,
  system = 'You are a concise, strict JSON evaluator.',
  prompt = '',
  maxTokens = 320,
  temperature = 0,
  timeoutMs = 25_000,
  fetchImpl = fetch,
}) {
  const cfg = overrideConfig?.base && overrideConfig?.model
    ? {
        base: String(overrideConfig.base).replace(/\/+$/, ''),
        model: String(overrideConfig.model),
        apiKey: overrideConfig.apiKey || '',
      }
    : readJarvisModelConfig(codexHome);
  if (!cfg) {
    throw new Error('未找到 Jarvis 模型配置（jarvis-model.json），请先配置 base 与 model');
  }
  const url = `${cfg.base}/chat/completions`;
  const headers = { 'Content-Type': 'application/json' };
  if (cfg.apiKey) headers.Authorization = `Bearer ${cfg.apiKey}`;
  const body = {
    model: cfg.model,
    temperature,
    max_tokens: Math.max(16, Math.min(1024, Number(maxTokens) || 320)),
    messages: [
      { role: 'system', content: system },
      { role: 'user', content: String(prompt || '').slice(0, 12_000) },
    ],
  };
  const resp = await fetchImpl(url, {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(timeoutMs),
    redirect: 'error',
  });
  if (!resp.ok) {
    throw new Error(`Jarvis LLM 请求失败: HTTP ${resp.status}`);
  }
  const data = await resp.json();
  const content = String(data?.choices?.[0]?.message?.content ?? '').trim();
  return {
    model: data?.model || cfg.model,
    content,
    usage: data?.usage || null,
  };
}

/**
 * Extracts a JSON object from an LLM reply (tolerating markdown code fences).
 */
export function parseJsonObject(text) {
  const s = String(text || '').trim();
  if (!s) return null;
  try {
    const parsed = JSON.parse(s);
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch {}
  const fenced = s.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fenced) {
    try {
      const parsed = JSON.parse(fenced[1].trim());
      return parsed && typeof parsed === 'object' ? parsed : null;
    } catch {}
  }
  const start = s.indexOf('{');
  const end = s.lastIndexOf('}');
  if (start >= 0 && end > start) {
    try {
      const parsed = JSON.parse(s.slice(start, end + 1));
      return parsed && typeof parsed === 'object' ? parsed : null;
    } catch {}
  }
  return null;
}

/**
 * Builds a normalized quota reset preset snapshot from Codex + Antigravity usage APIs.
 * Converts Unix seconds reset timestamps into both epoch ms and ISO strings so the UI
 * can one-click populate `time.at` and let the user keep editing.
 */
export async function resolveQuotaPreset({ chatgpt, antigravity, force = true, now = Date.now() }) {
  const [codex, agy] = await Promise.all([
    chatgpt?.getQuota ? chatgpt.getQuota(force).catch((e) => ({ error: e.message })) : null,
    antigravity?.getUsage ? antigravity.getUsage(force).catch((e) => ({ error: e.message })) : null,
  ]);
  const toResetMs = (raw) => {
    if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) return null;
    return raw < 1e12 ? Math.round(raw * 1000) : Math.round(raw);
  };
  const primaryResetAtMs = toResetMs(codex?.primaryResetAt);
  const secondaryResetAtMs = toResetMs(codex?.secondaryResetAt);
  const makeOption = (id, label, resetAtMs, bufferSeconds, usedPct) => {
    if (!resetAtMs) return null;
    const suggestedAtMs = resetAtMs + bufferSeconds * 1000;
    return {
      id,
      label,
      resetAtMs,
      resetIso: new Date(resetAtMs).toISOString(),
      suggestedAtMs,
      suggestedIso: new Date(suggestedAtMs).toISOString(),
      remainingSeconds: Math.max(0, Math.round((resetAtMs - now) / 1000)),
      bufferSeconds,
      usedPct: typeof usedPct === 'number' ? usedPct : null,
    };
  };
  const options = [
    makeOption('primary', '下次小时/5h 额度恢复', primaryResetAtMs, 30, codex?.primaryUsedPct),
    makeOption('secondary', '下次周额度恢复', secondaryResetAtMs, 60, codex?.secondaryUsedPct),
  ].filter(Boolean);

  return {
    fetchedAtMs: now,
    codex: codex || { loggedIn: false },
    antigravity: agy || { available: false, loggedIn: false, lines: [] },
    options,
  };
}

/**
 * Normalizes a Capclip sync server URL to a WebSocket endpoint ending in `/ws`.
 */
export function normalizeCapclipWsUrl(rawUrl) {
  const s = String(rawUrl || '').trim();
  if (!s) return '';
  const u = new URL(s);
  if (u.protocol === 'http:') u.protocol = 'ws:';
  else if (u.protocol === 'https:') u.protocol = 'wss:';
  if (!u.pathname || u.pathname === '/') u.pathname = '/ws';
  else if (!u.pathname.endsWith('/ws')) u.pathname = `${u.pathname.replace(/\/+$/, '')}/ws`;
  return u.toString();
}

/**
 * Sends a `kind=notify` event to Capclip `sync_server` compatible with `InternalNotifyCenter.kt`.
 */
export async function sendCapclipNotify({
  wsUrl,
  groupId,
  clientId = 'vibe-hub-bridge',
  userId = '',
  title = '',
  text = '',
  source = 'vibe-hub',
  category = 'automation',
  score = null,
  url = '',
  caprecord = false,
  timeoutMs = 8000,
  WebSocketImpl = WebSocket,
}) {
  const endpoint = normalizeCapclipWsUrl(wsUrl);
  if (!endpoint) throw new Error('未配置 Capclip Sync Server 地址（capclipWsUrl）');
  const gid = String(groupId || '').trim();
  if (!gid) throw new Error('未配置 Capclip 同步组（capclipGroupId）');

  const payload = {
    source: String(source || 'vibe-hub'),
    title: String(title || 'VibeHub 自动化提醒'),
    text: String(text || ''),
    category: String(category || 'automation'),
    url: String(url || ''),
    caprecord: Boolean(caprecord),
  };
  if (userId) payload.user_id = String(userId);
  if (score !== null && score !== undefined && Number.isFinite(Number(score))) {
    payload.score = Math.round(Number(score));
  }

  return new Promise((resolve, reject) => {
    let settled = false;
    const finish = (err, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try {
        ws.close();
      } catch {}
      if (err) reject(err);
      else resolve(value);
    };

    const ws = new WebSocketImpl(endpoint);
    const timer = setTimeout(() => {
      finish(new Error('连接 Capclip Sync Server 超时'));
    }, timeoutMs);

    ws.on('error', (err) => {
      finish(new Error(`Capclip 推送失败: ${err?.message || err}`));
    });

    ws.on('open', () => {
      ws.send(JSON.stringify({
        type: 'hello',
        v: 1,
        group_id: gid,
        client_id: String(clientId || 'vibe-hub-bridge'),
        last_seq: 0,
        receive_history: false,
        ...(userId ? { user_id: String(userId) } : {}),
      }));
    });

    ws.on('message', (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw.toString());
      } catch {
        return;
      }
      if (msg.type === 'welcome') {
        const ts = Date.now();
        ws.send(JSON.stringify({
          type: 'event',
          event: {
            kind: 'notify',
            ts,
            payload,
          },
        }));
        // Give the server a brief tick to persist and broadcast before closing.
        setTimeout(() => {
          finish(null, { ok: true, endpoint, groupId: gid, ts, payload });
        }, 120);
      } else if (msg.type === 'error') {
        finish(new Error(`Capclip 拒绝连接: ${msg.message || msg.error || 'unknown'}`));
      }
    });
  });
}

/**
 * Parses HH:mm string to minutes since midnight [0..1439].
 */
export function parseTimeOfDayMinutes(hhmm) {
  const m = String(hhmm || '').trim().match(/^(\d{1,2}):(\d{2})$/);
  if (!m) return null;
  const h = Number(m[1]);
  const min = Number(m[2]);
  if (h < 0 || h > 23 || min < 0 || min > 59) return null;
  return h * 60 + min;
}

/**
 * Checks whether `now` falls inside a [start, end] HH:mm window (supports overnight wrap like 23:00-06:00).
 */
export function isInTimeWindow(nowMs, startStr, endStr) {
  const start = parseTimeOfDayMinutes(startStr);
  const end = parseTimeOfDayMinutes(endStr);
  if (start === null || end === null) return false;
  const d = new Date(nowMs);
  const cur = d.getHours() * 60 + d.getMinutes();
  if (start <= end) return cur >= start && cur <= end;
  return cur >= start || cur <= end;
}

/**
 * Safe regex compile with length bound to avoid crashing or trivial ReDoS.
 */
export function compileSafeRegex(pattern, flags = 'i') {
  const p = String(pattern || '');
  if (!p) return null;
  if (p.length > 500) throw new Error('正则表达式过长（上限 500 字符）');
  const safeFlags = [...new Set(String(flags || '').replace(/[^gimsu]/g, ''))].join('');
  return new RegExp(p, safeFlags);
}

/**
 * Minimal 5-field cron matcher (`min hour dom month dow`), supporting `*`, numbers, lists, ranges, steps.
 */
function matchCronField(expr, value, min, max) {
  if (!expr || expr === '*') return true;
  const parts = String(expr).split(',');
  for (const part of parts) {
    const trimmed = part.trim();
    if (!trimmed) continue;
    const [rangePart, stepPart] = trimmed.split('/');
    const step = stepPart ? Number(stepPart) : 1;
    if (!Number.isInteger(step) || step <= 0) return false;
    let lo = min;
    let hi = max;
    if (rangePart !== '*') {
      if (rangePart.includes('-')) {
        const [a, b] = rangePart.split('-').map(Number);
        if (!Number.isInteger(a) || !Number.isInteger(b)) return false;
        lo = a;
        hi = b;
      } else {
        const n = Number(rangePart);
        if (!Number.isInteger(n)) return false;
        lo = n;
        hi = n;
      }
    }
    if (value >= lo && value <= hi && (value - lo) % step === 0) return true;
  }
  return false;
}

export function matchesCron(cronExpr, nowMs) {
  const fields = String(cronExpr || '').trim().split(/\s+/);
  if (fields.length !== 5) return false;
  const d = new Date(nowMs);
  const dow = d.getDay(); // 0=Sun..6=Sat
  const normalizedDow = fields[4].replace(/\b7\b/g, '0');
  return (
    matchCronField(fields[0], d.getMinutes(), 0, 59) &&
    matchCronField(fields[1], d.getHours(), 0, 23) &&
    matchCronField(fields[2], d.getDate(), 1, 31) &&
    matchCronField(fields[3], d.getMonth() + 1, 1, 12) &&
    matchCronField(normalizedDow, dow, 0, 6)
  );
}
