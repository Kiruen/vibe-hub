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

export function readRolloutUsage(path) {
  let fd;
  try {
    fd = openSync(path, 'r');
    const { size, mtimeMs, ino } = fstatSync(fd);
    const stamp = `${size}:${mtimeMs}:${ino}`;
    const previous = cache.get(path);
    if (previous?.stamp === stamp) return previous.usage;
    let usage = null;
    let remainder = Buffer.alloc(0);
    for (let end = size; end > 0 && size - end < maxTailBytes && !usage;) {
      const start = Math.max(0, size - maxTailBytes, end - 65536);
      const chunk = Buffer.allocUnsafe(end - start);
      const bytes = readSync(fd, chunk, 0, chunk.length, start);
      if (bytes !== chunk.length) break;
      const combined = Buffer.concat([chunk, remainder]);
      let lineEnd = combined.length;
      for (let i = combined.length - 1; i >= 0 && !usage; i--) {
        if (combined[i] !== 10) continue;
        usage = parseUsage(combined.subarray(i + 1, lineEnd));
        lineEnd = i;
      }
      remainder = combined.subarray(0, lineEnd);
      end = start;
      if (start === 0 && !usage) usage = parseUsage(remainder);
    }
    if (cache.size >= 2000) cache.delete(cache.keys().next().value);
    cache.set(path, { stamp, usage });
    return usage;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

const usageMarker = Buffer.from('total_token_usage');
const contextMarker = Buffer.from('model_context_window');
const contextCache = new Map();

export function readRolloutContext(path) {
  let fd;
  try {
    fd = openSync(path, 'r');
    const { size, mtimeMs, ino } = fstatSync(fd);
    const stamp = `${size}:${mtimeMs}:${ino}`;
    const previous = contextCache.get(path);
    if (previous?.stamp === stamp) return previous.context;
    let context = null;
    let remainder = Buffer.alloc(0);
    for (let end = size; end > 0 && size - end < maxTailBytes && !context;) {
      const start = Math.max(0, size - maxTailBytes, end - 65536);
      const chunk = Buffer.allocUnsafe(end - start);
      const bytes = readSync(fd, chunk, 0, chunk.length, start);
      if (bytes !== chunk.length) break;
      const combined = Buffer.concat([chunk, remainder]);
      let lineEnd = combined.length;
      for (let i = combined.length - 1; i >= 0 && !context; i--) {
        if (combined[i] !== 10) continue;
        context = parseContext(combined.subarray(i + 1, lineEnd));
        lineEnd = i;
      }
      remainder = combined.subarray(0, lineEnd);
      end = start;
      if (start === 0 && !context) context = parseContext(remainder);
    }
    if (contextCache.size >= 2000) contextCache.delete(contextCache.keys().next().value);
    contextCache.set(path, { stamp, context });
    return context;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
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
      output: Number(last.output_tokens) || 0,
      reasoning: Number(last.reasoning_output_tokens) || 0,
      sessionTotal: Number(total?.total_tokens) || 0,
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
