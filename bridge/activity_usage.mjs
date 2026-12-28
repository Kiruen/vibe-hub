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
