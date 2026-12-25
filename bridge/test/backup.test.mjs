import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createBackupManager } from '../backup.mjs';

function seedHarness(baseDir, label) {
  const codexHome = join(baseDir, 'codex');
  const t3Dir = join(baseDir, 't3');
  const backupRoot = join(baseDir, 'backups');
  mkdirSync(codexHome, { recursive: true });
  mkdirSync(t3Dir, { recursive: true });
  const db1 = new DatabaseSync(join(codexHome, 'state_5.sqlite'));
  db1.exec('CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT);');
  db1.prepare('INSERT INTO threads VALUES (?, ?)').run('c1', `codex-${label}`);
  db1.close();

  const db2 = new DatabaseSync(join(t3Dir, 'statev2.sqlite'));
  db2.exec('CREATE TABLE orchestration_v2_projection_threads (id TEXT PRIMARY KEY, title TEXT);');
  db2.prepare('INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)').run('t1', `t3-${label}`);
  db2.close();

  writeFileSync(join(codexHome, 'antigravity-overlays.json'), JSON.stringify({ label }), 'utf8');
  return { codexHome, t3Dir, backupRoot };
}

test('backup creates consistent SQLite snapshots and restores across devices with safety backup', () => {
  const srcRoot = mkdtempSync(join(tmpdir(), 'vh-bk-src-'));
  const dstRoot = mkdtempSync(join(tmpdir(), 'vh-bk-dst-'));
  try {
    const src = seedHarness(srcRoot, 'orig');
    const dst = seedHarness(dstRoot, 'before-restore');

    const srcMgr = createBackupManager({
      codexHome: src.codexHome,
      t3UserDataDir: src.t3Dir,
      backupRoot: src.backupRoot,
      hostId: 'host-a',
      hostName: 'Host A',
    });

    const created = srcMgr.createBackup({ note: 'test snapshot' });
    assert.equal(created.hostName, 'Host A');
    assert.deepEqual(created.harnesses.sort(), ['antigravity', 'codex', 't3']);

    // Simulate cross-device restore using the same backup root against Host B's directories.
    const dstMgr = createBackupManager({
      codexHome: dst.codexHome,
      t3UserDataDir: dst.t3Dir,
      backupRoot: src.backupRoot,
      hostId: 'host-b',
      hostName: 'Host B',
    });

    const restored = dstMgr.restoreBackup({ id: created.id });
    assert.equal(restored.restoredFrom, created.id);
    assert.ok(restored.safetyBackupId, 'must auto-create pre-restore safety backup');

    const checkCodex = new DatabaseSync(join(dst.codexHome, 'state_5.sqlite'), { readOnly: true });
    assert.equal(checkCodex.prepare('SELECT title FROM threads WHERE id=?').get('c1').title, 'codex-orig');
    checkCodex.close();

    const checkT3 = new DatabaseSync(join(dst.t3Dir, 'statev2.sqlite'), { readOnly: true });
    assert.equal(
      checkT3.prepare('SELECT title FROM orchestration_v2_projection_threads WHERE id=?').get('t1').title,
      't3-orig',
    );
    checkT3.close();

    const ov = JSON.parse(readFileSync(join(dst.codexHome, 'antigravity-overlays.json'), 'utf8'));
    assert.equal(ov.label, 'orig');

    // Verify safety backup holds Host B's previous state.
    const safety = dstMgr.listBackups().find((b) => b.id === restored.safetyBackupId);
    assert.ok(safety);
    assert.match(safety.note, /恢复前自动保护/);
  } finally {
    rmSync(srcRoot, { recursive: true, force: true });
    rmSync(dstRoot, { recursive: true, force: true });
  }
});

test('backup restore refuses tampered files and blocks path traversal ids', () => {
  const root = mkdtempSync(join(tmpdir(), 'vh-bk-tamper-'));
  try {
    const h = seedHarness(root, 'safe');
    const mgr = createBackupManager({ codexHome: h.codexHome, t3UserDataDir: h.t3Dir, backupRoot: h.backupRoot });
    const created = mgr.createBackup();
    writeFileSync(join(h.backupRoot, created.id, 'antigravity', 'antigravity-overlays.json'), '{"tampered":true}');
    assert.throws(() => mgr.restoreBackup({ id: created.id }), /校验失败/);
    assert.throws(() => mgr.deleteBackup('../escape'), /非法/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
