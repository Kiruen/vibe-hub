import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import { createT3CliClient, resolveT3CliCommand } from '../providers/t3_cli.mjs';

test('resolveT3CliCommand parses official t3.cmd wrapper into direct binary invocation', () => {
  const existing = new Set([
    'C:\\Users\\demo\\.t3\\bin\\t3.cmd',
    'C:\\App\\T3 Code (Beta).exe',
    'C:\\App\\resources\\server.asar\\apps\\server\\dist\\bin.mjs',
  ]);
  const spec = resolveT3CliCommand({
    env: {},
    home: 'C:\\Users\\demo',
    fileExists: (p) => existing.has(p),
    readText: () =>
      '"C:\\App\\T3 Code (Beta).exe" "C:\\App\\resources\\server.asar\\apps\\server\\dist\\bin.mjs" %*\r\n',
  });
  assert.ok(spec);
  assert.equal(spec.command, 'C:\\App\\T3 Code (Beta).exe');
  assert.deepEqual(spec.prefixArgs, ['C:\\App\\resources\\server.asar\\apps\\server\\dist\\bin.mjs']);
  assert.equal(spec.env.ELECTRON_RUN_AS_NODE, '1');
  assert.equal(spec.env.T3CODE_HOME, 'C:\\Users\\demo\\.t3');
});

test('resolveT3CliCommand handles Electron .asar virtual entry paths in plain Node', () => {
  const existing = new Set([
    'C:\\Users\\demo\\.t3\\bin\\t3.cmd',
    'C:\\App\\T3 Code (Beta).exe',
    'C:\\App\\resources\\server.asar',
  ]);
  const spec = resolveT3CliCommand({
    env: {},
    home: 'C:\\Users\\demo',
    fileExists: (p) => existing.has(p),
    readText: () =>
      '"C:\\App\\T3 Code (Beta).exe" "C:\\App\\resources\\server.asar\\apps\\server\\dist\\bin.mjs" %*\r\n',
  });
  assert.ok(spec);
  assert.equal(spec.command, 'C:\\App\\T3 Code (Beta).exe');
  assert.deepEqual(spec.prefixArgs, ['C:\\App\\resources\\server.asar\\apps\\server\\dist\\bin.mjs']);
});

test('createT3CliClient sends message via stdin and strips t3: prefix', async () => {
  let seen = null;
  const client = createT3CliClient({
    resolveCommand: () => ({
      command: 't3-node',
      prefixArgs: ['bin.mjs'],
      env: { ELECTRON_RUN_AS_NODE: '1' },
    }),
    spawnProcess: (cmd, args, opts) => {
      const child = new EventEmitter();
      child.stdout = new PassThrough();
      child.stderr = new PassThrough();
      child.stdin = new PassThrough();
      let stdinBuf = '';
      child.stdin.on('data', (c) => { stdinBuf += c.toString('utf8'); });
      child.stdin.on('finish', () => {
        seen = { cmd, args, opts, stdin: stdinBuf };
        child.stdout.write(JSON.stringify({ threadId: 'abc-123', status: 'running' }));
        child.emit('close', 0);
      });
      return child;
    },
  });

  const res = await client.sendMessage('t3:abc-123', '注意多提交git\n"带引号"');
  assert.equal(res.rawId, 'abc-123');
  assert.deepEqual(seen.args, ['bin.mjs', 'thread', 'send', 'abc-123', '-', '--json']);
  assert.equal(seen.stdin, '注意多提交git\n"带引号"');
  assert.deepEqual(res.data, { threadId: 'abc-123', status: 'running' });
});

test('createT3CliClient surfaces clear error when CLI exits non-zero', async () => {
  const client = createT3CliClient({
    resolveCommand: () => ({ command: 't3-node', prefixArgs: ['bin.mjs'], env: {} }),
    spawnProcess: () => {
      const child = new EventEmitter();
      child.stdout = new PassThrough();
      child.stderr = new PassThrough();
      child.stdin = new PassThrough();
      child.stdin.on('finish', () => {
        child.stderr.write('T3 server is not running');
        child.emit('close', 1);
      });
      return child;
    },
  });

  await assert.rejects(() => client.sendMessage('t3:abc', 'hello'), /T3 server is not running/);
});
