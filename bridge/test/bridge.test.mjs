import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { boundDelta, guessMime, toMobileItem, visibleItemTypes } from '../presentation.mjs';
import {
  buildContextHandoff,
  buildHandoffSummaryLine,
  normalizeHandoffItem,
  stripContextHandoff,
} from '../providers/handoff.mjs';
import { createAntigravityProvider, extractStreamJsonText } from '../providers/antigravity.mjs';
import { createChatGptModule } from '../chatgpt.mjs';

// ============================================================
// 1. presentation.mjs tests
// ============================================================
test('guessMime: recognizes images, documents, audio, and fallback', () => {
  assert.equal(guessMime('a.png'), 'image/png');
  assert.equal(guessMime('B.JPG'), 'image/jpeg');
  assert.equal(guessMime('c.jpeg'), 'image/jpeg');
  assert.equal(guessMime('d.webp'), 'image/webp');
  assert.equal(guessMime('e.gif'), 'image/gif');
  assert.equal(guessMime('f.pdf'), 'application/pdf');
  assert.equal(guessMime('unknown.xyz'), 'application/octet-stream');
  assert.equal(guessMime('noext'), 'application/octet-stream');
});

test('visibleItemTypes: contains core Codex item types', () => {
  assert.ok(Array.isArray(visibleItemTypes));
  assert.ok(visibleItemTypes.length >= 4);
  assert.ok(visibleItemTypes.includes('userMessage'));
  assert.ok(visibleItemTypes.includes('agentMessage'));
});

test('mobile-uploaded images and Codex inline echoes appear once, in input order', () => {
  const first = '/codex/attachments/mobile/1797846936028-501c7383-first.jpg';
  const second = '/codex/attachments/mobile/1797846936029-501c7384-second.jpg';
  const item = toMobileItem({
    type: 'userMessage', id: 'server-item', clientId: 'mobile-id',
    content: [
      { type: 'text', text: `# Files mentioned by the user:\n\n## first.jpg: ${first}\nImage attachment: true\n\n## second.jpg: ${second}\nImage attachment: true\n\n## My request:\nCheck these images` },
      { type: 'image', url: 'data:image/jpeg;base64,AA==' },
      { type: 'image', url: 'data:image/jpeg;base64,AQ==' },
      { type: 'image', url: 'data:image/jpeg;base64,Ag==' },
    ],
  });
  assert.equal(item.clientId, 'mobile-id');
  assert.equal(item.text, 'Check these images');
  assert.deepEqual(item.attachments.map(a => a.name), ['first.jpg', 'second.jpg', 'image.png']);
  assert.equal(item.attachments[0].url, 'data:image/jpeg;base64,AA==');
  assert.equal(item.attachments[2].url, 'data:image/jpeg;base64,Ag==');
});

test('a file before a mobile picture does not consume its inline image', () => {
  const result = toMobileItem({
    type: 'userMessage', id: 'mixed', clientId: 'mobile-id',
    content: [
      { type: 'text', text: '# Files mentioned by the user:\n\n## a.pdf: /codex/attachments/mobile/1797846936028-501c7383-a.pdf\n\n## b.jpg: /codex/attachments/mobile/1797846936029-501c7384-b.jpg\nImage attachment: true\n\n## My request:\nCompare' },
      { type: 'image', url: 'data:image/jpeg;base64,AA==' },
    ],
  });
  assert.deepEqual(result.attachments.map(a => a.kind), ['file', 'image']);
  assert.equal(result.attachments[1].url, 'data:image/jpeg;base64,AA==');
});

test('boundDelta: handles empty, short, unicode, and oversized deltas', () => {
  assert.equal(boundDelta('', ''), '');
  assert.equal(boundDelta('hello ', 'world'), 'world');
  assert.equal(boundDelta('你好', '世界🌍'), '世界🌍');
  const huge = boundDelta('', 'x'.repeat(200_000));
  assert.ok(huge.length > 0 && huge.length <= 200_000);
});

test('toMobileItem: converts userMessage with text', () => {
  const item = toMobileItem({
    id: 'u1',
    type: 'userMessage',
    content: [{ type: 'text', text: 'Fix login bug' }],
  });
  assert.ok(item);
  assert.equal(item.kind, 'user');
  assert.equal(item.text, 'Fix login bug');
});

test('toMobileItem: converts agentMessage with markdown text', () => {
  const item = toMobileItem({
    id: 'a1',
    type: 'agentMessage',
    text: '## Done\nFixed it.',
    status: 'completed',
  });
  assert.ok(item);
  assert.equal(item.kind, 'assistant');
  assert.ok(item.text.includes('## Done'));
});

test('browser completion is shown as a status while quoted directives stay in assistant text', () => {
  const title = '检测到桌面控制通道不可用';
  const marker = `::browser-complete{title=${JSON.stringify(title)}}`;
  const item = { id: 'browser1', type: 'agentMessage', text: marker };
  assert.equal(toMobileItem(item).kind, 'system');
  assert.equal(toMobileItem(item).text, title);
  const quoted = `\`\`\`\n${marker}\n\`\`\``;
  assert.equal(toMobileItem({ ...item, text: quoted }).text, quoted);
});

test('toMobileItem: converts commandExecution tool item', () => {
  const item = toMobileItem({
    id: 'c1',
    type: 'commandExecution',
    command: 'npm test',
    aggregatedOutput: 'All 10 tests passed',
    exitCode: 0,
    status: 'completed',
  });
  assert.ok(item);
  assert.equal(item.kind, 'tool');
  assert.ok((item.title || item.text || '').includes('npm test') || (item.detail || '').includes('All 10 tests passed'));
});

test('toMobileItem: converts fileChange with diff changes', () => {
  const item = toMobileItem({
    id: 'f1',
    type: 'fileChange',
    status: 'completed',
    changes: [
      { path: 'src/app.ts', kind: 'update', diff: '@@ -1 +1 @@\n-old\n+new' },
    ],
  });
  assert.ok(item);
  assert.equal(item.kind, 'tool');
  assert.ok(Array.isArray(item.changes) && item.changes.length === 1);
  assert.equal(item.changes[0].path, 'src/app.ts');
});

test('toMobileItem: converts reasoning item', () => {
  const item = toMobileItem({
    id: 'r1',
    type: 'reasoning',
    summary: ['Analyzing architecture'],
    content: ['Detailed thought'],
  });
  assert.ok(item);
  assert.equal(item.kind, 'reasoning');
});

test('toMobileItem: converts webSearch item', () => {
  const item = toMobileItem({
    id: 'w1',
    type: 'webSearch',
    query: 'flutter reverse listview',
    status: 'completed',
  });
  assert.ok(item);
  assert.equal(item.kind, 'tool');
});

test('toMobileItem: returns null for unknown/internal item types', () => {
  const item = toMobileItem({ id: 'x1', type: 'internalHeartbeat' });
  assert.equal(item, null);
});

// ============================================================
// 2. providers/handoff.mjs tests
// ============================================================
test('handoff: builds structured XML packet with files and turns', () => {
  const out = buildContextHandoff({
    fromProvider: 'codex',
    toProvider: 'antigravity',
    threadTitle: 'Auth Refactor',
    cwd: 'C:/Projects/Demo',
    items: [
      { kind: 'user', text: 'Add OAuth' },
      { kind: 'fileChange', changes: [{ path: 'a.ts' }, { path: 'b.ts' }, { path: 'a.ts' }] },
      { kind: 'assistant', text: 'Done adding OAuth.' },
    ],
  });
  assert.ok(out.includes('<context_handoff from="codex" to="antigravity">'));
  assert.ok(out.includes('Thread: Auth Refactor'));
  assert.ok(out.includes('Workspace: C:/Projects/Demo'));
  assert.ok(out.includes('Modified Files: a.ts, b.ts'));
  assert.ok(out.includes('[User]: Add OAuth'));
  assert.ok(out.includes('[codex]: Done adding OAuth.'));
  assert.ok(out.includes('</context_handoff>'));
});

test('handoff: handles empty items and missing metadata gracefully', () => {
  const out = buildContextHandoff({
    fromProvider: 'antigravity',
    toProvider: 'codex',
    items: [],
  });
  assert.ok(out.includes('<context_handoff from="antigravity" to="codex">'));
  assert.ok(out.includes('Thread: Untitled'));
});

test('handoff: enforces maxChars budget and preserves latest turns', () => {
  const items = Array.from({ length: 40 }, (_, i) => ({
    kind: i % 2 === 0 ? 'user' : 'assistant',
    text: `Msg#${i}: ` + 'z'.repeat(1200),
  }));
  const out = buildContextHandoff({
    fromProvider: 'codex',
    toProvider: 'antigravity',
    threadTitle: 'Long Session',
    items,
    maxChars: 3500,
  });
  assert.ok(out.length < 6500);
  assert.ok(out.includes('Msg#39'));
  assert.ok(!out.includes('Msg#0:'));
});

test('handoff: truncates individual oversized turn to ~2200 chars', () => {
  const out = buildContextHandoff({
    fromProvider: 'codex',
    toProvider: 'antigravity',
    items: [{ kind: 'assistant', text: 'A'.repeat(10_000) }],
  });
  assert.ok(out.length < 3000);
});

test('handoff: caps modified files list at 25 files', () => {
  const changes = Array.from({ length: 40 }, (_, i) => ({ path: `file_${i}.ts` }));
  const out = buildContextHandoff({
    fromProvider: 'codex',
    toProvider: 'antigravity',
    items: [{ kind: 'fileChange', changes }],
  });
  assert.ok(out.includes('file_0.ts'));
  assert.ok(out.includes('file_24.ts'));
  assert.ok(!out.includes('file_30.ts'));
});

test('handoff: summary line, strip, and legacy normalization never leak XML into reasoning', () => {
  const xml = buildContextHandoff({
    fromProvider: 't3',
    toProvider: 'antigravity',
    items: [
      { kind: 'user', text: 'First question' },
      { kind: 'assistant', text: 'First reply' },
      { kind: 'fileChange', changes: [{ path: 'a.dart' }, { path: 'b.mjs' }] },
    ],
  });
  const line = buildHandoffSummaryLine({
    fromProvider: 't3',
    toProvider: 'antigravity',
    model: 'gemini-2.5-pro',
    handoffText: xml,
  });
  assert.ok(line.startsWith('↻ 已切换'));
  assert.ok(line.includes('t3 → antigravity (gemini-2.5-pro)'));
  assert.ok(line.includes('2 条上下文'));
  assert.ok(line.includes('2 个改动文件'));
  assert.ok(!line.includes('<context_handoff'));

  const stripped = stripContextHandoff(`${xml}\n\n[Current User Message]:\n你好世界`);
  assert.equal(stripped, '你好世界');

  const normalized = normalizeHandoffItem({
    id: 'handoff-123',
    kind: 'reasoning',
    title: 'Context Handoff · t3 → Antigravity',
    text: xml,
    status: 'completed',
  });
  assert.equal(normalized.kind, 'system');
  assert.ok(normalized.text.startsWith('↻ 已切换'));
  assert.ok(!normalized.text.includes('First question'));

  const regularReasoning = {
    id: 'r-1',
    kind: 'reasoning',
    title: '思考过程',
    text: 'Checking tests first...',
    status: 'completed',
  };
  assert.deepEqual(normalizeHandoffItem(regularReasoning), regularReasoning);
});

// ============================================================
// 3. providers/antigravity.mjs tests
// ============================================================
test('antigravity: listModels returns valid schema and caches result', async () => {
  const agy = createAntigravityProvider();
  const first = await agy.listModels(false);
  assert.equal(typeof first.available, 'boolean');
  assert.equal(typeof first.loggedIn, 'boolean');
  assert.ok(Array.isArray(first.models) && first.models.length > 0);
  for (const m of first.models) {
    assert.ok(typeof m.slug === 'string' && m.slug.length > 0);
    assert.ok(typeof m.name === 'string' && m.name.length > 0);
    assert.ok(Array.isArray(m.efforts) && m.efforts.length > 0);
  }
  const second = await agy.listModels(false);
  assert.equal(second.models.length, first.models.length);
});

test('antigravity: interrupt returns false for unknown threadId', () => {
  const agy = createAntigravityProvider();
  assert.equal(agy.interrupt('does-not-exist'), false);
});

test('antigravity: extractStreamJsonText parses real agy step_update and result events', () => {
  assert.deepEqual(
    extractStreamJsonText({
      event: 'step_update',
      step_update: { step_type: 'agent_response', text_delta: 'PONG' },
    }),
    { text: 'PONG', replace: false },
  );
  assert.deepEqual(
    extractStreamJsonText({
      event: 'step_update',
      step_update: { step_type: 'user_input', text_delta: 'ignored' },
    }),
    { text: '', replace: false },
  );
  assert.deepEqual(
    extractStreamJsonText({
      event: 'result',
      result: { status: 'SUCCESS', response: 'PONG\n' },
    }),
    { text: 'PONG\n', replace: true },
  );
});

// ============================================================
// 4. chatgpt.mjs tests
// ============================================================
test('chatgpt: ensureChatWorkspace is idempotent and creates directory', () => {
  const dir = join(tmpdir(), `codex-hub-cg-${Date.now()}`);
  try {
    const cg = createChatGptModule(dir);
    const ws1 = cg.ensureChatWorkspace();
    const ws2 = cg.ensureChatWorkspace();
    assert.equal(ws1, ws2);
    assert.ok(existsSync(ws1));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('chatgpt: readToken handles missing, malformed, and valid auth.json', () => {
  const dir = join(tmpdir(), `codex-hub-auth-${Date.now()}`);
  mkdirSync(dir, { recursive: true });
  try {
    const cg = createChatGptModule(dir);
    assert.equal(cg.readToken(), '');

    writeFileSync(join(dir, 'auth.json'), '{bad json', 'utf8');
    assert.equal(cg.readToken(), '');

    writeFileSync(join(dir, 'auth.json'), JSON.stringify({ tokens: { access_token: 'tok-nested' } }), 'utf8');
    assert.equal(cg.readToken(), 'tok-nested');

    writeFileSync(join(dir, 'auth.json'), JSON.stringify({ access_token: 'tok-top' }), 'utf8');
    assert.equal(cg.readToken(), 'tok-top');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// ============================================================
// 5. Live local Bridge HTTP + WS integration tests
// ============================================================
test('live bridge: /health, /api/accounts, 404, and WS auth/providers.list', async (t) => {
  let health;
  try {
    const r = await fetch('http://127.0.0.1:17880/health');
    health = await r.json();
  } catch {
    t.skip('Local bridge not running on 127.0.0.1:17880');
    return;
  }
  assert.equal(health.ok, true);
  assert.equal(health.mode, 'direct');
  assert.equal(typeof health.projects, 'number');
  assert.equal(typeof health.threads, 'number');

  const notFound = await fetch('http://127.0.0.1:17880/no-such-route');
  assert.equal(notFound.status, 404);

  const accResp = await fetch('http://127.0.0.1:17880/api/accounts');
  assert.equal(accResp.status, 200);
  const acc = await accResp.json();
  assert.equal(typeof acc.codex?.loggedIn, 'boolean');
  assert.equal(typeof acc.antigravity?.available, 'boolean');

  const envPath = join(import.meta.dirname, '..', '.env');
  if (existsSync(envPath)) {
    const { WebSocket } = await import('../node_modules/ws/wrapper.mjs');
    const token = readFileSync(envPath, 'utf8').match(/^ACCESS_TOKEN=(.+)$/m)?.[1]?.trim() || '';
    if (token) {
      // Invalid token must be rejected with 401
      await assert.rejects(async () => {
        const badWs = new WebSocket('ws://127.0.0.1:17880/ws?token=wrong-token');
        await new Promise((res, rej) => {
          badWs.once('open', res);
          badWs.once('error', rej);
        });
      });

      // Valid token + providers.list RPC
      const ws = new WebSocket(`ws://127.0.0.1:17880/ws?token=${encodeURIComponent(token)}`);
      await new Promise((res, rej) => {
        ws.once('open', res);
        ws.once('error', rej);
      });
      ws.send(JSON.stringify({ type: 'request', id: 't-prov', method: 'providers.list', params: {} }));
      const reply = await new Promise((res, rej) => {
        const timer = setTimeout(() => rej(new Error('timeout')), 8000);
        ws.on('message', (raw) => {
          const m = JSON.parse(raw.toString());
          if (m.type === 'response' && m.id === 't-prov') {
            clearTimeout(timer);
            res(m);
          }
        });
      });
      ws.close();
      assert.ok(Array.isArray(reply.result?.providers));
      assert.ok(reply.result.providers.some((p) => p.id === 'codex'));
      assert.ok(reply.result.providers.some((p) => p.id === 'antigravity'));
    }
  }
});

test('antigravity: isTransientAgyError classifies transient vs auth errors accurately', async () => {
  const { isTransientAgyError, normalizeAgyModelAndEffort } = await import('../providers/antigravity.mjs');
  assert.equal(isTransientAgyError('ECONNRESET while streaming'), true);
  assert.equal(isTransientAgyError('HTTP 503 Service Temporarily Unavailable'), true);
  assert.equal(isTransientAgyError('rate limit exceeded (429)'), true);
  assert.equal(isTransientAgyError('Please sign in first'), false);
  assert.equal(isTransientAgyError('authentication required'), false);
  assert.equal(isTransientAgyError(''), false);

  assert.deepEqual(normalizeAgyModelAndEffort('gemini-4-neon-low', 'high'), { model: 'gemini-4-neon', effort: 'high' });
  assert.deepEqual(normalizeAgyModelAndEffort('gemini-4-neon-low', ''), { model: 'gemini-4-neon-low', effort: '' });
  assert.deepEqual(normalizeAgyModelAndEffort('gemini-4-neon', 'medium'), { model: 'gemini-4-neon', effort: 'medium' });
});
