import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import { createT3CliClient, resolveT3CliCommand } from '../providers/t3_cli.mjs';
import { extractInlineT3Attachments, extractInlineT3Citations } from '../t3_store.mjs';
import { sanitizeAssistantText } from '../providers/handoff.mjs';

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

test('extractInlineT3Attachments strips bridge attachment block and restores original filename', () => {
  const path = 'C:\\Users\\39237\\.codex\\attachments\\mobile\\1798176646315-53afae9b-Screenshot_2026-12-25.jpg';
  const allowed = [];
  const res = extractInlineT3Attachments(
    `拍照 开始录像超时\n\n[Attachments]\n- ${path}`,
    { fileExists: (p) => p === path, onAllowPath: (p) => allowed.push(p) },
  );
  assert.equal(res.text, '拍照 开始录像超时');
  assert.equal(res.attachments.length, 1);
  assert.equal(res.attachments[0].name, 'Screenshot_2026-12-25.jpg');
  assert.equal(res.attachments[0].kind, 'image');
  assert.deepEqual(allowed, [path]);
});

test('extractInlineT3Citations decodes t3-citation quote links into annotations', () => {
  const raw = '[Assistant quote](t3-citation://v1/c3b5/4ccb/msg?text=%E9%A1%BA%E6%89%8B%E6%8F%90%E9%86%92+137+%E5%BC%82%E5%B8%B8&start=10&end=20&prefix=a&suffix=b) 修复下吧';
  const res = extractInlineT3Citations(raw);
  assert.equal(res.text, '修复下吧');
  assert.deepEqual(res.annotations, ['顺手提醒 137 异常']);
});

test('sanitizeAssistantText strips codex-annotation and SYSTEM_MESSAGE envelopes', () => {
  const withAnn = ':codex-annotation{index="1" id="48e35708-5d32-4e48-a49f-24f2a2bedb1b"}\n\n按你要求已达标。';
  assert.equal(sanitizeAssistantText(withAnn).text, '按你要求已达标。');

  const sysOnly =
    'The following is a <SYSTEM_MESSAGE> not actually sent by the user. It is provided by the system.\n\n' +
    '<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-29T11:00:05Z sender=abc/task-2225 content=Task id "abc/task-2225" finished with result:\ntruncated';
  const res = sanitizeAssistantText(sysOnly);
  assert.equal(res.text, '');
  assert.deepEqual(res.systemSummaries, ['后台任务已完成 (task-2225)']);

  const proseMention = '如果正文里提到 <SYSTEM_MESSAGE> 标签不要误删</SYSTEM_MESSAGE>';
  assert.equal(sanitizeAssistantText(proseMention).text, proseMention);
});
