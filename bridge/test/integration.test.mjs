import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const BASE = 'http://127.0.0.1:17880';
const ENV_PATH = join(import.meta.dirname, '..', '.env');

async function getLiveContext(t) {
  let health;
  try {
    const r = await fetch(`${BASE}/health`);
    health = await r.json();
  } catch {
    t.skip('Local bridge not running on 127.0.0.1:17880');
    return null;
  }
  if (!existsSync(ENV_PATH)) {
    t.skip('bridge/.env not found');
    return null;
  }
  const token = readFileSync(ENV_PATH, 'utf8').match(/^ACCESS_TOKEN=(.+)$/m)?.[1]?.trim() || '';
  if (!token) {
    t.skip('ACCESS_TOKEN missing in bridge/.env');
    return null;
  }
  const { WebSocket } = await import('../node_modules/ws/wrapper.mjs');
  return { health, token, WebSocket };
}

async function openWs(WebSocket, token) {
  const ws = new WebSocket(`ws://127.0.0.1:17880/ws?token=${encodeURIComponent(token)}`);
  const initialMessages = [];
  await new Promise((res, rej) => {
    const timer = setTimeout(() => rej(new Error('ws open timeout')), 5000);
    ws.on('message', (raw) => {
      try { initialMessages.push(JSON.parse(raw.toString())); } catch {}
    });
    ws.once('open', () => { clearTimeout(timer); res(); });
    ws.once('error', (e) => { clearTimeout(timer); rej(e); });
  });
  return { ws, initialMessages };
}

function rpc(ws, id, method, params = {}, timeoutMs = 10000) {
  return new Promise((res, rej) => {
    const timer = setTimeout(() => rej(new Error(`RPC ${method} timeout`)), timeoutMs);
    const handler = (raw) => {
      const m = JSON.parse(raw.toString());
      if (m.type === 'response' && m.id === id) {
        clearTimeout(timer);
        ws.off('message', handler);
        res(m);
      }
    };
    ws.on('message', handler);
    ws.send(JSON.stringify({ type: 'request', id, method, params }));
  });
}

test('HTTP: /health returns full telemetry fields', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  assert.equal(ctx.health.ok, true);
  assert.equal(ctx.health.mode, 'direct');
  assert.ok(ctx.health.hostId);
  assert.ok(ctx.health.hostName);
  assert.equal(typeof ctx.health.projects, 'number');
  assert.equal(typeof ctx.health.threads, 'number');
  assert.equal(typeof ctx.health.uptimeSec, 'number');
});

test('HTTP: APK downloads require authentication', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const r = await fetch(`${BASE}/api/apk`);
  assert.equal(r.status, 401);
});

test('HTTP: /admin returns dark HTML dashboard', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const r = await fetch(`${BASE}/admin`);
  assert.equal(r.status, 200);
  const html = await r.text();
  assert.ok(html.includes('VibeHub Bridge'));
  assert.ok(html.includes('Accounts & Providers'));
});

test('HTTP: /api/accounts returns codex and antigravity status', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const r = await fetch(`${BASE}/api/accounts`);
  assert.equal(r.status, 200);
  const d = await r.json();
  assert.equal(typeof d.codex?.loggedIn, 'boolean');
  assert.equal(typeof d.antigravity?.available, 'boolean');
  assert.equal(typeof d.antigravity?.loggedIn, 'boolean');
});

test('HTTP: /api/accounts/login rejects unknown provider with 400', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const r = await fetch(`${BASE}/api/accounts/login?provider=invalid_xyz`, { method: 'POST' });
  assert.equal(r.status, 400);
});

test('HTTP: unknown route returns 404', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const r = await fetch(`${BASE}/does-not-exist-123`);
  assert.equal(r.status, 404);
});

test('WS: rejects missing or wrong token with 401', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  for (const bad of ['', 'wrong-token-abc']) {
    await assert.rejects(async () => {
      const ws = new ctx.WebSocket(`ws://127.0.0.1:17880/ws?token=${bad}`);
      await new Promise((res, rej) => {
        ws.once('open', res);
        ws.once('error', rej);
      });
    });
  }
});

test('WS: ping/pong latency heartbeat works', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const ts = Date.now();
    const pong = await new Promise((res, rej) => {
      const timer = setTimeout(() => rej(new Error('pong timeout')), 5000);
      ws.on('message', (raw) => {
        const m = JSON.parse(raw.toString());
        if (m.type === 'pong' && m.ts === ts) { clearTimeout(timer); res(m); }
      });
      ws.send(JSON.stringify({ type: 'ping', ts }));
    });
    assert.equal(pong.ts, ts);
    assert.ok(typeof pong.serverTime === 'number');
  } finally {
    ws.close();
  }
});

test('WS RPC: providers.list returns codex and antigravity', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i1', 'providers.list');
    assert.equal(res.error, undefined);
    const ids = res.result.providers.map((p) => p.id);
    assert.ok(ids.includes('codex'));
    assert.ok(ids.includes('antigravity'));
  } finally {
    ws.close();
  }
});

test('WS RPC: models.list returns live host models', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i2', 'models.list');
    assert.equal(res.error, undefined);
    assert.ok(Array.isArray(res.result.models));
  } finally {
    ws.close();
  }
});

test('WS RPC: mention.catalog returns skills, files, and chatgptChats', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i3', 'mention.catalog', { cwd: process.cwd(), query: '' });
    assert.equal(res.error, undefined);
    assert.ok(Array.isArray(res.result.skills));
    assert.ok(Array.isArray(res.result.files));
    assert.ok(Array.isArray(res.result.chatgptChats));
  } finally {
    ws.close();
  }
});

test('WS RPC: chatgpt.list returns conversations array and workspace path', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i4', 'chatgpt.list');
    assert.equal(res.error, undefined);
    assert.ok(Array.isArray(res.result.conversations));
    assert.ok(typeof res.result.workspace === 'string' && res.result.workspace.length > 0);
  } finally {
    ws.close();
  }
});

test('WS RPC: chatgpt.models returns live ChatGPT models', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i5', 'chatgpt.models');
    assert.equal(res.error, undefined);
    assert.ok(Array.isArray(res.result.models));
  } finally {
    ws.close();
  }
});

test('WS RPC: unknown method returns structured error', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i6', 'nonexistent.method');
    assert.ok(res.error);
  } finally {
    ws.close();
  }
});

test('WS RPC: file.read rejects missing file cleanly', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i7', 'file.read', { path: 'Z:/definitely-missing-file-999.txt' });
    assert.ok(res.error);
  } finally {
    ws.close();
  }
});

test('WS RPC: file.read reads existing README.md cleanly', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const readme = join(import.meta.dirname, '..', '..', 'README.md');
    const res = await rpc(ws, 'i8', 'file.read', { path: readme });
    assert.equal(res.error, undefined);
    assert.equal(res.result.name, 'README.md');
    assert.ok(res.result.content.includes('VibeHub'));
  } finally {
    ws.close();
  }
});

test('WS RPC: context.bundle writes transcript.md, lists, and deletes cleanly', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i-bundle', 'context.bundle', {
      title: 'Test Huge Context',
      text: 'Long content '.repeat(400),
      chatgptAssets: [],
      inlineFiles: [
        { name: 'hello.txt', kind: 'file', dataBase64: Buffer.from('hello world').toString('base64') },
      ],
    });
    assert.equal(res.error, undefined);
    assert.ok(res.result?.bundleId?.startsWith('bundle-'));
    assert.ok(res.result?.transcriptPath?.endsWith('transcript.md'));
    assert.ok(existsSync(res.result.transcriptPath));
    assert.equal(res.result.downloadedAssets.length, 1);

    const listRes = await rpc(ws, 'i-blist', 'context.bundle.list');
    assert.equal(listRes.error, undefined);
    assert.ok(listRes.result.bundles.some((b) => b.id === res.result.bundleId));

    const delRes = await rpc(ws, 'i-bdel', 'context.bundle.delete', { id: res.result.bundleId });
    assert.equal(delRes.error, undefined);
    assert.equal(delRes.result.deleted, 1);
  } finally {
    ws.close();
  }
});

test('WS RPC: quota.get returns codex and antigravity quota objects', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'i-quota', 'quota.get', {}, 15000);
    assert.equal(res.error, undefined);
    assert.equal(typeof res.result?.codex, 'object');
    assert.equal(typeof res.result?.antigravity, 'object');
  } finally {
    ws.close();
  }
});

test('WS RPC: multi-observer concurrent connections both receive welcome & state', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const a = await openWs(ctx.WebSocket, ctx.token);
  const b = await openWs(ctx.WebSocket, ctx.token);
  try {
    const [ra, rb] = await Promise.all([
      rpc(a.ws, 'ma', 'providers.list'),
      rpc(b.ws, 'mb', 'providers.list'),
    ]);
    assert.equal(ra.error, undefined);
    assert.equal(rb.error, undefined);
    assert.equal(ra.result.providers.length, rb.result.providers.length);
  } finally {
    a.ws.close();
    b.ws.close();
  }
});

test('WS RPC: file.readBase64 + context.bundle cross-host binary relay round-trip & limit enforcement', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const readme = join(import.meta.dirname, '..', '..', 'README.md');
    // 1. Read real file as base64
    const src = await rpc(ws, 'relay-1', 'file.readBase64', { path: readme, maxFileSizeMb: 5 });
    assert.equal(src.error, undefined);
    assert.equal(src.result.name, 'README.md');
    assert.ok(src.result.dataBase64.length > 50);

    // 2. Relay into context.bundle with a malicious path-traversal filename (must be sanitized)
    const dst = await rpc(ws, 'relay-2', 'context.bundle', {
      title: 'Binary Relay E2E',
      maxFileSizeMb: 5,
      inlineFiles: [
        { name: '../../evil-escape.md', kind: 'file', dataBase64: src.result.dataBase64 },
      ],
    });
    assert.equal(dst.error, undefined);
    assert.equal(dst.result.downloadedAssets.length, 1);
    const writtenPath = dst.result.downloadedAssets[0].path;
    assert.ok(existsSync(writtenPath));
    assert.ok(writtenPath.includes(dst.result.bundleId), 'sanitized file must stay inside bundleDir');
    assert.equal(readFileSync(writtenPath, 'utf8'), readFileSync(readme, 'utf8'));

    // 3. Oversized inlineFile (> maxFileSizeMb) must be skipped gracefully
    const bigBuf = Buffer.alloc(1.2 * 1024 * 1024, 65).toString('base64');
    const skipRes = await rpc(ws, 'relay-3', 'context.bundle', {
      title: 'Oversize Check',
      maxFileSizeMb: 1,
      inlineFiles: [{ name: 'too-big.bin', kind: 'file', dataBase64: bigBuf }],
    });
    assert.equal(skipRes.error, undefined);
    assert.equal(skipRes.result.downloadedAssets.length, 0);
    assert.equal(skipRes.result.skippedAssets.length, 1);

    // 4. Clean up both bundles
    await rpc(ws, 'relay-del-1', 'context.bundle.delete', { id: dst.result.bundleId });
    await rpc(ws, 'relay-del-2', 'context.bundle.delete', { id: skipRes.result.bundleId });
  } finally {
    ws.close();
  }
});

test('WS RPC: context.bundle.delete blocks path traversal attacks', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    for (const badId of ['../../etc/passwd', '../sessions', 'not-a-bundle', '']) {
      const res = await rpc(ws, `sec-${badId}`, 'context.bundle.delete', { id: badId });
      assert.ok(res.error, `expected error for malicious id: ${badId}`);
    }
  } finally {
    ws.close();
  }
});

test('WS RPC: live ChatGPT conversation read extracts real messages & assets', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const list = await rpc(ws, 'cg-live-1', 'chatgpt.list', {}, 15000);
    assert.equal(list.error, undefined);
    const convs = list.result?.conversations || [];
    if (convs.length === 0) return; // skip if host not logged into ChatGPT
    const sample = convs[0];
    const read = await rpc(ws, 'cg-live-2', 'chatgpt.read', { conversationId: sample.id }, 15000);
    assert.equal(read.error, undefined);
    assert.equal(read.result.id, sample.id);
    assert.ok(Array.isArray(read.result.messages));
    assert.ok(Array.isArray(read.result.assets));
  } finally {
    ws.close();
  }
});

test('WS RPC: live ChatGPT audio/file asset downloads via estuary with auth and lands in context-bundles', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const list = await rpc(ws, 'cg-att-1', 'chatgpt.list', {}, 15000);
    const convs = list.result?.conversations || [];
    const target = convs.find((c) => String(c.title || '').includes('敲击')) || convs[0];
    if (!target) return;
    const read = await rpc(ws, 'cg-att-2', 'chatgpt.read', { conversationId: target.id }, 15000);
    const assets = read.result?.assets || [];
    if (assets.length === 0) return;
    const bundle = await rpc(ws, 'cg-att-3', 'context.bundle', {
      title: target.title,
      chatgptAssets: [assets[0]],
      maxFileSizeMb: 20,
    }, 25000);
    assert.equal(bundle.error, undefined);
    assert.equal(bundle.result.downloadedAssets.length, 1, 'estuary asset must download with 200 OK');
    assert.ok(existsSync(bundle.result.downloadedAssets[0].path));
    await rpc(ws, 'cg-att-4', 'context.bundle.delete', { id: bundle.result.bundleId });
  } finally {
    ws.close();
  }
});

test('WS RPC: thread.interrupt does not claim success without an active turn', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const res = await rpc(ws, 'int-idle-1', 'thread.interrupt', { threadId: 'non-active-thread' });
    assert.match(res.error, /未找到运行中的轮次/);
    assert.equal(res.result?.interrupted, undefined);
  } finally {
    ws.close();
  }
});

test('WS RPC: providers.list exposes host defaultModel & snapshot includes T3 Code threads', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws, welcome } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const prov = await rpc(ws, 'def-1', 'providers.list');
    assert.equal(prov.error, undefined);
    assert.equal(typeof prov.result.defaultModel, 'string');
    assert.ok(prov.result.defaultModel.length > 0, 'host defaultModel should be read from config.toml');

    // Also verify T3 thread read & catalog status consistency if any t3: thread is present on this host
    const t3Threads = (welcome?.snapshot?.hosts?.[0]?.threads || []).filter((x) => String(x.id || '').startsWith('t3:'));
    for (const t3Thread of t3Threads.slice(0, 5)) {
      const read = await rpc(ws, `t3-read-${t3Thread.id}`, 'thread.read', { threadId: t3Thread.id });
      assert.equal(read.error, undefined);
      assert.equal(read.result.thread.id, t3Thread.id);
      assert.ok(Array.isArray(read.result.thread.items));
      assert.equal(
        t3Thread.status,
        read.result.thread.status,
        `snapshot status must match live thread.read status for ${t3Thread.id}`,
      );
      if (read.result.thread.status === 'active') {
        assert.ok(
          Number(read.result.thread.activeSince) > 0,
          `active T3 thread ${t3Thread.id} must expose positive activeSince`,
        );
        assert.equal(t3Thread.activeSince, read.result.thread.activeSince);
      }
    }
  } finally {
    ws.close();
  }
});

test('WS RPC & HTTP: Event Bus config, test emission, JSONL write & /api/events poll', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const state = await rpc(ws, 'ev-1', 'events.config.get');
    assert.equal(state.error, undefined);
    assert.equal(typeof state.result?.config?.enabled, 'boolean');
    assert.ok(String(state.result?.jsonlPath || '').endsWith('hub-events.jsonl'));

    const testRes = await rpc(ws, 'ev-2', 'events.test');
    assert.equal(testRes.error, undefined);
    assert.equal(testRes.result?.ok, true);
    assert.equal(testRes.result?.event?.type, 'system.test');
    assert.ok(existsSync(state.result.jsonlPath), 'hub-events.jsonl must be written on emit');

    const httpResp = await fetch(`${state.result.pollUrl}?limit=10`);
    assert.equal(httpResp.status, 200);
    const data = await httpResp.json();
    assert.equal(data.ok, true);
    assert.ok(data.events.some((e) => e.id === testRes.result.event.id));
  } finally {
    ws.close();
  }
});

test('WS RPC: thread.read opens persisted overlay/Antigravity threads without thread/items/list error', async (t) => {
  const ctx = await getLiveContext(t);
  if (!ctx) return;
  const { ws, welcome } = await openWs(ctx.WebSocket, ctx.token);
  try {
    const threads = welcome?.snapshot?.hosts?.[0]?.threads || [];
    // Test opening top 5 most recent threads (covers T3, Antigravity overlay, and Codex threads)
    for (const th of threads.slice(0, 5)) {
      const res = await rpc(ws, `rd-${th.id}`, 'thread.read', { threadId: th.id });
      assert.equal(res.error, undefined, `thread.read failed for ${th.title} (${th.id}): ${res.error}`);
      assert.ok(Array.isArray(res.result?.thread?.items));
    }
  } finally {
    ws.close();
  }
});
