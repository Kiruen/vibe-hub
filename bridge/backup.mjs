import { createHash, randomBytes } from 'node:crypto';
import {
  closeSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  readSync,
  readdirSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, normalize, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const VALID_ID_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,80}$/;

function sha256File(filePath) {
  const hash = createHash('sha256');
  const buf = Buffer.allocUnsafe(256 * 1024);
  const fd = openSync(filePath, 'r');
  try {
    let bytesRead;
    while ((bytesRead = readSync(fd, buf, 0, buf.length, null)) > 0) {
      hash.update(bytesRead === buf.length ? buf : buf.subarray(0, bytesRead));
    }
  } finally {
    closeSync(fd);
  }
  return hash.digest('hex');
}

function sqlStringLiteral(value) {
  return `'${String(value).replace(/'/g, "''")}'`;
}

function formatBackupId(prefix = 'bk') {
  const iso = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
  const rand = randomBytes(3).toString('hex');
  return `${prefix}-${iso}-${rand}`;
}

function assertSafeId(id) {
  const clean = String(id || '').trim();
  if (!VALID_ID_RE.test(clean) || clean.includes('..')) {
    throw new Error('非法的备份 ID');
  }
  return clean;
}

function assertInside(rootDir, targetPath) {
  const absRoot = resolve(rootDir);
  const absTarget = resolve(targetPath);
  if (absTarget !== absRoot && !absTarget.startsWith(absRoot + (process.platform === 'win32' ? '\\' : '/'))) {
    throw new Error('非法备份文件路径');
  }
  return absTarget;
}

function snapshotSqlite(srcPath, destPath) {
  mkdirSync(dirname(destPath), { recursive: true });
  if (existsSync(destPath)) rmSync(destPath, { force: true });
  // Use VACUUM INTO for a consistent hot snapshot even with active WAL writers.
  const db = new DatabaseSync(srcPath, { readOnly: true, timeout: 5000 });
  try {
    db.exec(`VACUUM INTO ${sqlStringLiteral(destPath)}`);
  } finally {
    try { db.close(); } catch {}
  }
}

export function createBackupManager({
  codexHome = join(homedir(), '.codex'),
  t3UserDataDir = join(homedir(), '.t3', 'userdata'),
  backupRoot = join(codexHome, 'vibe-hub-backups'),
  hostId = 'local',
  hostName = 'local',
} = {}) {
  function targetSpecs() {
    return [
      {
        harness: 'codex',
        kind: 'sqlite',
        rel: 'codex/state_5.sqlite',
        targetPath: join(codexHome, 'state_5.sqlite'),
      },
      {
        harness: 'codex',
        kind: 'sqlite',
        rel: 'codex/thread_history_1.sqlite',
        targetPath: join(codexHome, 'thread_history_1.sqlite'),
      },
      {
        harness: 'antigravity',
        kind: 'file',
        rel: 'antigravity/antigravity-overlays.json',
        targetPath: join(codexHome, 'antigravity-overlays.json'),
      },
      {
        harness: 't3',
        kind: 'sqlite',
        rel: 't3/statev2.sqlite',
        targetPath: join(t3UserDataDir, 'statev2.sqlite'),
      },
    ];
  }

  function listHarnesses() {
    const specs = targetSpecs();
    const map = new Map();
    for (const s of specs) {
      const entry = map.get(s.harness) || { id: s.harness, available: false, bytes: 0, files: 0 };
      if (existsSync(s.targetPath)) {
        entry.available = true;
        entry.files += 1;
        try {
          entry.bytes += statSync(s.targetPath).size;
        } catch {}
      }
      map.set(s.harness, entry);
    }
    return [...map.values()];
  }

  function readManifest(id) {
    const safeId = assertSafeId(id);
    const dir = assertInside(backupRoot, join(backupRoot, safeId));
    const manifestPath = join(dir, 'manifest.json');
    if (!existsSync(manifestPath)) throw new Error('备份不存在');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    return { dir, manifest };
  }

  function listBackups() {
    if (!existsSync(backupRoot)) return [];
    const results = [];
    for (const entry of readdirSync(backupRoot, { withFileTypes: true })) {
      if (!entry.isDirectory() || !VALID_ID_RE.test(entry.name)) continue;
      const manifestPath = join(backupRoot, entry.name, 'manifest.json');
      if (!existsSync(manifestPath)) continue;
      try {
        const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
        const items = Array.isArray(m.items) ? m.items : [];
        const harnesses = [...new Set(items.map((it) => String(it.harness || '')).filter(Boolean))];
        const totalBytes = items.reduce((sum, it) => sum + (Number(it.sizeBytes) || 0), 0);
        results.push({
          id: String(m.id || entry.name),
          createdAt: String(m.createdAt || ''),
          note: String(m.note || ''),
          hostId: String(m.hostId || ''),
          hostName: String(m.hostName || ''),
          harnesses,
          fileCount: items.length,
          totalBytes,
          items,
        });
      } catch {}
    }
    results.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)));
    return results;
  }

  function createBackup({ harnesses = null, note = '', prefix = 'bk' } = {}) {
    const allowed = Array.isArray(harnesses) && harnesses.length
      ? new Set(harnesses.map((h) => String(h).trim().toLowerCase()))
      : null;
    const candidates = targetSpecs().filter(
      (s) => (!allowed || allowed.has(s.harness)) && existsSync(s.targetPath),
    );
    if (!candidates.length) {
      throw new Error('没有找到可备份的对话数据文件');
    }

    mkdirSync(backupRoot, { recursive: true });
    const id = formatBackupId(prefix);
    const dir = assertInside(backupRoot, join(backupRoot, id));
    mkdirSync(dir, { recursive: true });

    const items = [];
    try {
      for (const spec of candidates) {
        const dest = assertInside(dir, join(dir, normalize(spec.rel)));
        mkdirSync(dirname(dest), { recursive: true });
        if (spec.kind === 'sqlite') {
          snapshotSqlite(spec.targetPath, dest);
        } else {
          copyFileSync(spec.targetPath, dest);
        }
        const sizeBytes = statSync(dest).size;
        items.push({
          harness: spec.harness,
          kind: spec.kind,
          rel: spec.rel,
          sizeBytes,
          sha256: sha256File(dest),
        });
      }
      const manifest = {
        version: 1,
        id,
        createdAt: new Date().toISOString(),
        note: String(note || '').slice(0, 200),
        hostId,
        hostName,
        items,
      };
      writeFileSync(join(dir, 'manifest.json'), JSON.stringify(manifest, null, 2), 'utf8');
      return {
        ...manifest,
        harnesses: [...new Set(items.map((it) => it.harness))],
        fileCount: items.length,
        totalBytes: items.reduce((s, it) => s + it.sizeBytes, 0),
      };
    } catch (err) {
      try { rmSync(dir, { recursive: true, force: true }); } catch {}
      throw err;
    }
  }

  function resolveTargetSpecByRel(rel) {
    const cleanRel = String(rel || '').replace(/\\/g, '/');
    return targetSpecs().find((s) => s.rel === cleanRel) || null;
  }

  function restoreBackup({ id, harnesses = null } = {}) {
    const { dir, manifest } = readManifest(id);
    const allowed = Array.isArray(harnesses) && harnesses.length
      ? new Set(harnesses.map((h) => String(h).trim().toLowerCase()))
      : null;

    const toRestore = (manifest.items || []).filter((it) => {
      const spec = resolveTargetSpecByRel(it.rel);
      if (!spec) return false;
      if (it.harness && String(it.harness).toLowerCase() !== spec.harness) return false;
      if (allowed && !allowed.has(spec.harness)) return false;
      return true;
    });
    if (!toRestore.length) {
      throw new Error('备份中没有匹配所选 harness 的文件');
    }

    // 1. Verify integrity of every file BEFORE mutating anything.
    for (const item of toRestore) {
      const src = assertInside(dir, join(dir, normalize(item.rel)));
      if (!existsSync(src)) {
        throw new Error(`备份文件缺失: ${item.rel}`);
      }
      if (!item.sha256 || typeof item.sha256 !== 'string') {
        throw new Error(`备份缺少校验值: ${item.rel}`);
      }
      const actual = sha256File(src);
      if (actual !== item.sha256) {
        throw new Error(`备份校验失败（文件已损坏）: ${item.rel}`);
      }
    }

    // 2. Always take a pre-restore safety snapshot of existing local files.
    const touchedHarnesses = [...new Set(toRestore.map((it) => it.harness))];
    const existingForSafety = targetSpecs().filter(
      (s) => touchedHarnesses.includes(s.harness) && existsSync(s.targetPath),
    );
    let safetyBackup = null;
    if (existingForSafety.length) {
      safetyBackup = createBackup({
        harnesses: touchedHarnesses,
        note: `恢复前自动保护 (${manifest.id})`,
        prefix: 'pre-restore',
      });
    }

    // 3. Atomic replace into this host's own harness directories (enables cross-device restore)
    // with rollback support if any file replace fails.
    const restored = [];
    const rollbacks = [];
    const restoreStamp = `${Date.now()}-${randomBytes(3).toString('hex')}`;
    try {
      for (const item of toRestore) {
        const spec = resolveTargetSpecByRel(item.rel);
        const src = assertInside(dir, join(dir, normalize(item.rel)));
        mkdirSync(dirname(spec.targetPath), { recursive: true });
        const tmp = `${spec.targetPath}.restore-${restoreStamp}`;
        try {
          copyFileSync(src, tmp);
          const moved = [];
          const pathsToSave = spec.kind === 'sqlite'
            ? [spec.targetPath, `${spec.targetPath}-wal`, `${spec.targetPath}-shm`]
            : [spec.targetPath];
          for (const p of pathsToSave) {
            if (existsSync(p)) {
              const bak = `${p}.bak-${restoreStamp}`;
              renameSync(p, bak);
              moved.push({ orig: p, bak });
            }
          }
          rollbacks.push(moved);
          renameSync(tmp, spec.targetPath);
        } catch (err) {
          try { rmSync(tmp, { force: true }); } catch {}
          throw err;
        }
        restored.push({
          harness: spec.harness,
          rel: spec.rel,
          targetPath: spec.targetPath,
          sizeBytes: item.sizeBytes,
        });
      }
      // All replacements succeeded; clean up rollback backups.
      for (const moved of rollbacks) {
        for (const { bak } of moved) {
          try { rmSync(bak, { force: true }); } catch {}
        }
      }
    } catch (err) {
      // Roll back in reverse order.
      for (let i = rollbacks.length - 1; i >= 0; i--) {
        for (const { orig, bak } of rollbacks[i]) {
          try {
            if (existsSync(bak)) renameSync(bak, orig);
          } catch {}
        }
      }
      throw err;
    }

    return {
      restoredFrom: manifest.id,
      sourceHostName: manifest.hostName || manifest.hostId || '',
      safetyBackupId: safetyBackup?.id || null,
      restored,
      needsRestart: restored.some((r) => r.harness === 't3' || r.harness === 'codex'),
    };
  }

  function deleteBackup(id) {
    const safeId = assertSafeId(id);
    const dir = assertInside(backupRoot, join(backupRoot, safeId));
    if (!existsSync(dir)) return { deleted: false };
    rmSync(dir, { recursive: true, force: true });
    return { deleted: true, id: safeId };
  }

  function getBackupFilePath(id, rel) {
    const { dir, manifest } = readManifest(id);
    const cleanRel = String(rel || '').replace(/\\/g, '/');
    const found = (manifest.items || []).find((it) => it.rel === cleanRel);
    if (!found) throw new Error('备份文件不存在');
    const filePath = assertInside(dir, join(dir, normalize(cleanRel)));
    if (!existsSync(filePath)) throw new Error('备份文件缺失');
    return { filePath, item: found, manifest };
  }

  return {
    backupRoot,
    listHarnesses,
    listBackups,
    createBackup,
    restoreBackup,
    deleteBackup,
    getBackupFilePath,
    readManifest,
  };
}
