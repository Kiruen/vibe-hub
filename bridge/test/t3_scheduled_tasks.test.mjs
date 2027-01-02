import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { createT3Store } from '../t3_store.mjs';

test('t3_store listScheduledTasks filters by thread/project, strips secrets, and degrades gracefully', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vh-t3-sched-'));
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
    CREATE TABLE orchestration_v2_projection_turn_items (
      turn_item_id TEXT PRIMARY KEY,
      thread_id TEXT,
      run_id TEXT,
      type TEXT,
      status TEXT,
      updated_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_runs (
      run_id TEXT PRIMARY KEY,
      thread_id TEXT,
      ordinal INTEGER,
      status TEXT,
      requested_at TEXT,
      completed_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE scheduled_tasks (
      task_id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      prompt TEXT NOT NULL,
      enabled INTEGER NOT NULL,
      schedule_json TEXT NOT NULL,
      project_id TEXT NOT NULL,
      thread_id TEXT,
      workspace_strategy_json TEXT NOT NULL,
      model_selection_json TEXT NOT NULL,
      runtime_mode TEXT NOT NULL,
      interaction_mode TEXT NOT NULL,
      created_by TEXT NOT NULL,
      creation_source TEXT NOT NULL,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      next_run_at TEXT,
      last_run_at TEXT,
      last_run_status TEXT NOT NULL,
      last_run_error TEXT,
      run_count INTEGER NOT NULL,
      webhook_token TEXT,
      webhook_secret TEXT,
      thread_mode TEXT NOT NULL DEFAULT 'new_thread',
      gate_script TEXT,
      send_mode TEXT NOT NULL DEFAULT 'queue',
      last_run_queued INTEGER NOT NULL DEFAULT 0
    );
  `);

  const nowIso = new Date().toISOString();
  const nextIso = new Date(Date.now() + 10 * 60_000).toISOString();
  const oldIso = new Date(Date.now() - 30 * 24 * 60 * 60_000).toISOString();

  db.prepare('INSERT INTO projection_projects VALUES (?, ?, ?)').run('proj-1', 'Capable', 'C:\\Projects\\Capable');
  db.prepare('INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, ?, ?, ?, ?, NULL, NULL, ?)').run(
    'th-1', 'proj-1', 'Colab&ComfyUI', 'antigravity', nowIso, nowIso, '{}',
  );
  const ins = db.prepare(`
    INSERT INTO scheduled_tasks VALUES (
      ?, ?, ?, ?, ?, ?, ?, '{}', '{}', 'auto', 'default', 'agent', 'tool',
      ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
    )
  `);
  // 1. Thread-bound enabled task (must appear first)
  ins.run(
    'st-thread', 'Colab 巡检', '检查 ComfyUI 进度', 1,
    JSON.stringify({ type: 'interval', everyMs: 600000 }), 'proj-1', 'th-1',
    nowIso, nowIso, nextIso, null, 'never', null, 0, 'SECRET_TOK', 'SECRET_KEY', 'bound', 'echo hi', 'auto', 0,
  );
  // 2. Project-level enabled task (must appear second)
  ins.run(
    'st-proj', '每日汇总', '生成日报', 1,
    JSON.stringify({ type: 'fixed_time', timeOfDay: '09:00', weekdays: [1, 2, 3] }), 'proj-1', null,
    nowIso, nowIso, nextIso, nowIso, 'ok', null, 5, null, null, 'new_thread', null, 'queue', 0,
  );
  // 3. Another thread's task (must be excluded)
  ins.run(
    'st-other', '别的话题', 'ignore', 1,
    JSON.stringify({ type: 'once', runAt: nextIso }), 'proj-1', 'th-other',
    nowIso, nowIso, nextIso, null, 'never', null, 0, null, null, 'bound', null, 'queue', 0,
  );
  // 4. Stale disabled task (must be excluded)
  ins.run(
    'st-old', '旧任务', 'expired', 0,
    JSON.stringify({ type: 'once', runAt: oldIso }), 'proj-1', 'th-1',
    oldIso, oldIso, null, oldIso, 'ok', null, 1, null, null, 'bound', null, 'queue', 0,
  );
  db.close();

  const store = createT3Store(dir);
  try {
    const tasks = store.listScheduledTasks('t3:th-1');
    assert.equal(tasks.length, 2);
    assert.equal(tasks[0].id, 'st-thread');
    assert.equal(tasks[0].scope, 'thread');
    assert.equal(tasks[0].schedule.everyMs, 600000);
    assert.equal(tasks[0].enabled, true);
    assert.equal('webhook_token' in tasks[0], false);
    assert.equal('webhook_secret' in tasks[0], false);
    assert.equal('gate_script' in tasks[0], false);
    assert.equal(tasks[1].id, 'st-proj');
    assert.equal(tasks[1].scope, 'project');
    assert.equal(tasks[1].runCount, 5);
    assert.equal(tasks[1].schedule.timeOfDay, '09:00');
  } finally {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
