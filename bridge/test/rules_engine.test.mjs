import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { WebSocketServer } from 'ws';
import { ACTION_MAP, getCatalogMeta, RULE_RECIPES, TRIGGER_MAP } from '../rules_catalog.mjs';
import {
  callJarvisLlm,
  compileSafeRegex,
  computeNextMidnightUnixSeconds,
  fetchCustomHttpQuota,
  fetchSub2ApiQuota,
  interpolateTemplate,
  isInTimeWindow,
  matchesCron,
  normalizeCapclipWsUrl,
  parseJsonObject,
  readCodexRelayConfig,
  resolveQuotaPreset,
  sendCapclipNotify,
} from '../rules_integrations.mjs';
import { createRulesEngine } from '../rules_engine.mjs';

function makeTempDir() {
  return mkdtempSync(join(tmpdir(), 'vibehub-rules-'));
}

function makeHarness(overrides = {}) {
  const dir = makeTempDir();
  const calls = {
    sent: [],
    newThreads: [],
    queueAdd: [],
    queueStart: [],
    interrupted: [],
    branched: [],
    released: [],
    providers: [],
    events: [],
    capclip: [],
    llm: [],
    journal: [],
    backups: [],
    compactGuard: [],
    changed: [],
    fetches: [],
  };
  let now = 1_766_880_000_000; // fixed deterministic baseline
  let quotaState = {
    loggedIn: true,
    planType: 'plus',
    allowed: true,
    limitReached: false,
    primaryUsedPct: 40,
    primaryResetAt: Math.floor((now + 3600_000) / 1000),
    secondaryUsedPct: 25,
    secondaryResetAt: Math.floor((now + 7 * 86400_000) / 1000),
  };
  let agyState = { available: true, loggedIn: true, lines: ['ok'] };
  const threadInfoMap = new Map([
    ['t-1', { id: 't-1', title: '部署修复', cwd: 'C:/repo', provider: 'codex', isActive: false, writerLocked: false, lastActivityAtMs: now - 3600_000, lastOutputAtMs: now - 180_000, activeTurnStartedAtMs: now - 400_000, turnCount: 25, queueLength: 0 }],
  ]);

  const engine = createRulesEngine({
    codexHome: dir,
    hostId: 'pc-main',
    hostName: 'MainPC',
    eventBus: {
      emit: (type, payload) => {
        const evt = { id: `evt-${calls.events.length + 1}`, type, ...payload };
        calls.events.push(evt);
        return evt;
      },
    },
    chatgpt: { getQuota: async () => ({ ...quotaState }) },
    antigravity: { getUsage: async () => ({ ...agyState }) },
    jarvisJournal: { append: (entries) => calls.journal.push(...entries) },
    backupMgr: { createBackup: (args) => { calls.backups.push(args); return { id: 'bk-1' }; } },
    autoCompactGuard: { setEnabled: (v) => { calls.compactGuard.push(v); return { blockAutoCompact: v }; } },
    getThreadInfo: (tid) => threadInfoMap.get(tid) || null,
    sendMessage: async (args) => { calls.sent.push(args); return { ok: true, id: 'm-1' }; },
    startNewThread: async (args) => { calls.newThreads.push(args); return { threadId: 't-new' }; },
    queueAdd: async (args) => { calls.queueAdd.push(args); return { queueId: 'q-1' }; },
    queueStart: async (args) => { calls.queueStart.push(args); return { ok: true }; },
    interruptThread: async (tid) => { calls.interrupted.push(tid); return { interrupted: true }; },
    branchThread: async (args) => { calls.branched.push(args); return { threadId: 't-branch' }; },
    releaseWriter: async (tid) => { calls.released.push(tid); return { ok: true }; },
    setThreadProvider: (tid, p) => calls.providers.push({ tid, p }),
    onRulesChanged: (info) => calls.changed.push(info),
    capclipSender: async (payload) => { calls.capclip.push(payload); return { ok: true }; },
    llmCaller: async (args) => {
      calls.llm.push(args);
      if (overrides.llmReply) return overrides.llmReply(args);
      return { model: 'test-model', content: '{"matched":true,"confidence":0.92,"reason":"tests passed"}' };
    },
    fetchImpl: async (url, init) => {
      calls.fetches.push({ url, init });
      return new Response(JSON.stringify({ ok: true }), { status: 200 });
    },
    nowFn: () => now,
    enableSystemCommands: false,
    ...overrides.engineOptions,
  });

  return {
    dir,
    calls,
    engine,
    threadInfoMap,
    getNow: () => now,
    setNow: (ms) => { now = ms; },
    advance: (ms) => { now += ms; },
    setQuota: (patch) => { quotaState = { ...quotaState, ...patch }; },
    setAgy: (patch) => { agyState = { ...agyState, ...patch }; },
    cleanup: () => rmSync(dir, { recursive: true, force: true }),
  };
}

test('catalog has 37 triggers, 48 actions, unique ids, and valid recipes', () => {
  const meta = getCatalogMeta();
  assert.equal(meta.triggers.length, 37);
  assert.equal(meta.actions.length, 48);
  assert.equal(TRIGGER_MAP.size, 37);
  assert.equal(ACTION_MAP.size, 48);
  for (const r of RULE_RECIPES) {
    assert.ok(TRIGGER_MAP.has(r.trigger.type), `recipe ${r.id} has unknown trigger ${r.trigger.type}`);
    for (const a of r.actions) {
      assert.ok(ACTION_MAP.has(a.type), `recipe ${r.id} has unknown action ${a.type}`);
    }
  }
});

test('template interpolation, safe regex, cron, time window, and json extraction', () => {
  assert.equal(interpolateTemplate('hi {{match.0}} / {{missing.x}} / {{nested.a}}', { match: { 0: 'OK' }, nested: { a: 7 } }), 'hi OK /  / 7');
  assert.ok(compileSafeRegex('abc\\d+', 'i').test('ABC123'));
  assert.throws(() => compileSafeRegex('a'.repeat(501)), /过长/);
  assert.deepEqual(parseJsonObject('```json\n{"matched":true,"score":8}\n```'), { matched: true, score: 8 });
  assert.deepEqual(parseJsonObject('prefix {"a":1} suffix'), { a: 1 });
  assert.equal(parseJsonObject('not json'), null);

  const d = new Date(2026, 11, 28, 9, 30, 0).getTime(); // Mon 09:30 local
  assert.equal(matchesCron('30 9 * * 1-5', d), true);
  assert.equal(matchesCron('0 9 * * 1-5', d), false);
  assert.equal(isInTimeWindow(new Date(2026, 11, 28, 23, 30).getTime(), '23:00', '06:00'), true);
  assert.equal(isInTimeWindow(new Date(2026, 11, 28, 12, 0).getTime(), '23:00', '06:00'), false);
  assert.equal(normalizeCapclipWsUrl('http://127.0.0.1:8765'), 'ws://127.0.0.1:8765/ws');
  assert.equal(normalizeCapclipWsUrl('https://sync.example.com/app'), 'wss://sync.example.com/app/ws');
});

test('resolveQuotaPreset converts unix seconds to editable reset options', async () => {
  const now = 1_766_880_000_000;
  const preset = await resolveQuotaPreset({
    now,
    chatgpt: {
      getQuota: async () => ({
        loggedIn: true,
        primaryUsedPct: 91,
        primaryResetAt: Math.floor((now + 1800_000) / 1000),
        secondaryUsedPct: 60,
        secondaryResetAt: Math.floor((now + 86400_000) / 1000),
      }),
    },
    antigravity: { getUsage: async () => ({ available: true, loggedIn: true, lines: [] }) },
  });
  assert.equal(preset.options.length, 2);
  assert.equal(preset.options[0].id, 'primary');
  assert.equal(preset.options[0].bufferSeconds, 30);
  assert.equal(preset.options[0].suggestedAtMs, preset.options[0].resetAtMs + 30_000);
  assert.equal(preset.options[1].id, 'secondary');
  assert.equal(preset.options[1].bufferSeconds, 60);
});

test('sendCapclipNotify speaks Capclip sync_server v1 notify protocol', async () => {
  const received = [];
  const wss = new WebSocketServer({ port: 0, path: '/ws' });
  await new Promise((r) => wss.once('listening', r));
  const { port } = wss.address();
  wss.on('connection', (ws) => {
    ws.on('message', (raw) => {
      const msg = JSON.parse(raw.toString());
      received.push(msg);
      if (msg.type === 'hello') {
        ws.send(JSON.stringify({ type: 'welcome', session_id: 's1', last_seq: 0 }));
      }
    });
  });
  try {
    const res = await sendCapclipNotify({
      wsUrl: `ws://127.0.0.1:${port}/ws`,
      groupId: 'grp-1',
      clientId: 'bridge-test',
      userId: 'K60',
      title: '测试标题',
      text: '测试正文',
      source: 'vibe-hub',
      category: 'automation',
      score: 8,
      caprecord: true,
    });
    assert.equal(res.ok, true);
    assert.equal(received[0].type, 'hello');
    assert.equal(received[0].group_id, 'grp-1');
    assert.equal(received[1].type, 'event');
    assert.equal(received[1].event.kind, 'notify');
    assert.equal(received[1].event.payload.title, '测试标题');
    assert.equal(received[1].event.payload.score, 8);
    assert.equal(received[1].event.payload.caprecord, true);
  } finally {
    wss.close();
  }
});

test('callJarvisLlm reuses jarvis-model.json config and optional apiKey', async () => {
  const dir = makeTempDir();
  try {
    writeFileSync(join(dir, 'jarvis-model.json'), JSON.stringify({
      base: 'https://llm.local/v1/',
      model: 'qwen-test',
      apiKey: 'secret-key',
    }));
    let captured;
    const res = await callJarvisLlm({
      codexHome: dir,
      prompt: 'hi',
      fetchImpl: async (url, init) => {
        captured = { url, init };
        return new Response(JSON.stringify({
          model: 'qwen-test',
          choices: [{ message: { content: '{"matched":true}' } }],
        }), { status: 200 });
      },
    });
    assert.equal(captured.url, 'https://llm.local/v1/chat/completions');
    assert.equal(captured.init.headers.Authorization, 'Bearer secret-key');
    assert.equal(res.content, '{"matched":true}');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('persistence, secret masking, attachment roundtrip, and cleanup on delete', async () => {
  const h = makeHarness();
  try {
    h.engine.saveConfig({ capclipWsUrl: 'ws://127.0.0.1:8765/ws', capclipGroupId: 'g1', llmApiKey: 'super-secret' });
    assert.equal(h.engine.getConfig().llmApiKey, '***');
    assert.equal(h.engine.getConfig().hasLlmApiKey, true);

    const rule = h.engine.createRule({
      name: '带附件延迟发',
      scope: 'thread',
      threadId: 't-1',
      draftText: '请看附件',
      attachments: [{ kind: 'file', name: 'note.txt', mime: 'text/plain', dataBase64: Buffer.from('hello world').toString('base64') }],
      trigger: { type: 'time.delay', config: { delaySeconds: 60 } },
      actions: [{ type: 'chat.send_draft', config: { useRuleAttachments: true } }],
      oneShot: true,
    });
    assert.equal(rule.attachmentCount, 1);

    // Trigger via advance + tick
    h.advance(61_000);
    const fired = await h.engine.tick();
    assert.equal(fired.length, 1);
    assert.equal(h.calls.sent.length, 1);
    assert.equal(h.calls.sent[0].attachments.length, 1);
    assert.equal(Buffer.from(h.calls.sent[0].attachments[0].dataBase64, 'base64').toString('utf8'), 'hello world');
    assert.equal(h.engine.getRule(rule.id).enabled, false); // oneShot disabled

    // Reload engine from disk and verify persistence
    const reloaded = createRulesEngine({ codexHome: h.dir, enableSystemCommands: false });
    assert.equal(reloaded.listRules().length, 1);
    assert.equal(reloaded.getRule(rule.id).runCount, 1);
    assert.equal(reloaded.listLogs().length, 1);

    // Delete cleans attachment folder
    const attDir = join(h.dir, 'rule-attachments', rule.id);
    assert.equal(existsSync(attDir), true);
    h.engine.deleteRule(rule.id);
    assert.equal(existsSync(attDir), false);
  } finally {
    h.cleanup();
  }
});

test('regex capture groups pass into chat.send and notify.capclip templates', async () => {
  const h = makeHarness();
  try {
    h.engine.createRule({
      name: '正则命中通知',
      scope: 'thread',
      threadId: 't-1',
      trigger: { type: 'reply.regex', config: { pattern: 'BUILD_ID=(\\w+)', flags: '' } },
      actions: [
        { type: 'notify.capclip', config: { title: '完成 {{match.1}}', text: '捕获={{match.0}}', score: 9 } },
        { type: 'chat.send', config: { text: '请验证构建 {{match.1}}' } },
      ],
    });
    // Non-matching reply ignored
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'still building' })).length, 0);
    // Different thread ignored
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-other', text: 'BUILD_ID=abc' })).length, 0);
    // Matching reply triggers both actions
    const fired = await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'Done! BUILD_ID=v42' });
    assert.equal(fired.length, 1);
    assert.equal(h.calls.capclip[0].title, '完成 v42');
    assert.equal(h.calls.capclip[0].text, '捕获=BUILD_ID=v42');
    assert.equal(h.calls.sent[0].text, '请验证构建 v42');
  } finally {
    h.cleanup();
  }
});

test('quota.primary_reset fires once on recovery and does not double-fire', async () => {
  const h = makeHarness();
  try {
    const resetAtSec = Math.floor((h.getNow() + 60_000) / 1000);
    h.setQuota({ limitReached: true, allowed: false, primaryResetAt: resetAtSec });
    h.engine.createRule({
      name: '5h恢复后发送',
      scope: 'global',
      oneShot: false,
      trigger: { type: 'quota.primary_reset', config: { bufferSeconds: 10, requirePreviouslyLimited: true } },
      actions: [{ type: 'chat.new_thread', config: { cwd: 'C:/repo', text: 'resume task' } }],
    });

    // Baseline poll records resetAt and sees limited=true
    assert.equal((await h.engine.tick()).length, 0);
    // Before buffer passes
    h.advance(65_000);
    assert.equal((await h.engine.tick()).length, 0);
    // After reset + buffer
    h.advance(10_000);
    h.setQuota({ limitReached: false, allowed: true, primaryResetAt: resetAtSec });
    assert.equal((await h.engine.tick()).length, 1);
    assert.equal(h.calls.newThreads.length, 1);
    // Next tick on same reset window must NOT double-fire
    h.advance(5_000);
    assert.equal((await h.engine.tick()).length, 0);
  } finally {
    h.cleanup();
  }
});

test('quota.primary_reset still fires when latest poll transiently omits resetAt after capture', async () => {
  const h = makeHarness();
  try {
    const resetAtSec = Math.floor((h.getNow() + 60_000) / 1000);
    h.setQuota({ limitReached: false, allowed: true, primaryResetAt: resetAtSec });
    h.engine.createRule({
      name: '5h恢复后发送(空值兜底)',
      scope: 'global',
      oneShot: true,
      trigger: { type: 'quota.primary_reset', config: { bufferSeconds: 30, requirePreviouslyLimited: false } },
      actions: [{ type: 'chat.new_thread', config: { cwd: 'C:/repo', text: 'resume fallback' } }],
    });

    // Baseline captures lastResetPrimaryMs
    assert.equal((await h.engine.tick()).length, 0);
    // Past due AND latest poll returns null primaryResetAt
    h.advance(95_000);
    h.setQuota({ limitReached: false, allowed: true, primaryResetAt: null });
    assert.equal((await h.engine.tick()).length, 1);
    assert.equal(h.calls.newThreads.length, 1);
  } finally {
    h.cleanup();
  }
});

test('LLM judge, intent classify, score threshold, and extract_json actions', async () => {
  const h = makeHarness({
    llmReply: ({ prompt }) => {
      if (prompt.includes('Classify')) {
        return { model: 'm', content: '{"category":"blocked","confidence":0.9,"reason":"needs token"}' };
      }
      if (prompt.includes('Score')) {
        return { model: 'm', content: '{"score":8,"reason":"risky migration"}' };
      }
      if (prompt.includes('Extract JSON')) {
        return { model: 'm', content: '{"status":"ready","owner":"alice"}' };
      }
      return { model: 'm', content: '{"matched":true,"confidence":0.95,"reason":"all tests green"}' };
    },
  });
  try {
    h.engine.createRule({
      name: 'LLM判定',
      scope: 'thread',
      threadId: 't-1',
      trigger: { type: 'llm.judge_reply', config: { prompt: '是否完成', minConfidence: 0.7 } },
      actions: [
        { type: 'llm.extract_json', config: { schemaHint: '{"status":"","owner":""}' } },
        { type: 'chat.send', config: { text: '状态={{extracted.status}}, 原因={{llm.reason}}' } },
      ],
    });
    h.engine.createRule({
      name: 'LLM分类',
      scope: 'thread',
      threadId: 't-1',
      trigger: { type: 'llm.classify_intent', config: { targetCategories: ['blocked'] } },
      actions: [{ type: 'notify.vibehub_event', config: { eventType: 'custom.blocked', summary: '{{llm.category}}:{{llm.reason}}' } }],
    });
    h.engine.createRule({
      name: 'LLM评分',
      scope: 'thread',
      threadId: 't-1',
      trigger: { type: 'llm.score_threshold', config: { criteria: '风险', operator: '>=', threshold: 7 } },
      actions: [{ type: 'thread.set_note', config: { text: '风险分={{llm.score}}' } }],
    });
    const fired = await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'done with migration' });
    assert.equal(fired.length, 3);
    assert.equal(h.calls.sent[0].text, '状态=ready, 原因=all tests green');
    assert.equal(h.calls.events.some((e) => e.type === 'custom.blocked' && e.summary === 'blocked:needs token'), true);
    assert.equal(h.calls.journal[0].response, '风险分=8');
    assert.equal(h.calls.journal[0].kind, 'result');
    assert.ok(h.calls.journal[0].id);
  } finally {
    h.cleanup();
  }
});

test('compound conditions, cooldown, quiet hours, dryRun, pause, and chain depth guard', async () => {
  const h = makeHarness();
  try {
    const r = h.engine.createRule({
      name: '复合规则',
      scope: 'thread',
      threadId: 't-1',
      conditionMode: 'all',
      cooldownSeconds: 120,
      trigger: { type: 'reply.contains', config: { keywords: ['done'], matchMode: 'all' } },
      conditions: [{ type: 'reply.code_block', config: { language: 'diff' } }],
      actions: [{ type: 'notify.vibehub_event', config: { summary: 'matched' } }],
    });
    // Only one condition matches
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'done without diff' })).length, 0);
    // Both match
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'done\n```diff\n+1\n```' })).length, 1);
    // Cooldown blocks immediate second trigger
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'done\n```diff\n+2\n```' })).length, 0);
    // Dry run does not mutate runCount
    const dr = await h.engine.runNow(r.id, { dryRun: true });
    assert.equal(dr.ok, true);
    assert.equal(h.engine.getRule(r.id).runCount, 1);

    // Pause blocks everything
    h.engine.saveConfig({ paused: true });
    h.advance(200_000);
    assert.equal((await h.engine.onEvent({ type: 'assistant.reply', threadId: 't-1', text: 'done\n```diff\n+3\n```' })).length, 0);
    h.engine.saveConfig({ paused: false });

    // Chain loop guard prevents infinite recursion
    const a = h.engine.createRule({
      name: 'ChainA',
      scope: 'global',
      trigger: { type: 'manual.now', config: {} },
      actions: [{ type: 'rule.trigger', config: { ruleId: '' } }],
    });
    h.engine.updateRule(a.id, { actions: [{ type: 'rule.trigger', config: { ruleId: a.id } }] });
    const chainRes = await h.engine.runNow(a.id);
    assert.equal(chainRes.ok, false);
    assert.match(chainRes.log.error, /最大深度/);
  } finally {
    h.cleanup();
  }
});

test('webhook trigger, file.append_log sandbox, backup, compact guard, handoff, and feedback loop safety', async () => {
  const h = makeHarness();
  try {
    const wh = h.engine.createRule({
      name: 'CI Webhook',
      scope: 'global',
      trigger: { type: 'webhook.received', config: { expectedSource: 'github' } },
      actions: [
        { type: 'file.append_log', config: { fileName: '../../evil.log', line: 'ok {{event.source}}' } },
        { type: 'backup.create', config: { note: 'auto' } },
        { type: 'thread.compact_guard', config: { blockAutoCompact: true } },
        { type: 'provider.handoff', config: { threadId: 't-1', toProvider: 'antigravity' } },
      ],
    });
    const wrong = await h.engine.triggerWebhook(wh.id, { source: 'other' });
    assert.equal(wrong.skipped, true);

    const ok = await h.engine.triggerWebhook(wh.id, { source: 'github', text: 'passed' });
    assert.equal(ok.ok, true);
    // File must be sanitized inside <codexHome>/rule-outputs/evil.log
    const logContent = readFileSync(join(h.dir, 'rule-outputs', 'evil.log'), 'utf8');
    assert.equal(logContent.trim(), 'ok github');
    assert.equal(h.calls.backups.length, 1);
    assert.deepEqual(h.calls.compactGuard, [true]);
    assert.deepEqual(h.calls.providers, [{ tid: 't-1', p: 'antigravity' }]);

    // Rule events emitted by engine must not re-enter event evaluation
    assert.equal((await h.engine.onEvent({ type: 'rule.triggered', threadId: 't-1', text: 'loop' })).length, 0);
  } finally {
    h.cleanup();
  }
});

test('time.idle_for, queue.drained, turn.failed, prompt.waiting, file.changed, thread.created, and quota thresholds', async () => {
  const h = makeHarness();
  try {
    h.engine.createRule({ name: 'idle', scope: 'thread', threadId: 't-1', trigger: { type: 'time.idle_for', config: { idleMinutes: 30 } }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'idle' } }] });
    h.engine.createRule({ name: 'qdrain', scope: 'thread', threadId: 't-1', trigger: { type: 'queue.drained', config: {} }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'drained' } }] });
    h.engine.createRule({ name: 'qhigh', scope: 'global', oneShot: true, trigger: { type: 'quota.used_above', config: { window: 'primary', percent: 80 } }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'high' } }] });
    h.engine.createRule({ name: 'fail', scope: 'global', trigger: { type: 'turn.failed', config: { errorPattern: 'timeout' } }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'failed' } }] });
    h.engine.createRule({ name: 'prompt', scope: 'global', trigger: { type: 'prompt.waiting', config: {} }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'prompt' } }] });
    h.engine.createRule({ name: 'file', scope: 'global', trigger: { type: 'file.changed', config: { pathPattern: '\\.sql$' } }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'sql' } }] });
    h.engine.createRule({ name: 'created', scope: 'global', trigger: { type: 'thread.created', config: { projectPattern: 'repo' } }, actions: [{ type: 'notify.vibehub_event', config: { summary: 'created' } }] });

    // queue had items then drained
    h.threadInfoMap.get('t-1').queueLength = 2;
    h.setQuota({ primaryUsedPct: 90 });
    await h.engine.tick();
    assert.equal(h.calls.events.some((e) => e.summary === 'idle'), true);
    assert.equal(h.calls.events.some((e) => e.summary === 'high'), true);

    h.threadInfoMap.get('t-1').queueLength = 0;
    await h.engine.tick();
    assert.equal(h.calls.events.some((e) => e.summary === 'drained'), true);

    await h.engine.onEvent({ type: 'turn.failed', threadId: 't-1', error: 'Request timeout after 30s' });
    await h.engine.onEvent({ type: 'prompt.waiting', threadId: 't-1', summary: '需要审批' });
    await h.engine.onEvent({ type: 'file.changed', threadId: 't-1', files: ['db/migration.sql'] });
    await h.engine.onEvent({ type: 'thread.created', threadId: 't-2', cwd: 'C:/repo' });

    for (const expected of ['failed', 'prompt', 'sql', 'created']) {
      assert.equal(h.calls.events.some((e) => e.summary === expected), true, `missing event ${expected}`);
    }
  } finally {
    h.cleanup();
  }
});

test('readCodexRelayConfig parses auth.json OPENAI_API_KEY and config.toml base_url', () => {
  const dir = makeTempDir();
  try {
    writeFileSync(join(dir, 'auth.json'), JSON.stringify({ OPENAI_API_KEY: 'sk-test-123456' }));
    writeFileSync(
      join(dir, 'config.toml'),
      [
        'model_provider = "OpenAI"',
        '[model_providers.OpenAI]',
        'base_url = "https://relay.example.org/v1"',
        'experimental_bearer_token = "sk-fallback"',
      ].join('\n'),
    );
    const cfg = readCodexRelayConfig(dir);
    assert.equal(cfg.hasOAuthToken, false);
    assert.equal(cfg.apiKey, 'sk-test-123456');
    assert.equal(cfg.baseUrl, 'https://relay.example.org/v1');
    assert.equal(cfg.providerName, 'OpenAI');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('fetchSub2ApiQuota and auto resolveQuotaPreset parse daily/weekly USD usage and reset times', async () => {
  const dir = makeTempDir();
  try {
    writeFileSync(join(dir, 'auth.json'), JSON.stringify({ OPENAI_API_KEY: 'sk-sub2api-mock' }));
    writeFileSync(
      join(dir, 'config.toml'),
      'model_provider = "OpenAI"\n[model_providers.OpenAI]\nbase_url = "https://relay.example.org/v1"\n',
    );
    const nowMs = Date.parse('2026-12-28T00:31:00+08:00');
    let seenUrl = '';
    let seenAuth = '';
    const mockFetch = async (url, init) => {
      seenUrl = String(url);
      seenAuth = init?.headers?.Authorization || '';
      return {
        ok: true,
        status: 200,
        json: async () => ({
          isValid: true,
          planName: 'demo-plan',
          remaining: 0.79,
          unit: 'USD',
          subscription: {
            daily_limit_usd: 300,
            daily_usage_usd: 2.12449,
            weekly_limit_usd: 300,
            weekly_usage_usd: 299.20767,
            weekly_window_start: '2026-12-27T16:49:31+08:00',
            monthly_limit_usd: null,
            expires_at: '2027-01-23T11:44:39+08:00',
          },
        }),
      };
    };

    const res = await resolveQuotaPreset({
      codexHome: dir,
      quotaSources: { codex: { mode: 'auto' } },
      fetchImpl: mockFetch,
      now: nowMs,
    });
    assert.equal(seenUrl, 'https://relay.example.org/v1/usage');
    assert.equal(seenAuth, 'Bearer sk-sub2api-mock');
    assert.equal(res.codex.source, 'sub2api');
    assert.equal(res.codex.planType, 'demo-plan');
    assert.equal(res.codex.allowed, true);
    assert.equal(res.codex.limitReached, false);
    assert.equal(res.codex.primaryUsedPct, 0.7);
    assert.equal(res.codex.secondaryUsedPct, 99.7);
    assert.equal(
      res.codex.primaryResetAt,
      computeNextMidnightUnixSeconds(nowMs, '2026-12-27T16:49:31+08:00'),
    );
    assert.equal(
      res.codex.secondaryResetAt,
      Math.floor(Date.parse('2027-01-03T16:49:31+08:00') / 1000),
    );
    assert.equal(res.options.length, 2);
    assert.equal(res.options[0].label, '下次每日额度恢复');
    assert.equal(res.options[1].label, '下次每周额度恢复');
    assert.equal(res.options[0].unit, 'USD');

    // Direct exhaustion check
    const exhausted = await fetchSub2ApiQuota({
      codexHome: dir,
      sourceConfig: { mode: 'sub2api', url: 'https://relay.example.org/v1/usage' },
      now: nowMs,
      fetchImpl: async () => ({
        ok: true,
        json: async () => ({
          isValid: true,
          remaining: 0,
          subscription: {
            daily_limit_usd: 300,
            daily_usage_usd: 10,
            weekly_limit_usd: 300,
            weekly_usage_usd: 300,
            weekly_window_start: '2026-12-27T16:49:31+08:00',
          },
        }),
      }),
    });
    assert.equal(exhausted.allowed, false);
    assert.equal(exhausted.limitReached, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('fetchCustomHttpQuota maps dot paths and saveConfig masks per-harness quota apiKey', async () => {
  const custom = await fetchCustomHttpQuota({
    sourceConfig: {
      mode: 'custom_http',
      url: 'https://custom.example.org/quota',
      apiKey: 'secret-token',
      authHeader: 'X-Api-Key',
      authPrefix: '',
      dailyUsagePath: 'data.daily.used',
      dailyLimitPath: 'data.daily.limit',
      primaryResetAtPath: 'data.daily.resetIso',
      allowedPath: 'data.ok',
      planNamePath: 'data.tier',
    },
    fetchImpl: async (_url, init) => {
      assert.equal(init.headers['X-Api-Key'], 'secret-token');
      return {
        ok: true,
        json: async () => ({
          data: {
            ok: true,
            tier: 'pro',
            daily: { used: 40, limit: 100, resetIso: '2026-12-29T00:00:00Z' },
          },
        }),
      };
    },
  });
  assert.equal(custom.source, 'custom_http');
  assert.equal(custom.planType, 'pro');
  assert.equal(custom.primaryUsedPct, 40);
  assert.equal(custom.allowed, true);
  assert.equal(custom.primaryResetAt, Math.floor(Date.parse('2026-12-29T00:00:00Z') / 1000));

  const h = makeHarness({
    engineOptions: {
      fetchImpl: async () => ({
        ok: true,
        json: async () => ({
          isValid: true,
          planName: 'relay-test',
          remaining: 10,
          subscription: {
            daily_limit_usd: 100,
            daily_usage_usd: 85,
            weekly_limit_usd: 500,
            weekly_usage_usd: 100,
            weekly_window_start: '2026-12-27T16:49:31+08:00',
          },
        }),
      }),
    },
  });
  try {
    const saved = h.engine.saveConfig({
      quotaSources: {
        codex: { mode: 'sub2api', url: 'https://relay.example.org/v1/usage', apiKey: 'sk-keep-me', authPrefix: 'Bearer ' },
      },
    });
    assert.equal(saved.quotaSources.codex.apiKey, '***');
    assert.equal(saved.quotaSources.codex.hasApiKey, true);
    assert.equal(saved.quotaSources.codex.authPrefix, 'Bearer ');

    // Sending '***' must preserve original key rather than overwriting it
    const saved2 = h.engine.saveConfig({
      quotaSources: {
        codex: { mode: 'sub2api', url: 'https://relay.example.org/v1/usage', apiKey: '***' },
      },
    });
    assert.equal(saved2.quotaSources.codex.hasApiKey, true);
    const rawCfg = JSON.parse(readFileSync(join(h.dir, 'automation-rules-config.json'), 'utf8'));
    assert.equal(rawCfg.quotaSources.codex.apiKey, 'sk-keep-me');

    // Polling quota rule triggers against Sub2API quota
    h.engine.createRule({
      name: 'daily high',
      scope: 'global',
      oneShot: true,
      trigger: { type: 'quota.used_above', config: { window: 'primary', percent: 80 } },
      actions: [{ type: 'notify.vibehub_event', config: { summary: 'sub2api-high' } }],
    });
    await h.engine.tick();
    assert.equal(h.calls.events.some((e) => e.summary === 'sub2api-high'), true);
  } finally {
    h.cleanup();
  }
});
