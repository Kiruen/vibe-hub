import test from 'node:test';
import assert from 'node:assert/strict';
import { createHarnessRegistry } from '../harness_registry.mjs';

test('harness registry exposes built-ins and supports custom registration', () => {
  const reg = createHarnessRegistry();
  const ids = reg.listDescriptors().map((h) => h.id);
  assert.deepEqual(ids, ['codex', 'antigravity', 't3', 'chatgpt', 'gemini-cli', 'gemini']);

  reg.register({
    id: 'deepseek',
    label: 'DeepSeek',
    kind: 'web-chat',
    capabilities: { webAuth: true, streaming: true },
  });
  const ds = reg.get('deepseek');
  assert.equal(ds.label, 'DeepSeek');
  assert.equal(ds.capabilities.streaming, true);
  assert.equal(ds.capabilities.webAuth, true);
  assert.equal(ds.capabilities.attachments, false);
});

test('harness registry classifies threads consistently and rejects unsupported attachments', () => {
  const reg = createHarnessRegistry();
  assert.equal(reg.classifyThread({ id: 't3:abc', provider: 'antigravity' }), 't3');
  assert.equal(reg.classifyThread({ id: 'gemini:123' }), 'gemini');
  assert.equal(reg.classifyThread({ id: 'x', provider: 'antigravity', cwd: '/tmp/foo' }), 'antigravity');
  assert.equal(reg.classifyThread({ id: 'x', cwd: 'C:\\Users\\a\\.codex\\gemini-chats' }), 'gemini');
  assert.equal(reg.classifyThread({ id: 'x', cwd: 'C:\\Projects\\gemini-chats-notes' }), 'codex');

  assert.throws(
    () => reg.validateSend('antigravity', { attachments: [{ dataBase64: 'AAAA' }] }),
    /暂不支持直接发送附件/,
  );
  assert.doesNotThrow(
    () => reg.validateSend('codex', { attachments: [{ dataBase64: 'AAAA' }] }),
  );
});

test('harness registry normalizes cross-harness event envelopes', () => {
  const reg = createHarnessRegistry();
  const ev = reg.normalizeEvent('turn.completed', {
    threadId: 'th-1',
    harnessId: 'gemini',
    turnId: 't-1',
    text: 'done',
  });
  assert.equal(ev.provider, 'gemini');
  assert.equal(ev.providerLabel, 'Gemini');
  assert.equal(ev.turnId, 't-1');
  assert.equal(ev.summary, 'done');
});
