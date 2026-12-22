import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ownerManifest, readDesktopOwner, steerDesktop } from '../desktop_owner.mjs';
import { RpcError } from '../rpc.mjs';

const submission = { threadId: 'thread-1', input: [{ type: 'text', text: 'new requirement' }] };

function fixture(t) {
  const directory = mkdtempSync(join(tmpdir(), 'vibe-owner-test-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const publish = (overrides = {}) => writeFileSync(ownerManifest(directory), JSON.stringify({
    url: 'ws://127.0.0.1:12345', token: 'a'.repeat(64), pid: process.pid, activeTurns: {}, ...overrides,
  }));
  publish();
  return { directory, publish };
}

test('desktop manifest accepts only a live, authenticated loopback endpoint', t => {
  const { directory, publish } = fixture(t);
  assert.ok(readDesktopOwner(directory));
  for (const invalid of [{ url: 'ws://example.com:12345' }, { token: '' }, { pid: 0 }, { url: 'ws://127.0.0.1:12345/other' }]) {
    publish(invalid);
    assert.equal(readDesktopOwner(directory), null);
  }
});

test('desktop owner turn takes precedence over stale history', async t => {
  const { directory, publish } = fixture(t);
  publish({ activeTurns: { 'thread-1': 'live' } });
  const calls = [];
  let closed = false;
  const result = await steerDesktop(directory, submission, 'stale', async () => ({
    call: async (method, params) => calls.push([method, params.expectedTurnId]),
    close: () => { closed = true; },
  }));
  assert.equal(result.delivery, 'steered');
  assert.deepEqual(calls, [['turn/steer', 'live']]);
  assert.ok(closed);
});

test('idle desktop falls back without mutating the conversation', async t => {
  const { directory } = fixture(t);
  const result = await steerDesktop(directory, submission, undefined, async () => ({
    call: async method => {
      assert.equal(method, 'thread/read');
      return { thread: { status: { type: 'idle' } } };
    }, close() {},
  }));
  assert.equal(result, null);
});

test('stale turn rejection retries only the newly observed turn', async t => {
  const { directory, publish } = fixture(t);
  publish({ activeTurns: { 'thread-1': 'old' } });
  const turns = [];
  const result = await steerDesktop(directory, submission, undefined, async () => ({
    call: async (method, params) => {
      assert.equal(method, 'turn/steer');
      turns.push(params.expectedTurnId);
      if (turns.length === 1) {
        publish({ activeTurns: { 'thread-1': 'new' } });
        throw new RpcError(method, { message: 'no active turn' });
      }
    }, close() {},
  }));
  assert.equal(result.delivery, 'steered');
  assert.deepEqual(turns, ['old', 'new']);
});

test('uncertain desktop delivery never submits or queues a duplicate', async t => {
  const { directory } = fixture(t);
  let attempts = 0;
  const error = Object.assign(new Error('connection lost'), { uncertain: true });
  await assert.rejects(steerDesktop(directory, submission, 'live', async () => ({
    call: async () => { attempts++; throw error; }, close() {},
  })), err => err === error);
  assert.equal(attempts, 1);
});
