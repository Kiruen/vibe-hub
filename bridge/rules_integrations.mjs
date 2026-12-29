import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { WebSocket } from 'ws';

/**
 * Safely interpolates {{path.to.value}} placeholders against a context object.
 * Missing values render as empty strings to avoid leaking template syntax.
 */
const FORBIDDEN_TEMPLATE_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

export function interpolateTemplate(template, ctx = {}) {
  if (typeof template !== 'string' || !template.includes('{{')) return String(template ?? '');
  return template.replace(/\{\{\s*([a-zA-Z0-9_.-]+)\s*\}\}/g, (_, keyPath) => {
    const parts = keyPath.split('.');
    let cur = ctx;
    for (const part of parts) {
      if (FORBIDDEN_TEMPLATE_KEYS.has(part) || cur == null || typeof cur !== 'object' || !Object.hasOwn(cur, part)) return '';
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

const FORBIDDEN_PATH_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

/**
 * Safely reads a dot-separated path (supporting numeric array indices) from an object.
 */
export function getByPath(obj, dotPath) {
  const pathStr = String(dotPath || '').trim();
  if (!pathStr || obj == null || typeof obj !== 'object') return undefined;
  let cur = obj;
  for (const part of pathStr.split('.')) {
    if (!part || FORBIDDEN_PATH_KEYS.has(part)) return undefined;
    if (cur == null || typeof cur !== 'object') return undefined;
    cur = cur[part];
  }
  return cur;
}

/**
 * Parses a Unix timestamp (seconds or ms) or ISO-8601 date string to Unix seconds.
 */
export function parseTimestampToUnixSeconds(raw) {
  if (raw == null || raw === '') return null;
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return raw > 1e12 ? Math.floor(raw / 1000) : Math.floor(raw);
  }
  if (typeof raw === 'string') {
    const trimmed = raw.trim();
    if (!trimmed) return null;
    if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
      const n = Number(trimmed);
      if (Number.isFinite(n) && n > 0) {
        return n > 1e12 ? Math.floor(n / 1000) : Math.floor(n);
      }
    }
    const ms = Date.parse(trimmed);
    if (Number.isFinite(ms) && ms > 0) return Math.floor(ms / 1000);
  }
  return null;
}

/**
 * Computes the next midnight (00:00:00) Unix seconds in the timezone offset of an ISO string (e.g. +08:00),
 * or falls back to local system midnight.
 */
export function computeNextMidnightUnixSeconds(nowMs = Date.now(), tzRefIso = '') {
  const isoStr = String(tzRefIso || '').trim();
  const m = isoStr.endsWith('Z') ? ['', '+', '00', '00'] : isoStr.match(/([+-])(\d{2}):(\d{2})$/);
  if (m) {
    const sign = m[1] === '-' ? -1 : 1;
    const offsetMs = sign * (Number(m[2]) * 60 + Number(m[3])) * 60_000;
    const shifted = new Date(nowMs + offsetMs);
    const nextMidnightShifted = Date.UTC(
      shifted.getUTCFullYear(),
      shifted.getUTCMonth(),
      shifted.getUTCDate() + 1,
      0, 0, 0, 0,
    );
    return Math.floor((nextMidnightShifted - offsetMs) / 1000);
  }
  const d = new Date(nowMs);
  const next = new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1, 0, 0, 0, 0);
  return Math.floor(next.getTime() / 1000);
}

/**
 * Reads Codex auth.json and config.toml (without logging or exposing secrets).
 */
export function readCodexRelayConfig(codexHome) {
  let hasOAuthToken = false;
  let apiKey = '';
  let baseUrl = '';
  let providerName = '';
  if (!codexHome) return { hasOAuthToken, apiKey, baseUrl, providerName };

  try {
    const authPath = join(codexHome, 'auth.json');
    if (existsSync(authPath)) {
      const auth = JSON.parse(readFileSync(authPath, 'utf8'));
      const oauth = String(auth?.tokens?.access_token || auth?.access_token || '').trim();
      if (oauth) hasOAuthToken = true;
      const key = String(auth?.OPENAI_API_KEY || auth?.api_key || auth?.apiKey || '').trim();
      if (key) apiKey = key;
    }
  } catch {}

  try {
    const tomlPath = join(codexHome, 'config.toml');
    if (existsSync(tomlPath)) {
      const lines = readFileSync(tomlPath, 'utf8').split(/\r?\n/);
      let section = '';
      const providers = {};
      for (const rawLine of lines) {
        const line = rawLine.trim();
        if (!line || line.startsWith('#')) continue;
        const secMatch = line.match(/^\[([^\]]+)\]$/);
        if (secMatch) {
          section = secMatch[1].trim();
          continue;
        }
        const kv = line.match(/^([A-Za-z0-9_.-]+)\s*=\s*(.+)$/);
        if (!kv) continue;
        const key = kv[1];
        let val = stripTomlInlineComment(kv[2]);
        const quoted = val.match(/^(['"])(.*)\1$/);
        if (quoted) val = quoted[2];
        if (!section && key === 'model_provider') {
          providerName = val;
        } else if (section.startsWith('model_providers.')) {
          const pName = parseExactProviderName(section);
          if (pName) {
            providers[pName] ||= {};
            providers[pName][key] = val;
          }
        }
      }
      const chosen = providers[providerName] || Object.values(providers)[0] || {};
      if (chosen.base_url) baseUrl = String(chosen.base_url).trim();
      if (!apiKey && chosen.experimental_bearer_token) {
        apiKey = String(chosen.experimental_bearer_token).trim();
      }
    }
  } catch {}

  return { hasOAuthToken, apiKey, baseUrl, providerName };
}

function stripTomlInlineComment(raw) {
  let quote = '';
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (quote) {
      if (ch === '\\' && quote === '"') i++;
      else if (ch === quote) quote = '';
    } else {
      if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '#') return raw.slice(0, i).trim();
    }
  }
  return raw.trim();
}

function parseExactProviderName(section) {
  if (!section.startsWith('model_providers.')) return null;
  const rest = section.slice('model_providers.'.length).trim();
  const quoted = rest.match(/^(['"])([^'"]+)\1$/);
  if (quoted) return quoted[2];
  if (rest.includes('.')) return null; // skip sub-tables like model_providers.foo.http_headers
  return rest || null;
}

function deriveSub2ApiUsageUrl(rawUrl) {
  const s = String(rawUrl || '').trim().replace(/\/+$/, '');
  if (!s) return '';
  if (/\/v1\/usage$/i.test(s)) return s;
  if (/\/usage$/i.test(s)) return s;
  if (/\/v1$/i.test(s)) return `${s}/usage`;
  return `${s}/v1/usage`;
}

function roundPct(used, limit) {
  if (typeof used !== 'number' || typeof limit !== 'number' || !Number.isFinite(used) || !Number.isFinite(limit) || limit <= 0) {
    return null;
  }
  return Math.max(0, Math.min(100, Math.round((used / limit) * 1000) / 10));
}

/**
 * Fetches quota from a Sub2API relay `/v1/usage` endpoint.
 */
export async function fetchSub2ApiQuota({
  codexHome,
  sourceConfig = {},
  fetchImpl = fetch,
  now = Date.now(),
  timeoutMs = 8000,
} = {}) {
  const relay = readCodexRelayConfig(codexHome);
  const endpoint = deriveSub2ApiUsageUrl(sourceConfig?.url || relay.baseUrl);
  if (!endpoint) {
    return { loggedIn: false, source: 'sub2api', error: '未配置 Sub2API 地址（url 或 config.toml base_url）' };
  }
  const key = String(sourceConfig?.apiKey || '').trim() || (sourceConfig?.useCodexAuth === false ? '' : relay.apiKey);
  if (!key) {
    return { loggedIn: false, source: 'sub2api', endpoint, error: '未找到 Sub2API API Key（请配置 apiKey 或 auth.json）' };
  }
  const authHeader = String(sourceConfig?.authHeader || 'Authorization').trim() || 'Authorization';
  const authPrefix = sourceConfig?.authPrefix != null ? String(sourceConfig.authPrefix) : 'Bearer ';
  const headers = { Accept: 'application/json' };
  headers[authHeader] = `${authPrefix}${key}`;

  try {
    const parsedUrl = new URL(endpoint);
    if (parsedUrl.protocol !== 'http:' && parsedUrl.protocol !== 'https:') {
      return { loggedIn: false, source: 'sub2api', endpoint, error: '不支持的协议' };
    }
    const resp = await fetchImpl(parsedUrl, {
      method: 'GET',
      headers,
      redirect: 'error',
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!resp.ok) {
      return { loggedIn: true, source: 'sub2api', endpoint, error: `HTTP ${resp.status}` };
    }
    const d = await resp.json();
    const sub = d?.subscription && typeof d.subscription === 'object' ? d.subscription : {};
    const dailyLimit = typeof sub.daily_limit_usd === 'number' ? sub.daily_limit_usd : null;
    const dailyUsage = typeof sub.daily_usage_usd === 'number'
      ? sub.daily_usage_usd
      : (typeof d?.usage?.today?.actual_cost === 'number' ? d.usage.today.actual_cost : null);
    const weeklyLimit = typeof sub.weekly_limit_usd === 'number' ? sub.weekly_limit_usd : null;
    const weeklyUsage = typeof sub.weekly_usage_usd === 'number' ? sub.weekly_usage_usd : null;
    const monthlyLimit = typeof sub.monthly_limit_usd === 'number' ? sub.monthly_limit_usd : null;
    const monthlyUsage = typeof sub.monthly_usage_usd === 'number' ? sub.monthly_usage_usd : null;
    const expiresAt = sub.expires_at ? String(sub.expires_at) : '';
    const expiresAtSec = parseTimestampToUnixSeconds(expiresAt);
    const expired = expiresAtSec !== null && expiresAtSec * 1000 <= now;

    const tzRef = String(sub.weekly_window_start || expiresAt || '');
    const dailyStartSec = parseTimestampToUnixSeconds(sub.daily_window_start);
    const primaryResetAt = dailyLimit !== null && dailyLimit > 0
      ? (dailyStartSec !== null ? dailyStartSec + 86400 : computeNextMidnightUnixSeconds(now, tzRef))
      : null;

    const weeklyStartSec = parseTimestampToUnixSeconds(sub.weekly_window_start);
    const secondaryResetAt = weeklyLimit !== null && weeklyLimit > 0
      ? (weeklyStartSec !== null ? weeklyStartSec + 7 * 86400 : null)
      : null;

    const dailyExhausted = dailyLimit !== null && dailyLimit > 0 && dailyUsage !== null && dailyUsage >= dailyLimit;
    const weeklyExhausted = weeklyLimit !== null && weeklyLimit > 0 && weeklyUsage !== null && weeklyUsage >= weeklyLimit;
    const monthlyExhausted = monthlyLimit !== null && monthlyLimit > 0 && monthlyUsage !== null && monthlyUsage >= monthlyLimit;
    const remaining = typeof d?.remaining === 'number' ? d.remaining : null;
    const remainingExhausted = remaining !== null && remaining <= 0;
    const allowed = d?.isValid !== false && !expired && !dailyExhausted && !weeklyExhausted && !monthlyExhausted && !remainingExhausted;

    return {
      loggedIn: true,
      source: 'sub2api',
      endpoint,
      planType: String(d?.planName || ''),
      allowed,
      limitReached: !allowed,
      primaryLabel: '每日',
      primaryUsedPct: roundPct(dailyUsage, dailyLimit),
      primaryResetAt,
      primaryUsed: dailyUsage,
      primaryLimit: dailyLimit,
      secondaryLabel: '每周',
      secondaryUsedPct: roundPct(weeklyUsage, weeklyLimit),
      secondaryResetAt,
      secondaryUsed: weeklyUsage,
      secondaryLimit: weeklyLimit,
      monthlyUsed: monthlyUsage,
      monthlyLimit,
      remaining,
      unit: String(d?.unit || 'USD'),
      expiresAt,
      isValid: d?.isValid !== false,
    };
  } catch (err) {
    return { loggedIn: true, source: 'sub2api', endpoint, error: String(err?.message || err) };
  }
}

/**
 * Fetches quota from an arbitrary HTTP JSON endpoint using configurable dot-path selectors.
 */
export async function fetchCustomHttpQuota({
  codexHome,
  sourceConfig = {},
  fetchImpl = fetch,
  timeoutMs = 8000,
} = {}) {
  const endpoint = String(sourceConfig?.url || '').trim();
  if (!endpoint) {
    return { loggedIn: false, source: 'custom_http', error: '未配置自定义额度查询地址（url）' };
  }
  const relay = readCodexRelayConfig(codexHome);
  const key = String(sourceConfig?.apiKey || '').trim() || (sourceConfig?.useCodexAuth === true ? relay.apiKey : '');
  const headers = { Accept: 'application/json' };
  if (key) {
    const authHeader = String(sourceConfig?.authHeader || 'Authorization').trim() || 'Authorization';
    const authPrefix = sourceConfig?.authPrefix != null ? String(sourceConfig.authPrefix) : 'Bearer ';
    headers[authHeader] = `${authPrefix}${key}`;
  }
  try {
    const parsedUrl = new URL(endpoint);
    if (parsedUrl.protocol !== 'http:' && parsedUrl.protocol !== 'https:') {
      return { loggedIn: false, source: 'custom_http', endpoint, error: '不支持的协议' };
    }
    const resp = await fetchImpl(parsedUrl, {
      method: 'GET',
      headers,
      redirect: 'error',
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!resp.ok) {
      return { loggedIn: true, source: 'custom_http', endpoint, error: `HTTP ${resp.status}` };
    }
    const d = await resp.json();
    const numAt = (p) => {
      const v = p ? getByPath(d, p) : undefined;
      return typeof v === 'number' && Number.isFinite(v) ? v : null;
    };
    const dailyUsed = numAt(sourceConfig.dailyUsagePath);
    const dailyLimit = numAt(sourceConfig.dailyLimitPath);
    const weeklyUsed = numAt(sourceConfig.weeklyUsagePath);
    const weeklyLimit = numAt(sourceConfig.weeklyLimitPath);
    const pPctRaw = numAt(sourceConfig.primaryUsedPctPath);
    const sPctRaw = numAt(sourceConfig.secondaryUsedPctPath);
    const clampPct = (v) => Math.max(0, Math.min(100, Math.round(v)));
    const primaryUsedPct = pPctRaw !== null ? clampPct(pPctRaw) : roundPct(dailyUsed, dailyLimit);
    const secondaryUsedPct = sPctRaw !== null ? clampPct(sPctRaw) : roundPct(weeklyUsed, weeklyLimit);
    const primaryResetAt = parseTimestampToUnixSeconds(sourceConfig.primaryResetAtPath ? getByPath(d, sourceConfig.primaryResetAtPath) : null);
    const secondaryResetAt = parseTimestampToUnixSeconds(sourceConfig.secondaryResetAtPath ? getByPath(d, sourceConfig.secondaryResetAtPath) : null);
    const allowedRaw = sourceConfig.allowedPath ? getByPath(d, sourceConfig.allowedPath) : undefined;
    const allowed = typeof allowedRaw === 'boolean'
      ? allowedRaw
      : !((primaryUsedPct !== null && primaryUsedPct >= 100) || (secondaryUsedPct !== null && secondaryUsedPct >= 100));
    const planRaw = sourceConfig.planNamePath ? getByPath(d, sourceConfig.planNamePath) : undefined;

    return {
      loggedIn: true,
      source: 'custom_http',
      endpoint,
      planType: planRaw != null ? String(planRaw) : '',
      allowed,
      limitReached: !allowed,
      primaryUsedPct,
      primaryResetAt,
      primaryUsed: dailyUsed,
      primaryLimit: dailyLimit,
      secondaryUsedPct,
      secondaryResetAt,
      secondaryUsed: weeklyUsed,
      secondaryLimit: weeklyLimit,
    };
  } catch (err) {
    return { loggedIn: true, source: 'custom_http', endpoint, error: String(err?.message || err) };
  }
}

/**
 * Builds a normalized quota reset preset snapshot from configured per-harness quota sources
 * (official ChatGPT OAuth, Sub2API `/v1/usage`, custom HTTP JSON, Antigravity CLI, or disabled).
 */
export async function resolveQuotaPreset({
  codexHome = '',
  quotaSources = null,
  chatgpt,
  antigravity,
  force = true,
  now = Date.now(),
  fetchImpl = fetch,
}) {
  const codexSrc = quotaSources?.codex && typeof quotaSources.codex === 'object' ? quotaSources.codex : {};
  const agySrc = quotaSources?.antigravity && typeof quotaSources.antigravity === 'object' ? quotaSources.antigravity : {};

  async function resolveCodex() {
    const mode = String(codexSrc.mode || 'auto').toLowerCase();
    if (mode === 'disabled') {
      return { loggedIn: false, source: 'disabled' };
    }
    if (mode === 'sub2api') {
      return fetchSub2ApiQuota({ codexHome, sourceConfig: codexSrc, fetchImpl, now });
    }
    if (mode === 'custom_http') {
      return fetchCustomHttpQuota({ codexHome, sourceConfig: codexSrc, fetchImpl });
    }
    if (mode === 'chatgpt') {
      const q = chatgpt?.getQuota ? await chatgpt.getQuota(force).catch((e) => ({ error: e.message })) : { loggedIn: false };
      return { source: 'chatgpt', ...(q || { loggedIn: false }) };
    }
    // mode === 'auto'
    const relay = readCodexRelayConfig(codexHome);
    const isCustomRelay = Boolean(
      !relay.hasOAuthToken &&
      relay.baseUrl &&
      !/api\.openai\.com|chatgpt\.com/i.test(relay.baseUrl) &&
      relay.apiKey,
    );
    if (isCustomRelay) {
      return fetchSub2ApiQuota({ codexHome, sourceConfig: codexSrc, fetchImpl, now });
    }
    const q = chatgpt?.getQuota ? await chatgpt.getQuota(force).catch((e) => ({ error: e.message })) : { loggedIn: false };
    return { source: 'chatgpt', ...(q || { loggedIn: false }) };
  }

  async function resolveAgy() {
    const mode = String(agySrc.mode || 'auto').toLowerCase();
    if (mode === 'disabled') {
      return { available: false, loggedIn: false, source: 'disabled', lines: [] };
    }
    if (mode === 'custom_http') {
      const q = await fetchCustomHttpQuota({ codexHome, sourceConfig: agySrc, fetchImpl });
      return { available: !q.error, lines: [], ...q };
    }
    const u = antigravity?.getUsage ? await antigravity.getUsage(force).catch((e) => ({ error: e.message })) : null;
    return { source: 'cli', ...(u || { available: false, loggedIn: false, lines: [] }) };
  }

  const [codex, agy] = await Promise.all([resolveCodex(), resolveAgy()]);
  const toResetMs = (raw) => {
    if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) return null;
    return raw < 1e12 ? Math.round(raw * 1000) : Math.round(raw);
  };
  const primaryResetAtMs = toResetMs(codex?.primaryResetAt);
  const secondaryResetAtMs = toResetMs(codex?.secondaryResetAt);
  const makeOption = (id, label, resetAtMs, bufferSeconds, usedPct, used, limit, unit) => {
    if (!resetAtMs) return null;
    const suggestedAtMs = resetAtMs + bufferSeconds * 1000;
    const opt = {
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
    if (typeof used === 'number') opt.used = used;
    if (typeof limit === 'number') opt.limit = limit;
    if (unit) opt.unit = unit;
    return opt;
  };
  const pLabel = codex?.primaryLabel ? `下次${codex.primaryLabel}额度恢复` : '下次小时/5h 额度恢复';
  const sLabel = codex?.secondaryLabel ? `下次${codex.secondaryLabel}额度恢复` : '下次周额度恢复';
  const options = [
    makeOption('primary', pLabel, primaryResetAtMs, 30, codex?.primaryUsedPct, codex?.primaryUsed, codex?.primaryLimit, codex?.unit),
    makeOption('secondary', sLabel, secondaryResetAtMs, 60, codex?.secondaryUsedPct, codex?.secondaryUsed, codex?.secondaryLimit, codex?.unit),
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
    let ackTimer = null;
    const finish = (err, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (ackTimer) clearTimeout(ackTimer);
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

    ws.once('close', () => {
      finish(new Error('Capclip 连接已关闭'));
    });

    ws.on('open', () => {
      try {
        ws.send(JSON.stringify({
          type: 'hello',
          v: 1,
          group_id: gid,
          client_id: String(clientId || 'vibe-hub-bridge'),
          last_seq: 0,
          receive_history: false,
          ...(userId ? { user_id: String(userId) } : {}),
        }));
      } catch (err) {
        finish(new Error(`Capclip 发送失败: ${err?.message || err}`));
      }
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
        try {
          ws.send(JSON.stringify({
            type: 'event',
            event: {
              kind: 'notify',
              ts,
              payload,
            },
          }));
        } catch (err) {
          finish(new Error(`Capclip 发送失败: ${err?.message || err}`));
          return;
        }
        // Give the server a brief tick to persist and broadcast before closing.
        ackTimer = setTimeout(() => {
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
function isLikelyReDoS(pattern) {
  let inClass = false;
  let escaped = false;
  const groupStack = [];
  for (let i = 0; i < pattern.length; i++) {
    const ch = pattern[i];
    if (escaped) { escaped = false; continue; }
    if (ch === '\\') { escaped = true; continue; }
    if (inClass) {
      if (ch === ']') inClass = false;
      continue;
    }
    if (ch === '[') { inClass = true; continue; }
    if (ch === '(') {
      groupStack.push({ hasQuant: false });
      continue;
    }
    if (ch === ')') {
      const grp = groupStack.pop();
      if (!grp) continue;
      const next = pattern[i + 1];
      const isQuantified = next === '+' || next === '*' || (next === '{' && /^\{\d*,?\d*\}/.test(pattern.slice(i + 1)));
      if (isQuantified && grp.hasQuant) return true;
      if (isQuantified && groupStack.length) groupStack[groupStack.length - 1].hasQuant = true;
      if (grp.hasQuant && groupStack.length) groupStack[groupStack.length - 1].hasQuant = true;
      continue;
    }
    if (ch === '+' || ch === '*') {
      if (groupStack.length) groupStack[groupStack.length - 1].hasQuant = true;
    } else if (ch === '{' && /^\{\d+,\d*\}/.test(pattern.slice(i))) {
      if (groupStack.length) groupStack[groupStack.length - 1].hasQuant = true;
    }
  }
  return false;
}

export function compileSafeRegex(pattern, flags = 'i') {
  const p = String(pattern || '');
  if (!p) return null;
  if (p.length > 500) throw new Error('正则表达式过长（上限 500 字符）');
  if (isLikelyReDoS(p)) throw new Error('正则表达式存在嵌套量词风险（可能导致回溯卡死）');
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
  const dowMatches = matchCronField(fields[4], dow, 0, 7) || (dow === 0 && matchCronField(fields[4], 7, 0, 7));
  return (
    matchCronField(fields[0], d.getMinutes(), 0, 59) &&
    matchCronField(fields[1], d.getHours(), 0, 23) &&
    matchCronField(fields[2], d.getDate(), 1, 31) &&
    matchCronField(fields[3], d.getMonth() + 1, 1, 12) &&
    dowMatches
  );
}
