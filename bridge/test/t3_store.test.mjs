import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createT3Store } from '../t3_store.mjs';

function makeTempT3Db() {
  const dir = mkdtempSync(join(tmpdir(), 'vibe-hub-t3-'));
  const dbPath = join(dir, 'statev2.sqlite');
  const db = new DatabaseSync(dbPath);
  db.exec(`
    CREATE TABLE projection_projects (
      project_id TEXT PRIMARY KEY,
      title TEXT,
      workspace_root TEXT
    );
    CREATE TABLE orchestration_v2_projection_threads (
      thread_id TEXT PRIMARY KEY,
      project_id TEXT,
      title TEXT,
      default_provider TEXT,
      created_at TEXT,
      updated_at TEXT,
      deleted_at TEXT,
      archived_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_messages (
      message_id TEXT PRIMARY KEY,
      thread_id TEXT,
      role TEXT,
      streaming INTEGER,
      created_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_runs (
      run_id TEXT PRIMARY KEY,
      thread_id TEXT,
      status TEXT,
      requested_at TEXT,
      completed_at TEXT
    );
    CREATE TABLE orchestration_v2_projection_turn_items (
      turn_item_id TEXT PRIMARY KEY,
      thread_id TEXT,
      type TEXT,
      status TEXT,
      ordinal INTEGER,
      updated_at TEXT,
      payload_json TEXT
    );
    INSERT INTO projection_projects VALUES ('p1', 'Capable', 'C:\\Projects\\Capable');
  `);
  return {
    dir,
    db,
    cleanup: () => {
      try { db.close(); } catch {}
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

test('t3_store reports waiting runs and background command executions as active with real activeSince', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  const store = createT3Store(dir);
  try {
    const runStart = '2026-12-25T06:10:00.000Z';
    const cmdStart = '2026-12-25T06:15:30.000Z';
    const msgTime = '2026-12-25T06:09:00.000Z';

    // Thread 1: waiting run
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-waiting', 'p1', 'Waiting Thread', 'antigravity', ?, ?, NULL, NULL, '{}')`).run(msgTime, runStart);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m1', 't-waiting', 'user', 0, ?, '{"text":"hi"}')`).run(msgTime);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r1', 't-waiting', 'waiting', ?, NULL)`).run(runStart);

    // Thread 2: completed run, but background command_execution still running with payload.input
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-bg', 'p1', 'BG Thread', 'antigravity', ?, ?, NULL, NULL, '{}')`).run(msgTime, cmdStart);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m2', 't-bg', 'assistant', 0, ?, '{"text":"compiling"}')`).run(msgTime);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r2', 't-bg', 'completed', ?, ?)`).run(msgTime, cmdStart);
    db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES ('ti-bg', 't-bg', 'command_execution', 'running', 1, ?, ?)`).run(
      cmdStart,
      JSON.stringify({ title: 'Ran command', startedAt: cmdStart, input: 'pio run -e esp32s3' }),
    );

    // Thread 3: stale todo_list marked running should NOT make thread active
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-stale', 'p1', 'Stale Todo Thread', 'antigravity', ?, ?, NULL, NULL, '{}')`).run(msgTime, msgTime);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m3', 't-stale', 'assistant', 0, ?, '{"text":"done"}')`).run(msgTime);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r3', 't-stale', 'completed', ?, ?)`).run(msgTime, msgTime);
    db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES ('ti-todo', 't-stale', 'todo_list', 'running', 1, ?, '{}')`).run(msgTime);

    const list = Object.fromEntries(store.listThreads().map((t) => [t.id, t]));

    assert.equal(list['t3:t-waiting'].status, 'active');
    assert.equal(list['t3:t-waiting'].activeSince, Math.floor(Date.parse(runStart) / 1000));

    assert.equal(list['t3:t-bg'].status, 'active');
    assert.equal(list['t3:t-bg'].activeSince, Math.floor(Date.parse(cmdStart) / 1000));
    assert.ok(list['t3:t-bg'].updatedAt >= Math.floor(Date.parse(cmdStart) / 1000));

    assert.equal(list['t3:t-stale'].status, 'idle');
    assert.equal(list['t3:t-stale'].activeSince, null);

    // Verify readThread also exposes activeSince and command input text
    const detail = store.readThread('t3:t-bg');
    assert.equal(detail.status, 'active');
    assert.equal(detail.activeSince, Math.floor(Date.parse(cmdStart) / 1000));
    const tool = detail.items.find((it) => it.id === 'ti-bg');
    assert.ok(tool);
    assert.equal(tool.status, 'inProgress');
    assert.match(tool.detail, /pio run -e esp32s3/);
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store exposes pinned status and forkedFrom parent lineage', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  const store = createT3Store(dir);
  try {
    const ts = '2026-12-26T08:00:00.000Z';
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('parent-1', 'p1', 'Parent Thread', 'antigravity', ?, ?, NULL, NULL, ?)`).run(
      ts,
      ts,
      JSON.stringify({ pinnedAt: ts }),
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('child-1', 'p1', 'Child Branch', 'codex', ?, ?, NULL, NULL, ?)`).run(
      ts,
      ts,
      JSON.stringify({
        forkedFrom: { type: 'run', threadId: 'parent-1', runId: 'run:1' },
        lineage: { parentThreadId: 'parent-1', relationshipToParent: 'fork' },
      }),
    );

    const list = Object.fromEntries(store.listThreads().map((t) => [t.id, t]));
    assert.equal(list['t3:parent-1'].pinned, true);
    assert.equal(list['t3:child-1'].pinned, false);
    assert.deepEqual(list['t3:child-1'].forkedFrom, {
      threadId: 't3:parent-1',
      title: 'Parent Thread',
      runId: 'run:1',
    });

    const detail = store.readThread('t3:child-1');
    assert.deepEqual(detail.forkedFrom, {
      threadId: 't3:parent-1',
      title: 'Parent Thread',
      runId: 'run:1',
    });
  } finally {
    store.close();
    cleanup();
  }
});

test('pages messages and tools with identical timestamps without dropping older replies', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  const store = createT3Store(dir);
  try {
    const time = '2026-12-25T06:10:00.000Z';
    db.prepare("INSERT INTO orchestration_v2_projection_threads VALUES ('t', 'p1', 'Timeline', 'codex', ?, ?, NULL, NULL, '{}')").run(time, time);
    db.prepare("INSERT INTO orchestration_v2_projection_messages VALUES ('reply', 't', 'assistant', 0, ?, ?)").run(
      time, JSON.stringify({ text: 'See the video' }),
    );
    const insert = db.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?, 't', 'command_execution', 'completed', ?, ?, '{}')");
    for (let i = 0; i < 130; i++) insert.run(`command-${i}`, i, time);

    const first = store.readThread('t3:t');
    assert.equal(first.items.length, 120);
    assert.equal(first.more, true);
    const older = store.readThread('t3:t', first.before);
    assert.equal(older.more, false);
    assert.equal(older.items[0].text, 'See the video');
    assert.equal(new Set([...older.items, ...first.items].map(item => item.id)).size, 131);
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store listQueuedRuns picks running run as activeRunId, not newer queued runs', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  db.exec(`
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN ordinal INTEGER;
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN provider TEXT;
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN payload_json TEXT;
    ALTER TABLE orchestration_v2_projection_turn_items ADD COLUMN run_id TEXT;
  `);
  const store = createT3Store(dir);
  try {
    const t0 = '2026-12-29T10:11:52.000Z';
    const t1 = '2026-12-29T10:11:59.000Z';
    const t2 = '2026-12-29T10:12:08.000Z';
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-q', 'p1', 'Queue Thread', 'codex', ?, ?, NULL, NULL, '{}')`).run(t0, t2);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-run', 't-q', 'user', 0, ?, '{"text":"running task"}')`).run(t0);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-q1', 't-q', 'user', 0, ?, '{"text":"steer 1"}')`).run(t1);
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-q2', 't-q', 'user', 0, ?, '{"text":"steer 2"}')`).run(t2);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('run-30', 't-q', 'running', ?, NULL, 30, 'codex', '{"userMessageId":"m-run"}')`).run(t0);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('run-31', 't-q', 'queued', ?, NULL, 31, 'codex', '{"userMessageId":"m-q1","queuePosition":1}')`).run(t1);
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('run-32', 't-q', 'queued', ?, NULL, 32, 'codex', '{"userMessageId":"m-q2","queuePosition":2}')`).run(t2);

    const q = store.listQueuedRuns('t3:t-q');
    assert.equal(q.activeRunId, 'run-30');
    assert.equal(q.items.length, 2);
    assert.equal(q.items[0].runId, 'run-31');
    assert.equal(q.items[0].text, 'steer 1');
    assert.equal(q.items[1].runId, 'run-32');
    assert.equal(q.canSteer, true);
    assert.equal(q.canStart, false);
    assert.equal(q.canCancel, true);

    db.prepare(`
      UPDATE orchestration_v2_projection_runs
      SET status = 'interrupted', completed_at = ? WHERE run_id = 'run-30'
    `).run(t2);
    db.prepare(`
      UPDATE orchestration_v2_projection_runs
      SET status = 'cancelled', completed_at = ? WHERE run_id = 'run-32'
    `).run(t2);
    db.prepare(`
      INSERT INTO orchestration_v2_projection_turn_items
      VALUES ('tool-30', 't-q', 'command_execution', 'running', 1, ?, '{}', 'run-30')
    `).run(t2);
    const paused = store.readThread('t3:t-q');
    assert.equal(paused.status, 'paused');
    assert.equal(paused.activeSince, null);
    assert.equal(store.listThreads()[0].status, 'paused');
    assert.equal(store.listQueuedRuns('t3:t-q').canStart, true);

    db.exec("UPDATE orchestration_v2_projection_runs SET status = 'running' WHERE run_id = 'run-31'");
    assert.equal(store.readThread('t3:t-q').status, 'active');
    assert.equal(store.listThreads()[0].status, 'active');
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store finds import:codex takeover threads via findThreadByNativeId and lists only started ones', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  db.exec(`
    CREATE TABLE orchestration_v2_projection_provider_threads (
      thread_id TEXT,
      provider TEXT,
      payload_json TEXT
    );
  `);
  const store = createT3Store(dir);
  try {
    const ts = '2026-12-29T10:00:00.000Z';
    const nativeUntouched = 'codex-untouched-1';
    const nativeStarted = 'codex-started-2';

    // Untouched imported thread (no runs): hidden from listThreads, found by findThreadByNativeId.
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES (?, 'p1', 'Imported Untouched', 'codex', ?, ?, NULL, NULL, '{}')`).run(`import:codex:${nativeUntouched}`, ts, ts);
    db.prepare(`INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, 'codex', ?)`).run(
      `import:codex:${nativeUntouched}`,
      JSON.stringify({ nativeThreadRef: { driver: 'codex', nativeId: nativeUntouched } }),
    );
    // Non-import copy pointing to same native ID should lose to import:codex: canonical thread.
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('copy-uuid', 'p1', 'Copy Thread', 'codex', ?, ?, NULL, NULL, '{}')`).run(ts, '2026-12-29T11:00:00.000Z');
    db.prepare(`INSERT INTO orchestration_v2_projection_provider_threads VALUES ('copy-uuid', 'codex', ?)`).run(
      JSON.stringify({ nativeThreadRef: { driver: 'codex', nativeId: nativeUntouched } }),
    );

    // Imported thread with a T3 run: visible in listThreads and found by findThreadByNativeId.
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES (?, 'p1', 'Imported Started', 'codex', ?, ?, NULL, NULL, '{}')`).run(`import:codex:${nativeStarted}`, ts, ts);
    db.prepare(`INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, 'codex', ?)`).run(
      `import:codex:${nativeStarted}`,
      JSON.stringify({ nativeThreadRef: { driver: 'codex', nativeId: nativeStarted } }),
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('run-imp-1', ?, 'completed', ?, ?)`).run(`import:codex:${nativeStarted}`, ts, ts);

    const listIds = store.listThreads().map((t) => t.id);
    assert.ok(!listIds.includes(`t3:import:codex:${nativeUntouched}`));
    assert.ok(listIds.includes(`t3:import:codex:${nativeStarted}`));

    const foundUntouched = store.findThreadByNativeId(nativeUntouched);
    assert.ok(foundUntouched);
    assert.equal(foundUntouched.id, `t3:import:codex:${nativeUntouched}`);
    assert.deepEqual(foundUntouched.nativeThreadIds, [nativeUntouched]);

    const foundStarted = store.findThreadByNativeId(nativeStarted);
    assert.ok(foundStarted);
    assert.equal(foundStarted.id, `t3:import:codex:${nativeStarted}`);

    assert.equal(store.findThreadByNativeId('non-existent-id'), null);
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store surfaces error turn items and ignores deleted/archived fallback imports', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  const store = createT3Store(dir);
  try {
    const ts = '2026-12-29T11:59:26.396Z';
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-err', 'p1', 'Error Thread', 'codex', ?, ?, NULL, NULL, '{}')`).run(ts, ts);
    db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES ('ti-err', 't-err', 'error', 'failed', 1, ?, ?)`).run(
      ts,
      JSON.stringify({
        title: 'Provider turn failed to start',
        startedAt: ts,
        completedAt: ts,
        failure: {
          class: 'provider_error',
          message: 'This conversation is open in another Codex client.',
          code: 'THREAD_LOCKED',
        },
      }),
    );

    const detail = store.readThread('t3:t-err');
    assert.ok(detail);
    const errItem = detail.items.find((it) => it.id === 'ti-err');
    assert.ok(errItem);
    assert.equal(errItem.kind, 'error');
    assert.equal(errItem.status, 'failed');
    assert.equal(errItem.title, 'Provider turn failed to start');
    assert.match(errItem.text, /another Codex client/);
    assert.match(errItem.detail, /THREAD_LOCKED/);

    // Fallback findThreadByNativeId must ignore deleted or archived import rows.
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('import:codex:dead-1', 'p1', 'Deleted Import', 'codex', ?, ?, ?, NULL, '{}')`).run(ts, ts, ts);
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('import:codex:arch-1', 'p1', 'Archived Import', 'codex', ?, ?, NULL, ?, '{}')`).run(ts, ts, ts);
    assert.equal(store.findThreadByNativeId('dead-1'), null);
    assert.equal(store.findThreadByNativeId('arch-1'), null);
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store parses reasoningEffort, reasoning_effort, and thought_level from modelSelection.options', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  const store = createT3Store(dir);
  try {
    const ts = '2026-12-30T08:00:00.000Z';
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-codex-camel', 'p1', 'Codex Camel', 'codex', ?, ?, NULL, NULL, ?)`).run(
      ts,
      ts,
      JSON.stringify({
        modelSelection: {
          instanceId: 'codex',
          model: 'gpt-6.2-sol',
          options: [
            { id: 'reasoningEffort', value: 'high' },
            { id: 'serviceTier', value: 'default' },
          ],
        },
      }),
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-codex-snake', 'p1', 'Codex Snake', 'codex', ?, ?, NULL, NULL, ?)`).run(
      ts,
      ts,
      JSON.stringify({
        modelSelection: {
          instanceId: 'codex',
          model: 'gpt-6.2-sol',
          options: [{ id: 'reasoning_effort', value: 'medium' }],
        },
      }),
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-agy', 'p1', 'AGY', 'antigravity', ?, ?, NULL, NULL, ?)`).run(
      ts,
      ts,
      JSON.stringify({
        modelSelection: {
          instanceId: 'antigravity',
          model: 'gemini-helium',
          options: [{ id: 'thought_level', value: 'low' }],
        },
      }),
    );

    const camel = store.readThread('t3:t-codex-camel');
    assert.equal(camel.model, 'gpt-6.2-sol');
    assert.equal(camel.reasoningEffort, 'high');

    const snake = store.readThread('t3:t-codex-snake');
    assert.equal(snake.model, 'gpt-6.2-sol');
    assert.equal(snake.reasoningEffort, 'medium');

    const agy = store.readThread('t3:t-agy');
    assert.equal(agy.model, 'gemini-helium');
    assert.equal(agy.reasoningEffort, 'low');
  } finally {
    store.close();
    cleanup();
  }
});

test('t3_store orders runs and timeline by run ordinal across backward clock jumps', () => {
  const { dir, db, cleanup } = makeTempT3Db();
  db.exec(`
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN ordinal INTEGER;
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN provider TEXT;
    ALTER TABLE orchestration_v2_projection_runs ADD COLUMN payload_json TEXT;
    ALTER TABLE orchestration_v2_projection_messages ADD COLUMN run_id TEXT;
    ALTER TABLE orchestration_v2_projection_turn_items ADD COLUMN run_id TEXT;
  `);
  const store = createT3Store(dir);
  try {
    // Clock jumped backward 8h between run 2 (10:18Z) and run 3 (07:52Z).
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('t-jump', 'p1', 'Clock Jump Thread', 'codex', ?, ?, NULL, NULL, '{}')`).run(
      '2027-01-01T10:01:03.000Z',
      '2027-01-01T09:08:51.000Z',
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r2', 't-jump', 'completed', '2027-01-01T10:13:34.000Z', '2027-01-01T10:18:21.000Z', 2, 'codex', '{}')`).run();
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r6', 't-jump', 'interrupted', '2027-01-01T08:40:16.000Z', '2027-01-01T09:08:51.000Z', 6, 'codex', '{}')`).run();

    // Run 2 message + 125 tools (more than pageSize=120) with later wall-clock timestamps.
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-r2', 't-jump', 'assistant', 0, '2027-01-01T10:18:05.000Z', ?, 'r2')`).run(
      JSON.stringify({ text: 'Turn 2 reply' }),
    );
    const insTool = db.prepare(`INSERT INTO orchestration_v2_projection_turn_items VALUES (?, 't-jump', 'command_execution', 'completed', ?, ?, '{}', ?)`);
    for (let i = 0; i < 125; i++) {
      insTool.run(`ti-r2-${i}`, 2000000 + i, '2027-01-01T10:17:00.000Z', 'r2');
    }

    // Run 6 message + tool with earlier wall-clock timestamps.
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-r6-u', 't-jump', 'user', 0, '2027-01-01T08:40:16.000Z', ?, 'r6')`).run(
      JSON.stringify({ text: 'Turn 6 question' }),
    );
    insTool.run('ti-r6-1', 6000001, '2027-01-01T08:50:00.000Z', 'r6');
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-r6-a', 't-jump', 'assistant', 0, '2027-01-01T09:08:46.000Z', ?, 'r6')`).run(
      JSON.stringify({ text: 'Turn 6 final reply' }),
    );

    // Imported Codex history (NULL run_id) on a separate takeover thread whose clock jumped backward before run 1.
    db.prepare(`INSERT INTO orchestration_v2_projection_threads VALUES ('import:codex:cj', 'p1', 'Takeover Jump', 'codex', '2027-01-01T10:00:00.000Z', '2027-01-01T08:05:00.000Z', NULL, NULL, '{}')`).run();
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-imp-1', 'import:codex:cj', 'assistant', 0, '2027-01-01T10:00:00.000Z', ?, NULL)`).run(
      JSON.stringify({ text: 'Imported history reply' }),
    );
    db.prepare(`INSERT INTO orchestration_v2_projection_runs VALUES ('r-imp-1', 'import:codex:cj', 'completed', '2027-01-01T08:00:00.000Z', '2027-01-01T08:05:00.000Z', 1, 'codex', '{}')`).run();
    db.prepare(`INSERT INTO orchestration_v2_projection_messages VALUES ('m-imp-r1', 'import:codex:cj', 'assistant', 0, '2027-01-01T08:04:00.000Z', ?, 'r-imp-1')`).run(
      JSON.stringify({ text: 'Post-takeover reply' }),
    );

    const list = Object.fromEntries(store.listThreads().map((t) => [t.id, t]));
    assert.equal(list['t3:t-jump'].status, 'paused');
    assert.equal(list['t3:t-jump'].runId, 'r6');
    // listThreads updatedAt must match latest run's message (09:08:46Z), not MAX(created_at) from run 2 (10:18:05Z).
    assert.equal(
      list['t3:t-jump'].updatedAt,
      Math.floor(Date.parse('2027-01-01T09:08:46.000Z') / 1000),
    );
    assert.equal(
      list['t3:import:codex:cj'].updatedAt,
      Math.floor(Date.parse('2027-01-01T08:04:00.000Z') / 1000),
    );

    const page1 = store.readThread('t3:t-jump');
    assert.equal(page1.status, 'paused');
    assert.equal(page1.runId, 'r6');
    assert.equal(page1.items.length, 120);
    assert.equal(page1.more, true);
    assert.equal(page1.items.at(-1).text, 'Turn 6 final reply');
    assert.equal(page1.items.at(-2).id, 'ti-r6-1');
    assert.equal(page1.items.at(-3).text, 'Turn 6 question');
    assert.equal(page1.items.at(-4).text, 'Turn 2 reply');

    const page2 = store.readThread('t3:t-jump', page1.before);
    assert.equal(page2.more, false);
    assert.equal(page2.items.length, 9);
    const allIds = [...page2.items, ...page1.items].map((it) => it.id);
    assert.equal(new Set(allIds).size, 129);
    assert.ok(allIds.includes('m-r2'));

    // Running run 6 must stay active and latest.
    db.exec("UPDATE orchestration_v2_projection_runs SET status = 'running', completed_at = NULL WHERE run_id = 'r6'");
    const activeDetail = store.readThread('t3:t-jump');
    assert.equal(activeDetail.status, 'active');
    assert.equal(activeDetail.runId, 'r6');

    // Imported history (run_order = 0) stays strictly before post-takeover run 1.
    const takeover = store.readThread('t3:import:codex:cj');
    assert.deepEqual(
      takeover.items.map((it) => it.text),
      ['Imported history reply', 'Post-takeover reply'],
    );
  } finally {
    store.close();
    cleanup();
  }
});
