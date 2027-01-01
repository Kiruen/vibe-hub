import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import {
  LAG_SECONDS,
  LATEST_TURN_TS_SQL,
  LIVE_WINDOW_SECONDS,
  computeHistoryLag,
  createCursorStore,
  createTtlLoader,
  isLiveLagging,
  toSeconds,
} from '../history_lag.mjs';

// 可复现的随机数：失败时打印 seed 即可重放
function rng(seed) {
  let s = seed >>> 0;
  return () => {
    s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
    return s / 0x100000000;
  };
}
const SEED = Number(process.env.TEST_SEED) || (Date.now() & 0xffffff);

test('history_lag: toSeconds normalizes seconds, milliseconds and garbage', () => {
  assert.equal(toSeconds(1797494782), 1797494782);
  assert.equal(toSeconds(1797494782413), 1797494782.413);
  assert.equal(toSeconds('1797494782'), 1797494782);
  for (const bad of [null, undefined, '', 0, -5, NaN, 'abc', {}]) assert.equal(toSeconds(bad), 0);
});

test('history_lag: reproduces the real 126 "only the user message shows" case', () => {
  // 126 / 添加手机自动备份服务：库里只有第 1 轮（16 日），会话 17 日仍在更新
  const lag = computeHistoryLag({
    historyMode: 'paginated',
    latestTurnTs: 1797401869,
    updatedAt: 1797494782,
    updatedAtMs: 1797494782413,
  });
  assert.equal(lag.lagging, true);
});

test('history_lag: healthy threads and non-paginated threads are never flagged', () => {
  assert.equal(
    computeHistoryLag({ historyMode: 'paginated', latestTurnTs: 1000, updatedAt: 1005 }).lagging,
    false,
  );
  assert.equal(
    computeHistoryLag({ historyMode: 'full', latestTurnTs: 1, updatedAt: 9_999_999 }).lagging,
    false,
  );
  assert.equal(computeHistoryLag({}).lagging, false);
  assert.equal(computeHistoryLag().lagging, false);
});

test('history_lag: boundary is exactly LAG_SECONDS', () => {
  const base = 1_700_000_000;
  assert.equal(
    computeHistoryLag({ historyMode: 'paginated', latestTurnTs: base, updatedAt: base + LAG_SECONDS }).lagging,
    false,
  );
  assert.equal(
    computeHistoryLag({ historyMode: 'paginated', latestTurnTs: base, updatedAt: base + LAG_SECONDS + 1 }).lagging,
    true,
  );
});

test('history_lag: paginated thread with zero DB turns but a live session counts as lagging', () => {
  assert.equal(computeHistoryLag({ historyMode: 'paginated', latestTurnTs: null, updatedAt: 1_700_000_000 }).lagging, true);
  assert.equal(computeHistoryLag({ historyMode: 'paginated', latestTurnTs: null, updatedAt: 0 }).lagging, false);
});

test('history_lag: isLiveLagging requires lagging AND a very recent write', () => {
  const now = 1_700_000_000_000;
  const fresh = { lagging: true, updatedAtSec: now / 1000 - (LIVE_WINDOW_SECONDS - 1) };
  const stale = { lagging: true, updatedAtSec: now / 1000 - (LIVE_WINDOW_SECONDS + 1) };
  assert.equal(isLiveLagging(fresh, now), true);
  assert.equal(isLiveLagging(stale, now), false);
  assert.equal(isLiveLagging({ lagging: false, updatedAtSec: now / 1000 }, now), false);
  assert.equal(isLiveLagging(null, now), false);
  assert.equal(isLiveLagging({ lagging: true, updatedAtSec: 0 }, now), false);
});

test(`history_lag: randomized property check vs reference model (seed=${SEED}, 500 cases)`, () => {
  const rand = rng(SEED);
  const modes = ['paginated', 'full', 'legacy', null, undefined, ''];
  for (let i = 0; i < 500; i++) {
    const mode = modes[Math.floor(rand() * modes.length)];
    const updated = 1_600_000_000 + Math.floor(rand() * 200_000_000);
    const useMs = rand() < 0.5;
    const turnTs = rand() < 0.15 ? null : updated - Math.floor((rand() - 0.2) * 4 * LAG_SECONDS);
    const input = {
      historyMode: mode,
      latestTurnTs: turnTs === null ? null : rand() < 0.5 ? turnTs * 1000 : turnTs,
      updatedAt: updated,
      updatedAtMs: useMs ? updated * 1000 + Math.floor(rand() * 999) : null,
    };
    const got = computeHistoryLag(input);
    // 参考模型：独立实现一遍规则
    const upSec = useMs ? (updated * 1000 + (input.updatedAtMs - updated * 1000)) / 1000 : updated;
    let expected;
    if (mode !== 'paginated') expected = false;
    else if (turnTs === null) expected = upSec > 0;
    else expected = upSec - turnTs > LAG_SECONDS;
    assert.equal(got.lagging, expected, `seed=${SEED} case#${i} ${JSON.stringify(input)}`);
  }
});

test('history_lag: cursor store round-trips, isolates threads and never collides with DB ordinals', () => {
  const store = createCursorStore();
  const a = store.remember('thread-a', '{"c":"a1"}');
  const b = store.remember('thread-b', '{"c":"b1"}');
  assert.ok(a > 1_000_000_000 && b > a, 'tokens start above 1e9 and increase');
  assert.equal(store.resolve('thread-a', a), '{"c":"a1"}');
  assert.equal(store.resolve('thread-b', b), '{"c":"b1"}');
  assert.equal(store.resolve('thread-a', b), null, 'tokens are scoped per thread');
  assert.equal(store.resolve('thread-a', 12), null, 'DB ordinals never resolve as cursors');
  assert.equal(store.resolve('thread-a', String(a)), '{"c":"a1"}', 'string tokens from JSON still resolve');
  assert.equal(store.remember('thread-a', null), null);
  assert.equal(store.remember('thread-a', ''), null);
});

test('history_lag: cursor store evicts oldest entries beyond capacity', () => {
  const store = createCursorStore(5);
  const tokens = [];
  for (let i = 0; i < 12; i++) tokens.push(store.remember('t', `c${i}`));
  assert.equal(store.size, 5);
  assert.equal(store.resolve('t', tokens[0]), null);
  assert.equal(store.resolve('t', tokens[11]), 'c11');
});

test('history_lag: ttl loader dedupes concurrent calls and honors TTL with a fake clock', async () => {
  let clock = 0;
  let calls = 0;
  const load = createTtlLoader(
    async (key) => {
      calls++;
      await new Promise((r) => setTimeout(r, 5));
      return `${key}-v${calls}`;
    },
    { ttlMs: 1000, now: () => clock },
  );
  const [x, y, z] = await Promise.all([load('t'), load('t'), load('t')]);
  assert.equal(calls, 1, 'concurrent callers share one fetch');
  assert.deepEqual([x, y, z], ['t-v1', 't-v1', 't-v1']);
  clock = 999;
  assert.equal(await load('t'), 't-v1', 'still cached inside TTL');
  clock = 1001;
  assert.equal(await load('t'), 't-v2', 'refetched after TTL');
  assert.equal(await load('other'), 'other-v3', 'keys are independent');
});

test('history_lag: ttl loader serves stale data when the fetch fails, and null when nothing is cached', async () => {
  let clock = 0;
  let fail = false;
  const load = createTtlLoader(
    async () => {
      if (fail) throw new Error('app-server down');
      return 'good';
    },
    { ttlMs: 100, now: () => clock },
  );
  assert.equal(await load('t'), 'good');
  fail = true;
  clock = 500;
  assert.equal(await load('t'), 'good', 'stale value survives an outage');
  assert.equal(await load('never-loaded'), null, 'no cache + failure → null (caller falls back to DB)');
  fail = false;
  clock = 10_000;
  assert.equal(await load('never-loaded'), 'good', 'recovers once the service is back');
});

test('history_lag: ttlMs may depend on the key (active threads refresh faster)', async () => {
  let clock = 0;
  let calls = 0;
  const load = createTtlLoader(async () => ++calls, {
    ttlMs: (key) => (key === 'active' ? 100 : 10_000),
    now: () => clock,
  });
  await load('active');
  await load('idle');
  clock = 500;
  await load('active');
  await load('idle');
  assert.equal(calls, 3, 'only the active key was refreshed');
});

test('history_lag: LATEST_TURN_TS_SQL picks latest rollout_ordinal even after backward clock jump', () => {
  const db = new DatabaseSync(':memory:');
  db.exec(`
    CREATE TABLE thread_turns (
      thread_id TEXT NOT NULL,
      turn_id TEXT NOT NULL,
      rollout_ordinal INTEGER NOT NULL,
      started_at INTEGER,
      completed_at INTEGER
    );
  `);
  const insert = db.prepare(
    'INSERT INTO thread_turns (thread_id, turn_id, rollout_ordinal, started_at, completed_at) VALUES (?, ?, ?, ?, ?)',
  );
  // Reproduce 126 / 01a2d0b2: turn 2 has a higher wall-clock timestamp than later turns after clock stepped back 8h.
  insert.run('t1', 'turn-2', 290, 1798798423, 1798798701);
  insert.run('t1', 'turn-5', 855, 1798791135, 1798792364);
  insert.run('t1', 'turn-6', 1389, 1798792833, null);
  const ts = db.prepare(LATEST_TURN_TS_SQL).get('t1')?.ts;
  assert.equal(ts, 1798792833);
  assert.equal(
    computeHistoryLag({
      historyMode: 'paginated',
      latestTurnTs: ts,
      updatedAt: 1798794420,
    }).lagging,
    true,
  );
});
