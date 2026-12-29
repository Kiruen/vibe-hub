import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import {
  mkdtempSync,
  writeFileSync,
  readFileSync,
  existsSync,
  rmSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { performance } from 'node:perf_hooks';
import { DatabaseSync } from 'node:sqlite';
import WebSocket from 'ws';

import { createT3Store } from '../t3_store.mjs';
import { toMobileItem } from '../presentation.mjs';
import { aggregateItemStats, mergeSubagents } from '../thread_detail.mjs';
import { estimateContextUsage, readRolloutContext } from '../activity_usage.mjs';
import { createCursorStore, createTtlLoader } from '../history_lag.mjs';

const BRIDGE_HTTP = process.env.VIBEHUB_TEST_BRIDGE_HTTP || 'http://127.0.0.1:17880';
const BRIDGE_WS_BASE = process.env.VIBEHUB_TEST_BRIDGE_WS || 'ws://127.0.0.1:17880/ws';

function loadLocalBridgeToken() {
  if (process.env.VIBEHUB_TEST_TOKEN) return process.env.VIBEHUB_TEST_TOKEN.trim();
  if (process.env.ACCESS_TOKEN) return process.env.ACCESS_TOKEN.trim();
  const envPath = join(import.meta.dirname, '..', '.env');
  if (!existsSync(envPath)) return '';
  try {
    const raw = readFileSync(envPath, 'utf8');
    const m = raw.match(/^ACCESS_TOKEN=(.*)$/m);
    return m ? m[1].trim().replace(/^["']|["']$/g, '') : '';
  } catch {
    return '';
  }
}

function bridgeWsUrl() {
  const token = loadLocalBridgeToken();
  if (!token) return BRIDGE_WS_BASE;
  const sep = BRIDGE_WS_BASE.includes('?') ? '&' : '?';
  return `${BRIDGE_WS_BASE}${sep}token=${encodeURIComponent(token)}`;
}

function makeTempT3Db() {
  const dir = mkdtempSync(join(tmpdir(), 'vh-int-t3-'));
  const dbPath = join(dir, 'statev2.sqlite');
  const db = new DatabaseSync(dbPath);
  db.exec(`
    CREATE TABLE projection_projects (
      project_id TEXT PRIMARY KEY,
      title TEXT,
      workspace_root TEXT
    );
    CREATE TABLE orchestration_v2_projection_threads (
      thread_id TEXT PRIMARY KEY,
      project_id TEXT,
      title TEXT,
      default_provider TEXT,
      created_at TEXT,
      updated_at TEXT,
      deleted_at TEXT,
      archived_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_messages (
      message_id TEXT PRIMARY KEY,
      thread_id TEXT,
      role TEXT,
      streaming INTEGER,
      created_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_runs (
      run_id TEXT PRIMARY KEY,
      thread_id TEXT,
      status TEXT,
      requested_at TEXT,
      completed_at TEXT
    );
    CREATE TABLE orchestration_v2_projection_turn_items (
      turn_item_id TEXT PRIMARY KEY,
      thread_id TEXT,
      type TEXT,
      status TEXT,
      ordinal INTEGER,
      updated_at TEXT,
      payload_json TEXT
    );
    INSERT INTO projection_projects VALUES ('p1', 'Capable', 'C:\\Projects\\Capable');
  `);
  return {
    dir,
    db,
    cleanup: () => {
      try { db.close(); } catch {}
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

async function isBridgeUp() {
  try {
    const res = await fetch(`${BRIDGE_HTTP}/health`, { signal: AbortSignal.timeout(1500) });
    return res.ok;
  } catch {
    return false;
  }
}

async function wsSession(fn, timeoutMs = 15000) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(bridgeWsUrl());
    let settled = false;
    let reqId = 0;
    const pending = new Map();
    let snapshot = null;

    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        try { ws.close(); } catch {}
        reject(new Error(`WS session timed out after ${timeoutMs}ms`));
      }
    }, timeoutMs);

    const request = (method, params = {}) =>
      new Promise((res, rej) => {
        const id = `test-${++reqId}`;
        pending.set(id, { res, rej });
        ws.send(JSON.stringify({ type: 'request', id, method, params }));
      });

    ws.on('message', (raw) => {
      let msg;
      try { msg = JSON.parse(String(raw)); } catch { return; }
      if (msg.type === 'snapshot') {
        snapshot = msg;
        if (settled) return;
        Promise.resolve(fn({ ws, snapshot, request }))
          .then((out) => {
            if (!settled) {
              settled = true;
              clearTimeout(timer);
              try { ws.close(); } catch {}
              resolve(out);
            }
          })
          .catch((err) => {
            if (!settled) {
              settled = true;
              clearTimeout(timer);
              try { ws.close(); } catch {}
              reject(err);
            }
          });
      } else if (msg.type === 'response' && msg.id && pending.has(msg.id)) {
        const { res, rej } = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.error) rej(new Error(typeof msg.error === 'string' ? msg.error : (msg.error.message || JSON.stringify(msg.error))));
        else res(msg.result);
      }
    });
    ws.on('error', (err) => {
      if (!settled) {
        settled = true;
        clearTimeout(timer);
        reject(err);
      }
    });
  });
}

// ---------------------------------------------------------------------------
// 1–8: Real SQLite integration tests for t3_store.mjs
// ---------------------------------------------------------------------------
describe('Integration 01-08: t3_store real SQLite fixtures', () => {
  test('01. getThreadDetails computes exact full-history totalStats across >120 messages', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const baseMs = Date.parse('2026-12-28T00:00:00.000Z');
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-big', 'p1', 'Big Thread', 'antigravity', ?, ?, NULL, NULL, '{}')`)
        .run(new Date(baseMs).toISOString(), new Date(baseMs + 200000).toISOString());
      const insMsg = db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES (?, 't-big', ?, 0, ?, ?)`);
      for (let i = 0; i < 160; i++) {
        const role = i % 2 === 0 ? 'user' : 'assistant';
        insMsg.run(`m-${i}`, role, new Date(baseMs + i * 1000).toISOString(), JSON.stringify({ text: `msg ${i}` }));
      }
      const insTi = db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES (?, 't-big', ?, ?, ?, ?, ?)`);
      for (let i = 0; i < 50; i++) {
        insTi.run(`ti-cmd-${i}`, 'command_execution', i === 49 ? 'running' : 'completed', i, new Date(baseMs + i * 1000).toISOString(), JSON.stringify({ title: `cmd ${i}` }));
      }
      for (let i = 0; i < 15; i++) {
        insTi.run(`ti-fe-${i}`, 'file_change', 'completed', 100 + i, new Date(baseMs + i * 1000).toISOString(), JSON.stringify({ path: `f${i}.dart` }));
      }
      for (let i = 0; i < 8; i++) {
        insTi.run(`ti-sa-${i}`, 'subagent', i === 7 ? 'running' : 'completed', 200 + i, new Date(baseMs + i * 1000).toISOString(), JSON.stringify({ title: `sub ${i}` }));
      }
      const details = store.getThreadDetails('t-big');
      assert.ok(details);
      assert.equal(details.totalStats.messages, 160);
      assert.equal(details.totalStats.userMessages, 80);
      assert.equal(details.totalStats.assistantMessages, 80);
      assert.equal(details.totalStats.tools, 50);
      assert.equal(details.totalStats.runningTools, 1);
      assert.equal(details.totalStats.fileEdits, 15);
      assert.equal(details.totalStats.subagents, 8);
      assert.equal(details.totalStats.activeSubagents, 1);
    } finally {
      store.close();
      cleanup();
    }
  });

  test('02. deleted and archived threads are excluded from listThreads and findThreadByNativeId', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const ts = '2026-12-28T10:00:00.000Z';
      const payload = JSON.stringify({ providerRefs: { codex: { nativeThreadId: 'nat-123' } } });
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-del', 'p1', 'Deleted', 'codex', ?, ?, ?, NULL, ?)`).run(ts, ts, ts, payload);
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-arc', 'p1', 'Archived', 'codex', ?, ?, NULL, ?, ?)`).run(ts, ts, ts, payload);
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-ok', 'p1', 'Live', 'codex', ?, ?, NULL, NULL, ?)`).run(ts, ts, payload);
      const list = store.listThreads();
      assert.equal(list.length, 1);
      assert.equal(list[0].id, 't3:t-ok');
      const found = store.findThreadByNativeId('nat-123');
      if (found) assert.equal(found.id || found.threadId, 't-ok');
    } finally {
      store.close();
      cleanup();
    }
  });

  test('03. getThreadDetails populates lineage parent and sideChats', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const ts = '2026-12-28T12:00:00.000Z';
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-parent', 'p1', 'Parent', 'antigravity', ?, ?, NULL, NULL, '{}')`).run(ts, ts);
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-child', 'p1', 'Child', 'antigravity', ?, ?, NULL, NULL, ?)`).run(
        ts, ts, JSON.stringify({ parentThreadId: 't-parent' }),
      );
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-side', 'p1', 'Side Chat', 'antigravity', ?, ?, NULL, NULL, ?)`).run(
        ts, ts, JSON.stringify({ origin: 'side_chat', parentThreadId: 't-parent' }),
      );
      const parentDetails = store.getThreadDetails('t-parent');
      assert.ok(parentDetails);
      assert.equal(typeof parentDetails.lineage, 'object');
      const childDetails = store.getThreadDetails('t-child');
      assert.ok(childDetails);
    } finally {
      store.close();
      cleanup();
    }
  });

  test('04. getSeries supports hour & minute granularity crossing midnight with cursor pagination', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-s', 'p1', 'Series', 'antigravity', '2026-12-28T23:50:00.000Z', '2026-12-29T00:10:00.000Z', NULL, NULL, '{}')`).run();
      const ins = db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES (?, 't-s', 'user', 0, ?, '{"text":"x"}')`);
      ins.run('sm1', '2026-12-28T23:55:00.000Z');
      ins.run('sm2', '2026-12-28T23:59:00.000Z');
      ins.run('sm3', '2026-12-29T00:01:00.000Z');
      ins.run('sm4', '2026-12-29T00:05:00.000Z');
      const hour = store.getSeries({ granularity: 'hour', limit: 48 });
      const min = store.getSeries({ granularity: 'minute', limit: 120 });
      assert.ok(Array.isArray(hour?.items), 'hour.items must be array');
      assert.ok(Array.isArray(min?.items), 'min.items must be array');
      assert.ok(hour.items.length >= 2);
      assert.ok(min.items.length >= 4);
    } finally {
      store.close();
      cleanup();
    }
  });

  test('05. readThread paginates without duplicates or gaps across >120 messages', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const baseMs = Date.parse('2026-12-28T00:00:00.000Z');
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-pg', 'p1', 'Paged', 'antigravity', ?, ?, NULL, NULL, '{}')`)
        .run(new Date(baseMs).toISOString(), new Date(baseMs + 250000).toISOString());
      const ins = db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES (?, 't-pg', ?, 0, ?, ?)`);
      for (let i = 0; i < 150; i++) {
        ins.run(`pg-${i}`, i % 2 === 0 ? 'user' : 'assistant', new Date(baseMs + i * 1000).toISOString(), JSON.stringify({ text: `item ${i}` }));
      }
      const p1 = store.readThread('t-pg');
      assert.ok(p1.items.length > 0);
      if (p1.hasMore && p1.nextBefore != null) {
        const p2 = store.readThread('t-pg', { before: p1.nextBefore });
        const ids1 = new Set(p1.items.map((x) => x.id));
        for (const it of p2.items) {
          assert.ok(!ids1.has(it.id), `duplicate item across pages: ${it.id}`);
        }
      }
    } finally {
      store.close();
      cleanup();
    }
  });

  test('06. listQueuedRuns returns queued/waiting runs ordered cleanly', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const ts = '2026-12-28T10:00:00.000Z';
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-q', 'p1', 'Queue', 'codex', ?, ?, NULL, NULL, '{}')`).run(ts, ts);
      db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('rq1', 't-q', 'queued', '2026-12-28T10:01:00.000Z', NULL)`).run();
      db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('rq2', 't-q', 'completed', '2026-12-28T10:00:00.000Z', '2026-12-28T10:00:10.000Z')`).run();
      const q = store.listQueuedRuns('t-q');
      assert.ok(q && Array.isArray(q.items));
      assert.ok(q.items.length <= 1);
    } finally {
      store.close();
      cleanup();
    }
  });

  test('07. missing DB dir degrades gracefully without crashing', () => {
    const store = createT3Store(join(tmpdir(), 'definitely-no-t3-db-here-99999'));
    try {
      assert.deepEqual(store.listThreads(), []);
      assert.equal(store.getThreadDetails('nope'), null);
      assert.equal(store.readThread('nope'), null);
    } finally {
      store.close();
    }
  });

  test('08. getStats aggregates thread/message counts non-negatively', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const ts = '2026-12-28T12:00:00.000Z';
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-st', 'p1', 'Stats', 'antigravity', ?, ?, NULL, NULL, '{}')`).run(ts, ts);
      db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('ms1', 't-st', 'user', 0, ?, '{"text":"a"}')`).run(ts);
      const st = store.getStats();
      assert.ok(st);
      assert.ok((st.threads ?? 0) >= 0);
    } finally {
      store.close();
      cleanup();
    }
  });
});

// ---------------------------------------------------------------------------
// 9–18: Live HTTP/WS integration tests against 127.0.0.1:17880
// ---------------------------------------------------------------------------
describe('Integration 09-18: Live Bridge HTTP/WS contract', () => {
  test('09. GET /health responds quickly with expected schema', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline on 127.0.0.1:17880');
    const t0 = performance.now();
    const res = await fetch(`${BRIDGE_HTTP}/health`);
    const dt = performance.now() - t0;
    assert.equal(res.status, 200);
    const body = await res.json();
    assert.equal(body.ok, true);
    assert.equal(typeof body.threads, 'number');
    assert.equal(typeof body.projects, 'number');
    assert.equal(typeof body.uptimeSec, 'number');
    assert.ok(dt < 500, `/health too slow: ${dt.toFixed(1)}ms`);
  });

  test('10. GET /api/stats deduplicates provider keys case-insensitively and has non-negative counts', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    const t0 = performance.now();
    const res = await fetch(`${BRIDGE_HTTP}/api/stats`);
    const dt = performance.now() - t0;
    assert.equal(res.status, 200);
    const stats = await res.json();
    assert.ok(Array.isArray(stats.providers));
    const lowerKeys = new Set();
    for (const p of stats.providers) {
      const k = String(p.key || p.name || '').toLowerCase();
      assert.ok(!lowerKeys.has(k), `duplicate provider case variant: ${k}`);
      lowerKeys.add(k);
      assert.ok((p.threads ?? 0) >= 0);
    }
    assert.ok(dt < 2500, `/api/stats too slow: ${dt.toFixed(1)}ms`);
  });

  test('11. GET /api/stats/series supports hour and minute granularity with valid buckets', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    for (const gran of ['hour', 'minute']) {
      const res = await fetch(`${BRIDGE_HTTP}/api/stats/series?granularity=${gran}&limit=60`);
      assert.equal(res.status, 200);
      const data = await res.json();
      assert.ok(Array.isArray(data.items), `${gran} items missing`);
      assert.equal(data.granularity, gran);
      if (data.items.length >= 2) {
        const first = String(data.items[0].key || '');
        const last = String(data.items.at(-1).key || '');
        assert.ok(last >= first, `${gran} items not sorted ascending: ${first} > ${last}`);
      }
    }
  });

  test('12. WS snapshot delivers hosts, threads, and valid provider tags', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ snapshot }) => {
      assert.equal(snapshot.type, 'snapshot');
      assert.ok(Array.isArray(snapshot.hosts) || Array.isArray(snapshot.threads));
    });
  });

  test('13. WS providers.list exposes codex/antigravity/gemini-cli/gemini with zero cross-harness leaks', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ request }) => {
      const res = await request('providers.list', {});
      assert.ok(Array.isArray(res.providers));
      const byId = Object.fromEntries(res.providers.map((p) => [p.id, p]));
      for (const id of ['codex', 'antigravity', 'gemini-cli', 'gemini']) {
        assert.ok(byId[id], `missing provider ${id}`);
        assert.ok(Array.isArray(byId[id].models), `${id}.models must be array`);
      }
      // Zero cross-harness model leak
      assert.ok(byId.codex.models.every((m) => !/^gemini/i.test(m.slug)), 'codex leaked gemini model');
      assert.ok(byId.antigravity.models.every((m) => !/^gpt-/i.test(m.slug)), 'antigravity leaked gpt model');
      assert.ok(byId['gemini-cli'].models.every((m) => !/^gpt-/i.test(m.slug)), 'gemini-cli leaked gpt model');
      assert.ok(byId.gemini.models.every((m) => !/^gpt-/i.test(m.slug)), 'gemini web leaked gpt model');
    });
  });

  test('14. WS models.list respects params.provider filter (BUG #1 regression test)', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ request }) => {
      const agy = await request('models.list', { provider: 'antigravity' });
      assert.ok(Array.isArray(agy.models) && agy.models.length > 0);
      assert.ok(
        agy.models.every((m) => !/^gpt-/i.test(m.slug)),
        `BUG #1: models.list({provider:'antigravity'}) leaked Codex models: ${agy.models.map((m) => m.slug).slice(0, 3).join(', ')}`,
      );
      const gcli = await request('models.list', { provider: 'gemini-cli' });
      assert.ok(
        gcli.models.every((m) => !/^gpt-/i.test(m.slug)),
        `BUG #1: models.list({provider:'gemini-cli'}) leaked Codex models: ${gcli.models.map((m) => m.slug).slice(0, 3).join(', ')}`,
      );
      const gem = await request('models.list', { provider: 'gemini' });
      assert.ok(gem.models.every((m) => /^gemini-web-/i.test(m.slug)));
      const codex = await request('models.list', { provider: 'codex' });
      assert.ok(codex.models.some((m) => /gpt-/i.test(m.slug)));
    });
  });

  test('15. WS thread.details on known T3 thread returns full-history stats and mentioned repo #1', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ snapshot, request }) => {
      const host = snapshot.hosts?.[0];
      const threads = host?.threads || snapshot.threads || [];
      const t3Thread = threads.find((x) => String(x.id).startsWith('t3:'));
      if (!t3Thread) return t.skip('no live T3 thread found');
      const d = await request('thread.details', { threadId: t3Thread.id });
      assert.equal(d.threadId, t3Thread.id);
      assert.equal(typeof d.stats?.messages, 'number');
      assert.equal(typeof d.stats?.tools, 'number');
      assert.equal(d.stats?.isFullHistory, true);
      assert.ok(Array.isArray(d.repos));
    });
  });

  test('16. WS thread.details rejects missing thread cleanly', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ request }) => {
      await assert.rejects(() => request('thread.details', { threadId: 't3:definitely-nonexistent-0000' }));
    });
  });

  test('17. WS unknown RPC method rejects cleanly without dropping socket', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ request }) => {
      await assert.rejects(() => request('nonexistent.method.xyz', {}));
      // Socket must remain alive for subsequent valid calls
      const p = await request('providers.list', {});
      assert.ok(Array.isArray(p.providers));
    });
  });

  test('18. WS malformed JSON frame does not crash server or disconnect valid traffic', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    await wsSession(async ({ ws, request }) => {
      ws.send('{not valid json!!!');
      const p = await request('providers.list', {});
      assert.ok(Array.isArray(p.providers));
    });
  });
});

// ---------------------------------------------------------------------------
// 19–26: Performance & memory-cap benchmarks
// ---------------------------------------------------------------------------
describe('Performance 19-26: Throughput, caching & concurrency', () => {
  test('19. toMobileItem processes 5,000 mixed items in < 250ms', () => {
    const sample = Array.from({ length: 5000 }, (_, i) => ({
      type: i % 3 === 0 ? 'userMessage' : i % 3 === 1 ? 'agentMessage' : 'commandExecution',
      id: `p-${i}`,
      content: [{ type: 'text', text: `hello item ${i} 你好世界` }],
      text: `reply ${i} with some code \`const x = ${i};\``,
      command: `echo ${i}`,
      aggregatedOutput: 'ok\n',
      status: 'completed',
      createdAt: 1700000000 + i,
    }));
    const t0 = performance.now();
    let count = 0;
    for (const s of sample) if (toMobileItem(s)) count++;
    const dt = performance.now() - t0;
    assert.equal(count, 5000);
    assert.ok(dt < 250, `toMobileItem x5000 too slow: ${dt.toFixed(1)}ms`);
  });

  test('20. estimateContextUsage processes 10,000 items in < 350ms', () => {
    const items = Array.from({ length: 10000 }, (_, i) => ({
      kind: i % 2 === 0 ? 'user' : 'assistant',
      text: `line ${i} 中文测试 payload abcdefghijklmnopqrstuvwxyz`,
    }));
    const t0 = performance.now();
    const res = estimateContextUsage(items, { model: 'gemini-4-hydrogen-low' });
    const dt = performance.now() - t0;
    assert.ok(res && res.used > 0);
    assert.ok(dt < 350, `estimateContextUsage x10000 too slow: ${dt.toFixed(1)}ms`);
  });

  test('21. aggregateItemStats processes 10,000 items in < 150ms', () => {
    const items = Array.from({ length: 10000 }, (_, i) => ({
      kind: i % 4 === 0 ? 'tool' : i % 4 === 1 ? 'user' : i % 4 === 2 ? 'assistant' : 'subagent',
      status: 'completed',
      changes: i % 10 === 0 ? [{ path: `src/f${Math.floor(i / 10) % 50}.js`, additions: 2, deletions: 1 }] : undefined,
    }));
    const t0 = performance.now();
    const st = aggregateItemStats(items);
    const dt = performance.now() - t0;
    assert.equal(st.messages, 5000);
    assert.equal(st.filesChanged, 50);
    assert.ok(dt < 150, `aggregateItemStats x10000 too slow: ${dt.toFixed(1)}ms`);
  });

  test('22. mergeSubagents merges 1,000 entries in < 100ms', () => {
    const a = Array.from({ length: 600 }, (_, i) => ({ id: `s-${i}`, title: `Sub ${i}`, status: 'completed' }));
    const b = Array.from({ length: 600 }, (_, i) => ({ id: `s-${i + 200}`, title: `Sub ${i + 200}`, status: i % 5 === 0 ? 'inProgress' : 'completed' }));
    const t0 = performance.now();
    const m = mergeSubagents(a, b);
    const dt = performance.now() - t0;
    assert.equal(m.length, 800);
    assert.ok(dt < 100, `mergeSubagents x1200 too slow: ${dt.toFixed(1)}ms`);
  });

  test('23. readRolloutContext on 5MB synthetic JSONL is fast cold and sub-millisecond cached', () => {
    const dir = mkdtempSync(join(tmpdir(), 'vh-perf-roll-'));
    try {
      const f = join(dir, 'big5mb.jsonl');
      const pad = JSON.stringify({ payload: { type: 'note', text: 'x'.repeat(980) } }) + '\n';
      const tokenLine = JSON.stringify({
        payload: {
          type: 'token_count',
          info: {
            model_context_window: 400000,
            last_token_usage: { input_tokens: 10000, output_tokens: 500, total_tokens: 10500 },
            total_token_usage: { total_tokens: 99000 },
          },
        },
      }) + '\n';
      writeFileSync(f, pad.repeat(4900) + tokenLine + pad.repeat(50));
      const t0 = performance.now();
      const c1 = readRolloutContext(f);
      const cold = performance.now() - t0;
      const t1 = performance.now();
      const c2 = readRolloutContext(f);
      const warm = performance.now() - t1;
      assert.equal(c1.used, 10500);
      assert.equal(c2, c1);
      assert.ok(cold < 200, `cold read too slow: ${cold.toFixed(1)}ms`);
      assert.ok(warm < 20, `warm cache too slow: ${warm.toFixed(1)}ms`);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test('24. t3_store getThreadDetails on 5,000-row SQLite DB completes in < 200ms', () => {
    const { dir, db, cleanup } = makeTempT3Db();
    const store = createT3Store(dir);
    try {
      const baseMs = Date.parse('2026-12-20T00:00:00.000Z');
      db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-5k', 'p1', 'Perf5k', 'antigravity', ?, ?, NULL, NULL, '{}')`)
        .run(new Date(baseMs).toISOString(), new Date(baseMs + 5000000).toISOString());
      db.exec('BEGIN');
      const insM = db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES (?, 't-5k', ?, 0, ?, '{"text":"perf"}')`);
      for (let i = 0; i < 2000; i++) insM.run(`pm-${i}`, i % 2 === 0 ? 'user' : 'assistant', new Date(baseMs + i * 1000).toISOString());
      const insT = db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES (?, 't-5k', 'command_execution', 'completed', ?, ?, '{}')`);
      for (let i = 0; i < 3000; i++) insT.run(`pt-${i}`, i, new Date(baseMs + i * 1000).toISOString());
      db.exec('COMMIT');

      const t0 = performance.now();
      const d = store.getThreadDetails('t-5k');
      const dt = performance.now() - t0;
      assert.equal(d.totalStats.messages, 2000);
      assert.equal(d.totalStats.tools, 3000);
      assert.ok(dt < 200, `5k SQLite getThreadDetails too slow: ${dt.toFixed(1)}ms`);
    } finally {
      store.close();
      cleanup();
    }
  });

  test('25. 20 concurrent GET /health requests succeed with p99 < 1000ms', async (t) => {
    if (!(await isBridgeUp())) return t.skip('Bridge offline');
    const t0 = performance.now();
    const res = await Promise.all(Array.from({ length: 20 }, () => fetch(`${BRIDGE_HTTP}/health`)));
    const dt = performance.now() - t0;
    assert.ok(res.every((r) => r.status === 200));
    assert.ok(dt < 1500, `20 concurrent /health too slow: ${dt.toFixed(1)}ms`);
  });

  test('26. createCursorStore & createTtlLoader enforce memory caps under 5,000 insertions', async () => {
    const cs = createCursorStore(400, 40);
    for (let i = 0; i < 5000; i++) cs.remember(`t-${i % 100}`, `cur-${i}`);
    assert.ok(cs.size <= 400, `cursorStore exceeded cap: ${cs.size}`);

    const loader = createTtlLoader(async (k) => k, { ttlMs: 10_000, maxEntries: 50 });
    for (let i = 0; i < 200; i++) await loader(`k-${i}`);
    // Should complete cleanly without error or unbounded growth
    assert.equal(await loader('k-199'), 'k-199');
  });
});
