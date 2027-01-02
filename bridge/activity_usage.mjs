import { closeSync, fstatSync, openSync, readSync } from 'node:fs';

const tokenFields = {
  input: 'input_tokens',
  cachedInput: 'cached_input_tokens',
  cacheWrite: 'cache_write_input_tokens',
  output: 'output_tokens',
  reasoning: 'reasoning_output_tokens',
  total: 'total_tokens',
};
const cache = new Map();
const maxTailBytes = 2 * 1024 * 1024;

export function activityDay(date) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
}

function readTailMatch(path, cacheMap, parser) {
  let fd;
  try {
    fd = openSync(path, 'r');
    const { size, mtimeMs, ino } = fstatSync(fd);
    const stamp = `${size}:${mtimeMs}:${ino}`;
    const previous = cacheMap.get(path);
    if (previous?.stamp === stamp) {
      cacheMap.delete(path);
      cacheMap.set(path, previous);
      return previous.value;
    }
    let value = null;
    let remainder = Buffer.alloc(0);
    for (let end = size; end > 0 && size - end < maxTailBytes && !value;) {
      const start = Math.max(0, size - maxTailBytes, end - 65536);
      const chunk = Buffer.allocUnsafe(end - start);
      const bytes = readSync(fd, chunk, 0, chunk.length, start);
      if (bytes !== chunk.length) break;
      const combined = Buffer.concat([chunk, remainder]);
      let lineEnd = combined.length;
      for (let i = combined.length - 1; i >= 0 && !value; i--) {
        if (combined[i] !== 10) continue;
        value = parser(combined.subarray(i + 1, lineEnd));
        lineEnd = i;
      }
      remainder = combined.subarray(0, lineEnd);
      end = start;
      if (start === 0 && !value) value = parser(remainder);
    }
    cacheMap.delete(path);
    if (cacheMap.size >= 2000) cacheMap.delete(cacheMap.keys().next().value);
    cacheMap.set(path, { stamp, value });
    return value;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

export function readRolloutUsage(path) {
  return readTailMatch(path, cache, parseUsage);
}

const usageMarker = Buffer.from('total_token_usage');
const contextMarker = Buffer.from('model_context_window');
const contextCache = new Map();

export function readRolloutContext(path) {
  return readTailMatch(path, contextCache, parseContext);
}

function parseContext(line) {
  if (!line.includes(contextMarker)) return null;
  try {
    const event = JSON.parse(line.toString('utf8'));
    if (event?.payload?.type !== 'token_count') return null;
    const info = event.payload.info;
    if (!info || typeof info !== 'object') return null;
    const limit = Number(info.model_context_window);
    const last = info.last_token_usage;
    const total = info.total_token_usage;
    if (!Number.isFinite(limit) || limit <= 0 || !last || typeof last !== 'object') return null;
    const used = Number(last.total_tokens) ||
      ((Number(last.input_tokens) || 0) + (Number(last.output_tokens) || 0));
    if (!Number.isFinite(used) || used < 0) return null;
    return {
      used: Math.round(used),
      limit: Math.round(limit),
      percent: Math.min(100, Math.round((used / limit) * 100)),
      input: Number(last.input_tokens) || 0,
      cachedInput: Number(last.cached_input_tokens) || 0,
      cacheWrite: Number(last.cache_write_input_tokens) || 0,
      output: Number(last.output_tokens) || 0,
      reasoning: Number(last.reasoning_output_tokens) || 0,
      sessionTotal: Number(total?.total_tokens) || 0,
      sessionInput: Number(total?.input_tokens) || 0,
      sessionCachedInput: Number(total?.cached_input_tokens) || 0,
      sessionCacheWrite: Number(total?.cache_write_input_tokens) || 0,
      sessionOutput: Number(total?.output_tokens) || 0,
      sessionReasoning: Number(total?.reasoning_output_tokens) || 0,
      usageScope: 'call',
      source: 'codex-rollout',
    };
  } catch {
    return null;
  }
}

function parseUsage(line) {
  if (!line.includes(usageMarker)) return null;
  try {
    const event = JSON.parse(line.toString('utf8'));
    if (event?.payload?.type !== 'token_count') return null;
    const raw = event.payload.info?.total_token_usage;
    if (!raw || typeof raw !== 'object') return null;
    const usage = Object.fromEntries(Object.entries(tokenFields).flatMap(([key, field]) => (
      Number.isSafeInteger(raw[field]) && raw[field] >= 0 ? [[key, raw[field]]] : []
    )));
    return Object.keys(usage).length ? usage : null;
  } catch {
    return null;
  }
}

const CONTEXT_LIMIT_HINTS = [
  [/gemini/i, 1_000_000],
  [/claude/i, 200_000],
  [/gpt-5|gpt-6|o[134]/i, 400_000],
];

export function inferContextLimit(model = '') {
  const m = String(model || '');
  for (const [re, limit] of CONTEXT_LIMIT_HINTS) {
    if (re.test(m)) return limit;
  }
  return 200_000;
}

/**
 * Rough token estimate (~3.5 ASCII chars/token, ~1.5 CJK chars/token) so
 * non-Codex harnesses (T3, Antigravity, web chats) still expose the context
 * ring and threshold warnings cleanly. Always flagged with `estimated: true`.
 */
export function estimateTokensFromText(text) {
  const s = String(text || '');
  if (!s) return 0;
  let cjk = 0;
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code >= 0x2e80 && code <= 0x9fff) cjk++;
  }
  const other = s.length - cjk;
  return Math.ceil(cjk / 1.5 + other / 3.8);
}

export function estimateContextUsage(items = [], { model = '', source = 'estimate', limit = 0 } = {}) {
  if (!Array.isArray(items) || items.length === 0) return null;
  let input = 0;
  let output = 0;
  let reasoning = 0;
  for (const it of items) {
    if (!it || typeof it !== 'object') continue;
    const text = [it.text, it.command, it.detail].filter(Boolean).join('\n');
    const tok = estimateTokensFromText(text);
    const thinkTok = estimateTokensFromText(it.thinking || '');
    if (it.kind === 'user') input += tok;
    else if (it.kind === 'assistant') output += tok;
    else if (it.kind === 'reasoning') reasoning += tok + thinkTok;
    else input += tok;
    if (it.kind !== 'reasoning' && thinkTok > 0) reasoning += thinkTok;
  }
  const used = input + output + reasoning;
  if (used <= 0) return null;
  const effectiveLimit = Number.isFinite(limit) && limit > 0 ? Math.round(limit) : inferContextLimit(model);
  return {
    used,
    limit: effectiveLimit,
    percent: Math.min(100, Math.round((used / effectiveLimit) * 100)),
    input,
    cachedInput: 0,
    output,
    reasoning,
    sessionTotal: used,
    usageScope: 'estimate',
    source,
    estimated: true,
  };
}
