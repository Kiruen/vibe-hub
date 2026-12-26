import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtempSync, mkdirSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { AppServer, resolveCodexRuntimes } from '../rpc.mjs';

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), 'vibe-hub-runtime-'));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  return home;
}

function install(home, name, enabledFiles, date) {
  const directory = join(home, 'OpenAI', 'Codex', 'bin', name);
  mkdirSync(directory, { recursive: true });
  for (const file of enabledFiles) {
    const path = join(directory, file);
    writeFileSync(path, file);
    utimesSync(path, date, date);
  }
  return join(directory, 'codex.exe');
}

const runtimeFiles = ['codex.exe', 'codex-code-mode-host.exe', 'codex-command-runner.exe'];

test('Windows discovery skips exe-only and half-written desktop updates', t => {
  const home = fixture(t);
  const current = install(home, 'current', runtimeFiles, new Date('2026-01-01'));
  const older = install(home, 'older', runtimeFiles, new Date('2025-12-30'));
  install(home, 'partial', runtimeFiles.slice(0, 1), new Date('2026-01-04'));
  const installing = install(home, 'installing', runtimeFiles.slice(0, 2), new Date('2026-01-03'));
  const env = { LOCALAPPDATA: home };
  assert.deepEqual(resolveCodexRuntimes(env, 'win32').map(r => r.binary), [current, older, 'codex']);
  install(home, 'installing', runtimeFiles.slice(2), new Date('2026-01-03'));
  assert.equal(resolveCodexRuntimes(env, 'win32')[0].binary, installing);
  assert.equal(resolveCodexRuntimes({ ...env, CODEX_BIN: older }, 'win32')[0].binary, older);
});

test('startup tries another runtime before accepting requests and does not retry a broken update on every send', async t => {
  const app = new AppServer(fixture(t), () => [
    { binary: 'broken', key: 'broken' }, { binary: 'working', key: 'working' },
  ]);
  const launches = [];
  app.open = async binary => {
    launches.push(binary);
    if (binary === 'broken') throw new Error('initialization failed');
  };
  await Promise.all([app.ensure(), app.ensure()]);
  app.nextRuntimeCheck = 0;
  await app.ensure();
  assert.deepEqual(launches, ['broken', 'working']);
});

test('idle upgrade waits for the active turn and serializes callers behind the replacement', async t => {
  let binary = 'old';
  const app = new AppServer(fixture(t), () => [{ binary, key: binary }]);
  const launches = [];
  let oldChildExited = false;
  app.open = async name => {
    launches.push(name);
    if (name === 'new') assert.equal(oldChildExited, true);
    const child = new EventEmitter();
    child.kill = () => setImmediate(() => {
      oldChildExited = true;
      child.emit('exit', 0);
    });
    app.child = child;
  };
  await app.ensure();
  const event = { threadId: 'thread', turn: { id: 'turn' } };
  app.handle({ method: 'turn/started', params: event });
  binary = 'new';
  app.lastActivity = app.nextRuntimeCheck = 0;
  await app.ensure();
  assert.deepEqual(launches, ['old']);

  app.handle({ method: 'turn/completed', params: event });
  app.lastActivity = 0;
  const replacement = app.ensure();
  assert.equal(app.ensure(), replacement);
  await replacement;
  assert.deepEqual(launches, ['old', 'new']);
});
