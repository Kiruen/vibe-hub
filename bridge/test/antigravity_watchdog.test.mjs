import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import { createAntigravityProvider } from '../providers/antigravity.mjs';

function fixture(t) {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const child = new EventEmitter();
  child.pid = 123;
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  child.kill = () => { child.killed = true; child.emit('close', null); };
  let launches = 0;
  const provider = createAntigravityProvider({
    spawnProcess: () => { launches++; return child; },
    idleMs: 180_000,
    backgroundIdleMs: 1_800_000,
  });
  return { child, provider, launches: () => launches };
}

test('background wait reported on stderr survives the normal idle threshold', async t => {
  const { child, provider, launches } = fixture(t);
  const notices = [];
  const turn = provider.sendTurn({ threadId: 'test', text: 'build', onThinkingDelta: delta => notices.push(delta) });
  child.stderr.write('root agent idle; waiting for 1 background ');
  child.stderr.write('task(s) to finish\n');
  t.mock.timers.tick(181_000);
  assert.equal(provider.isRunning('test'), true);
  assert.equal(child.killed, undefined);
  assert.equal(notices.length, 1);
  child.stdout.write(JSON.stringify({ event: 'result', result: { status: 'SUCCESS', response: 'done' } }) + '\n');
  child.emit('close', 0);
  assert.equal((await turn).reply, 'done');
  assert.equal(launches(), 1);
});

test('an active command gets extended idle time and a completed command restores normal watchdog', async t => {
  const { child, provider, launches } = fixture(t);
  const turn = provider.sendTurn({ threadId: 'test', text: 'build' });
  const rejected = assert.rejects(turn, /响应超时/);
  const step = status => child.stdout.write(JSON.stringify({ event: 'step_update', step_update: { step_type: 'tool_call', step_id: 'command', tool_name: 'run_command', status } }) + '\n');
  step('RUNNING');
  t.mock.timers.tick(181_000);
  assert.equal(child.killed, undefined);
  step('COMPLETED');
  t.mock.timers.tick(180_000);
  await rejected;
  assert.equal(launches(), 1);
  assert.equal(provider.isRunning('test'), false);
});

test('silent background task still has a bounded timeout and never replays the prompt', async t => {
  const { child, provider, launches } = fixture(t);
  const turn = provider.sendTurn({ threadId: 'test', text: 'build' });
  const rejected = assert.rejects(turn, /1800 秒/);
  child.stderr.write('root agent idle; waiting for 1 background task(s) to finish');
  t.mock.timers.tick(1_800_000);
  await rejected;
  assert.equal(launches(), 1);
});

test('explicit interruption after partial output is not reported as success or retried', async t => {
  const { child, provider, launches } = fixture(t);
  let completed = false;
  const turn = provider.sendTurn({ threadId: 'test', text: 'build', onComplete: () => { completed = true; } });
  const rejected = assert.rejects(turn, /用户已中断/);
  child.stdout.write(JSON.stringify({ event: 'step_update', step_update: { step_type: 'agent_response', text_delta: 'partial' } }) + '\n');
  assert.equal(provider.interrupt('test'), true);
  await rejected;
  assert.equal(completed, false);
  assert.equal(launches(), 1);
});

test('default background idle timeout is 10 minutes and invokes killProcess hook', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const child = new EventEmitter();
  child.pid = 456;
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  let killedPid = null;
  const provider = createAntigravityProvider({
    spawnProcess: () => child,
    killProcess: (c) => {
      killedPid = c.pid;
      c.killed = true;
      c.emit('close', null);
    },
  });
  const turn = provider.sendTurn({ threadId: 'default-bg', text: 'build' });
  const rejected = assert.rejects(turn, /600 秒.*进程树/);
  child.stderr.write('root agent idle; waiting for 1 background task(s) to finish\n');
  t.mock.timers.tick(599_000);
  assert.equal(killedPid, null);
  t.mock.timers.tick(1_000);
  await rejected;
  assert.equal(killedPid, 456);
});
