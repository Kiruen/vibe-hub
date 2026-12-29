/**
 * Live Multi-Harness End-to-End Test Suite (10 major items)
 *
 * Gated behind RUN_LIVE_E2E=1 so routine CI stays fast and free.
 * Uses the dedicated isolated sandbox project C:\Projects\VibeHubTestSandbox.
 *
 * Models requested by user:
 *   - Antigravity (Gemini): gemini-4-hydrogen-low
 *   - Codex:                gpt-6-luna with reasoningEffort = 'high'
 *   - Gemini CLI:           auto (probed if available & logged in)
 *
 * Usage (from vibe-hub/bridge):
 *   $env:RUN_LIVE_E2E='1'; node --test test/live_harness_e2e.mjs
 */
import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { performance } from 'node:perf_hooks';
import WebSocket from 'ws';

const ENABLED = process.env.RUN_LIVE_E2E === '1';
const SANDBOX_CWD = process.env.VIBEHUB_TEST_SANDBOX || 'C:\\Projects\\VibeHubTestSandbox';
const BRIDGE_WS_BASE = process.env.VIBEHUB_TEST_BRIDGE_WS || 'ws://127.0.0.1:17880/ws';

function loadToken() {
  if (process.env.VIBEHUB_TEST_TOKEN) return process.env.VIBEHUB_TEST_TOKEN.trim();
  if (process.env.ACCESS_TOKEN) return process.env.ACCESS_TOKEN.trim();
  const envPath = join(import.meta.dirname, '..', '.env');
  if (!existsSync(envPath)) return '';
  const m = readFileSync(envPath, 'utf8').match(/^ACCESS_TOKEN=(.*)$/m);
  return m ? m[1].trim().replace(/^["']|["']$/g, '') : '';
}

function wsUrl() {
  const token = loadToken();
  return token ? `${BRIDGE_WS_BASE}?token=${encodeURIComponent(token)}` : BRIDGE_WS_BASE;
}

function openWs(timeoutMs = 150000) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl());
    let reqId = 0;
    const pending = new Map();
    const events = [];
    let resolved = false;

    const timer = setTimeout(() => {
      if (!resolved) reject(new Error('WS open timed out'));
      try { ws.close(); } catch {}
    }, timeoutMs);

    const request = (method, params = {}, reqTimeoutMs = 90000) =>
      new Promise((res, rej) => {
        const id = `e2e-${++reqId}`;
        const rt = setTimeout(() => {
          pending.delete(id);
          rej(new Error(`RPC ${method} timed out after ${reqTimeoutMs}ms`));
        }, reqTimeoutMs);
        pending.set(id, { res, rej, rt });
        ws.send(JSON.stringify({ type: 'request', id, method, params }));
      });

    ws.on('message', (raw) => {
      let msg;
      try { msg = JSON.parse(String(raw)); } catch { return; }
      events.push(msg);
      if (msg.type === 'snapshot' && !resolved) {
        resolved = true;
        resolve({
          ws,
          snapshot: msg,
          events,
          request,
          close: () => {
            clearTimeout(timer);
            try { ws.close(); } catch {}
          },
        });
      } else if (msg.type === 'response' && msg.id && pending.has(msg.id)) {
        const p = pending.get(msg.id);
        pending.delete(msg.id);
        clearTimeout(p.rt);
        if (msg.error) {
          p.rej(new Error(typeof msg.error === 'string' ? msg.error : (msg.error.message || JSON.stringify(msg.error))));
        } else {
          p.res(msg.result);
        }
      }
    });
    ws.on('error', (err) => {
      clearTimeout(timer);
      if (!resolved) reject(err);
    });
  });
}

async function waitForReply(request, threadId, expectSubstring, { timeoutMs = 90000, pollMs = 1500, minAssistantCount = 1 } = {}) {
  const t0 = performance.now();
  while (performance.now() - t0 < timeoutMs) {
    try {
      const read = await request('thread.read', { threadId }, 20000);
      const items = Array.isArray(read?.items)
        ? read.items
        : (Array.isArray(read?.thread?.items) ? read.thread.items : []);
      const assistantItems = items.filter((it) => it.kind === 'assistant' && String(it.text || '').trim().length > 0);
      const last = assistantItems.at(-1);
      if (assistantItems.length >= minAssistantCount && last && last.status !== 'streaming') {
        const txt = String(last.text || '');
        if (!expectSubstring || txt.includes(expectSubstring)) {
          return { items, last, assistantCount: assistantItems.length, elapsedMs: Math.round(performance.now() - t0) };
        }
      }
    } catch {
      // keep polling until timeout
    }
    await new Promise((r) => setTimeout(r, pollMs));
  }
  throw new Error(`Timed out waiting for completed assistant reply #${minAssistantCount} in ${threadId} (expected: ${expectSubstring || 'any'})`);
}

describe('Live Multi-Harness E2E Suite (10 items)', { skip: !ENABLED }, () => {
  let conn;
  let providersById = {};
  let agyThreadId = '';
  let codexThreadId = '';

  test('E2E-01. Sandbox repo exists and live Bridge snapshot + providers.list succeed', async () => {
    assert.ok(existsSync(join(SANDBOX_CWD, '.git')), `Sandbox missing git repo at ${SANDBOX_CWD}`);
    conn = await openWs(240000);
    const pRes = await conn.request('providers.list', {}, 30000);
    providersById = Object.fromEntries((pRes.providers || []).map((p) => [p.id, p]));
    assert.ok(providersById.antigravity?.models?.length, 'antigravity models missing');
    assert.ok(providersById.codex?.models?.length, 'codex models missing');
    console.log('[E2E-01] providers:', Object.keys(providersById).join(', '));
  });

  test('E2E-02. Target models exist: gemini-4-hydrogen-low & gpt-6-luna (high)', () => {
    const agyModels = providersById.antigravity?.models || [];
    const codexModels = providersById.codex?.models || [];
    const hLow = agyModels.find((m) => m.slug === 'gemini-4-hydrogen-low');
    const luna = codexModels.find((m) => m.slug === 'gpt-6-luna');
    assert.ok(hLow, `gemini-4-hydrogen-low not found in antigravity: ${agyModels.map((m) => m.slug).slice(0, 8).join(', ')}`);
    assert.ok(luna, `gpt-6-luna not found in codex: ${codexModels.map((m) => m.slug).slice(0, 8).join(', ')}`);
    assert.ok((luna.efforts || []).includes('high'), `gpt-6-luna missing high effort: ${JSON.stringify(luna.efforts)}`);
    console.log('[E2E-02] verified gemini-4-hydrogen-low and gpt-6-luna (efforts:', luna.efforts, ')');
  });

  test('E2E-03. Antigravity (gemini-4-hydrogen-low): thread.start + reply in sandbox', async () => {
    const t0 = performance.now();
    const started = await conn.request('thread.start', {
      provider: 'antigravity',
      model: 'gemini-4-hydrogen-low',
      cwd: SANDBOX_CWD,
      text: 'This is an automated VibeHub E2E test. Reply with exactly: AGY_E2E_OK_42',
    }, 60000);
    agyThreadId = started?.threadId || started?.id || started?.thread?.id || '';
    assert.ok(agyThreadId, `missing agyThreadId: ${JSON.stringify(started)}`);
    const res = await waitForReply(conn.request, agyThreadId, 'AGY_E2E_OK_42', { timeoutMs: 90000, minAssistantCount: 2 });
    console.log(`[E2E-03] AGY thread=${agyThreadId} total=${Math.round(performance.now() - t0)}ms reply="${res.last.text.trim().slice(0, 80)}"`);
    assert.ok(res.last.text.includes('AGY_E2E_OK_42'));
  });

  test('E2E-04. Antigravity multi-turn follow-up remembers previous token', async () => {
    assert.ok(agyThreadId, 'requires E2E-03');
    const t0 = performance.now();
    await conn.request('thread.send', {
      threadId: agyThreadId,
      provider: 'antigravity',
      model: 'gemini-4-hydrogen-low',
      text: 'Repeat only the exact code you replied with in the previous message, nothing else.',
    }, 60000);
    const res = await waitForReply(conn.request, agyThreadId, 'AGY_E2E_OK_42', { timeoutMs: 90000, minAssistantCount: 2 });
    console.log(`[E2E-04] AGY turn2 total=${Math.round(performance.now() - t0)}ms reply="${res.last.text.trim().slice(0, 80)}"`);
    assert.ok(res.last.text.includes('AGY_E2E_OK_42'));
  });

  test('E2E-05. Antigravity thread.details returns valid stats & sandbox repo', async () => {
    assert.ok(agyThreadId, 'requires E2E-03');
    const d = await conn.request('thread.details', { threadId: agyThreadId, force: true }, 20000);
    assert.equal(d.threadId, agyThreadId);
    assert.ok((d.stats?.messages ?? 0) >= 2, `expected >=2 messages, got ${JSON.stringify(d.stats)}`);
    assert.ok(Array.isArray(d.repos));
    console.log('[E2E-05] AGY details stats:', JSON.stringify(d.stats), 'repos:', d.repos.map((r) => r.name));
  });

  test('E2E-06. Codex (gpt-6-luna, high): thread.start + reply in sandbox', async () => {
    const t0 = performance.now();
    const started = await conn.request('thread.start', {
      provider: 'codex',
      model: 'gpt-6-luna',
      reasoningEffort: 'high',
      cwd: SANDBOX_CWD,
      text: 'This is an automated VibeHub E2E test. Reply with exactly: CODEX_E2E_OK_99',
    }, 60000);
    codexThreadId = started?.threadId || started?.id || started?.thread?.id || '';
    assert.ok(codexThreadId, `missing codexThreadId: ${JSON.stringify(started)}`);
    const res = await waitForReply(conn.request, codexThreadId, 'CODEX_E2E_OK_99', { timeoutMs: 90000, minAssistantCount: 2 });
    console.log(`[E2E-06] CODEX thread=${codexThreadId} total=${Math.round(performance.now() - t0)}ms reply="${res.last.text.trim().slice(0, 80)}"`);
    assert.ok(res.last.text.includes('CODEX_E2E_OK_99'));
  });

  test('E2E-07. Codex multi-turn follow-up remembers previous token', async () => {
    assert.ok(codexThreadId, 'requires E2E-06');
    const t0 = performance.now();
    await conn.request('thread.send', {
      threadId: codexThreadId,
      provider: 'codex',
      model: 'gpt-6-luna',
      reasoningEffort: 'high',
      text: 'What exact code did you reply with in the previous message? Reply with only that code.',
    }, 60000);
    const res = await waitForReply(conn.request, codexThreadId, 'CODEX_E2E_OK_99', { timeoutMs: 90000, minAssistantCount: 2 });
    console.log(`[E2E-07] CODEX turn2 total=${Math.round(performance.now() - t0)}ms reply="${res.last.text.trim().slice(0, 80)}"`);
    assert.ok(res.last.text.includes('CODEX_E2E_OK_99'));
  });

  test('E2E-08. Codex thread.details returns stats, contextUsage, and sandbox repo', async () => {
    assert.ok(codexThreadId, 'requires E2E-06');
    const d = await conn.request('thread.details', { threadId: codexThreadId, force: true }, 20000);
    assert.equal(d.threadId, codexThreadId);
    assert.ok((d.stats?.messages ?? 0) >= 2, `expected >=2 messages, got ${JSON.stringify(d.stats)}`);
    assert.ok(Array.isArray(d.repos));
    console.log('[E2E-08] CODEX details stats:', JSON.stringify(d.stats), 'ctx:', d.contextUsage?.percent, 'repos:', d.repos.map((r) => r.name));
  });

  test('E2E-09. Gemini CLI probe (runs only if available & loggedIn)', async (t) => {
    const gcli = providersById['gemini-cli'];
    if (!gcli?.available || !gcli?.loggedIn) {
      return t.skip(`gemini-cli not logged in (available=${gcli?.available}, loggedIn=${gcli?.loggedIn})`);
    }
    const t0 = performance.now();
    const started = await conn.request('thread.start', {
      provider: 'gemini-cli',
      model: gcli.models?.[0]?.slug || 'auto',
      cwd: SANDBOX_CWD,
      text: 'Reply with exactly: GCLI_E2E_OK_77',
    }, 60000);
    const gid = started?.threadId || started?.id || started?.thread?.id || '';
    assert.ok(gid);
    const res = await waitForReply(conn.request, gid, 'GCLI_E2E_OK_77', { timeoutMs: 90000 });
    console.log(`[E2E-09] GCLI thread=${gid} total=${Math.round(performance.now() - t0)}ms reply="${res.last.text.trim().slice(0, 80)}"`);
    assert.ok(res.last.text.includes('GCLI_E2E_OK_77'));
  });

  test('E2E-10. Negative tests: idle interrupt & missing thread read fail gracefully', async () => {
    await assert.rejects(() => conn.request('thread.read', { threadId: 'codex-nonexistent-000000' }, 10000));
    try {
      await conn.request('thread.interrupt', { threadId: codexThreadId || 'nonexistent' }, 10000);
    } catch {
      // Expected if idle/unsupported
    }
    conn?.close();
  });
});
