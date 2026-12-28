import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { activityDay, readRolloutUsage } from '../activity_usage.mjs';

function event(totals) {
  return JSON.stringify({
    payload: { type: 'token_count', info: { total_token_usage: totals } },
  });
}

test('reads the latest cumulative usage across chunks and preserves missing fields', t => {
  const dir = mkdtempSync(join(tmpdir(), 'vibe-usage-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, 'rollout.jsonl');
  writeFileSync(path, [
    event({ input_tokens: 1 }),
    event({ input_tokens: 100, cached_input_tokens: 0, total_tokens: 105 }),
    JSON.stringify({ text: '界'.repeat(70000) }),
    '{"total_token_usage":',
  ].join('\n'));
  assert.deepEqual(readRolloutUsage(path), { input: 100, cachedInput: 0, total: 105 });
  writeFileSync(path, event({ output_tokens: 12, reasoning_output_tokens: -1 }));
  assert.deepEqual(readRolloutUsage(path), { output: 12 });
});

test('groups activity by its local calendar date', () => {
  assert.equal(activityDay(new Date(2026, 0, 1, 0, 1)), '2026-01-01');
});
