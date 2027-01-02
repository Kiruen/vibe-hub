import { DatabaseSync } from 'node:sqlite';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';

const VALID_KINDS = new Set(['note', 'favorite']);
const MAX_SCOPE_KEY_LEN = 512;
const MAX_ID_LEN = 128;
const MAX_TEXT_LEN = 200_000;
const MAX_EXCERPT_LEN = 10_000;
const MAX_MEDIA_KEY_LEN = 160;
const MAX_SYNC_BATCH = 2000;
const MAX_MEDIA_JSON_BYTES = 20 * 1024 * 1024; // 20 MB per mediaKey

function toInt(value, fallback = 0) {
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : fallback;
}

function optInt(value) {
  if (value === null || value === undefined || value === '') return null;
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : null;
}

function optStr(value, maxLen) {
  if (typeof value !== 'string') return null;
  const trimmed = value;
  if (!trimmed) return null;
  return trimmed.length > maxLen ? trimmed.slice(0, maxLen) : trimmed;
}

function normalizeRecord(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const kind = String(raw.kind || 'note');
  if (!VALID_KINDS.has(kind)) return null;
  const scopeKey = typeof raw.scopeKey === 'string' ? raw.scopeKey.trim() : '';
  const id = typeof raw.id === 'string' ? raw.id.trim() : '';
  if (!scopeKey || scopeKey.length > MAX_SCOPE_KEY_LEN) return null;
  if (!id || id.length > MAX_ID_LEN) return null;

  const now = Date.now();
  const createdAt = Math.max(0, toInt(raw.createdAt, now));
  const updatedAt = Math.max(createdAt, toInt(raw.updatedAt, createdAt || now));
  const deletedAtRaw = optInt(raw.deletedAt);
  const deletedAt = deletedAtRaw !== null && deletedAtRaw > 0 ? deletedAtRaw : null;

  const text = typeof raw.text === 'string' ? raw.text.slice(0, MAX_TEXT_LEN) : '';
  const mediaKey = optStr(raw.mediaKey, MAX_MEDIA_KEY_LEN);
  const attachmentCount = Math.max(0, toInt(raw.attachmentCount, 0));

  // Ignore completely empty live rows (keep tombstones regardless of text).
  if (deletedAt === null && !text.trim() && attachmentCount === 0 && !mediaKey) {
    return null;
  }

  return {
    kind,
    scopeKey,
    id,
    text: deletedAt !== null ? '' : text,
    createdAt,
    updatedAt,
    deletedAt,
    mediaKey: deletedAt !== null ? null : mediaKey,
    attachmentCount: deletedAt !== null ? 0 : attachmentCount,
    sourceItemId: deletedAt !== null ? null : optStr(raw.sourceItemId, 256),
    sourceExcerpt: deletedAt !== null ? null : optStr(raw.sourceExcerpt, MAX_EXCERPT_LEN),
    sourceContext: deletedAt !== null ? null : optStr(raw.sourceContext, 512),
    sourceOrdinal: deletedAt !== null ? null : optInt(raw.sourceOrdinal),
    sourceCreatedAt: deletedAt !== null ? null : optInt(raw.sourceCreatedAt),
    sourceRole: deletedAt !== null ? null : optStr(raw.sourceRole, 64),
  };
}

function rowToRecord(row) {
  return {
    kind: row.kind,
    scopeKey: row.scope_key,
    id: row.id,
    text: row.text,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    deletedAt: row.deleted_at ?? null,
    mediaKey: row.media_key ?? null,
    attachmentCount: row.attachment_count ?? 0,
    sourceItemId: row.source_item_id ?? null,
    sourceExcerpt: row.source_excerpt ?? null,
    sourceContext: row.source_context ?? null,
    sourceOrdinal: row.source_ordinal ?? null,
    sourceCreatedAt: row.source_created_at ?? null,
    sourceRole: row.source_role ?? null,
    rev: row.rev ?? 0,
  };
}

function shouldIncomingWin(existing, incoming) {
  if (!existing) return true;
  const exDeleted = existing.deleted_at !== null && existing.deleted_at !== undefined;
  const inDeleted = incoming.deletedAt !== null;
  const exTs = Math.max(toInt(existing.updated_at), exDeleted ? toInt(existing.deleted_at) : 0);
  const inTs = Math.max(incoming.updatedAt, inDeleted ? incoming.deletedAt : 0);
  if (inTs > exTs) return true;
  if (inTs < exTs) return false;
  // Same timestamp: tombstone beats live row so deletions don't get resurrected.
  if (inDeleted && !exDeleted) return true;
  return false;
}

/**
 * Authoritative desktop store for multi-device VibeHub notes & favorites.
 * Uses per-item Last-Write-Wins (LWW) with tombstones and monotonic `rev`.
 */
export function createNotesStore(directory) {
  let db;

  function open() {
    if (db) return db;
    mkdirSync(directory, { recursive: true });
    db = new DatabaseSync(join(directory, 'vibehub-notes.sqlite'));
    db.exec(`
      PRAGMA journal_mode=WAL;
      PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS notes (
        kind TEXT NOT NULL,
        scope_key TEXT NOT NULL,
        id TEXT NOT NULL,
        text TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER,
        media_key TEXT,
        attachment_count INTEGER NOT NULL DEFAULT 0,
        source_item_id TEXT,
        source_excerpt TEXT,
        source_context TEXT,
        source_ordinal INTEGER,
        source_created_at INTEGER,
        source_role TEXT,
        rev INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (kind, scope_key, id)
      );
      CREATE INDEX IF NOT EXISTS idx_notes_rev ON notes(rev);
      CREATE INDEX IF NOT EXISTS idx_notes_kind_scope ON notes(kind, scope_key);
      CREATE TABLE IF NOT EXISTS note_media (
        media_key TEXT PRIMARY KEY,
        items_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS meta (
        k TEXT PRIMARY KEY,
        v TEXT NOT NULL
      );
    `);
    try {
      db.exec('ALTER TABLE notes ADD COLUMN source_context TEXT');
    } catch {
      // Column already exists on upgraded databases.
    }
    return db;
  }

  function getRev() {
    const row = open().prepare('SELECT v FROM meta WHERE k = ?').get('rev');
    return row ? Math.max(0, toInt(row.v, 0)) : 0;
  }

  function setRev(conn, rev) {
    conn.prepare('INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v')
      .run('rev', String(rev));
  }

  function list({ kind = null, scopeKey = null, includeDeleted = false, sinceRev = 0 } = {}) {
    const conn = open();
    const clauses = [];
    const args = [];
    if (kind && VALID_KINDS.has(kind)) {
      clauses.push('kind = ?');
      args.push(kind);
    }
    if (typeof scopeKey === 'string' && scopeKey.trim()) {
      clauses.push('scope_key = ?');
      args.push(scopeKey.trim());
    }
    if (sinceRev > 0) {
      clauses.push('rev > ?');
      args.push(Math.trunc(sinceRev));
    }
    if (!includeDeleted && sinceRev <= 0) {
      clauses.push('deleted_at IS NULL');
    }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const rows = conn.prepare(`SELECT * FROM notes ${where} ORDER BY rev ASC, created_at DESC`).all(...args);
    return {
      rev: getRev(),
      items: rows.map(rowToRecord),
    };
  }

  function applyBatch(rawItems) {
    if (!Array.isArray(rawItems) || rawItems.length === 0) {
      return { rev: getRev(), applied: 0, items: [] };
    }
    if (rawItems.length > MAX_SYNC_BATCH) {
      throw new Error(`Batch exceeds limit of ${MAX_SYNC_BATCH} items`);
    }
    const conn = open();
    const selectOne = conn.prepare('SELECT * FROM notes WHERE kind = ? AND scope_key = ? AND id = ?');
    const upsertOne = conn.prepare(`
      INSERT INTO notes (
        kind, scope_key, id, text, created_at, updated_at, deleted_at,
        media_key, attachment_count, source_item_id, source_excerpt,
        source_context, source_ordinal, source_created_at, source_role, rev
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(kind, scope_key, id) DO UPDATE SET
        text = excluded.text,
        created_at = excluded.created_at,
        updated_at = excluded.updated_at,
        deleted_at = excluded.deleted_at,
        media_key = excluded.media_key,
        attachment_count = excluded.attachment_count,
        source_item_id = excluded.source_item_id,
        source_excerpt = excluded.source_excerpt,
        source_context = excluded.source_context,
        source_ordinal = excluded.source_ordinal,
        source_created_at = excluded.source_created_at,
        source_role = excluded.source_role,
        rev = excluded.rev
    `);
    const deleteMedia = conn.prepare('DELETE FROM note_media WHERE media_key = ?');

    let rev = getRev();
    let applied = 0;
    const appliedItems = [];

    conn.exec('BEGIN');
    try {
      for (const raw of rawItems) {
        const rec = normalizeRecord(raw);
        if (!rec) continue;
        const existing = selectOne.get(rec.kind, rec.scopeKey, rec.id);
        if (!shouldIncomingWin(existing, rec)) continue;

        // Avoid redundant rev bumps for identical live content.
        if (
          existing &&
          existing.deleted_at === rec.deletedAt &&
          existing.updated_at === rec.updatedAt &&
          existing.text === rec.text &&
          existing.media_key === rec.mediaKey &&
          existing.attachment_count === rec.attachmentCount &&
          (existing.source_item_id ?? null) === rec.sourceItemId &&
          (existing.source_excerpt ?? null) === rec.sourceExcerpt &&
          (existing.source_context ?? null) === rec.sourceContext
        ) {
          continue;
        }

        // Preserve earliest known creation timestamp when updating a live row.
        const createdAt = existing
          ? Math.min(toInt(existing.created_at, rec.createdAt), rec.createdAt || toInt(existing.created_at))
          : rec.createdAt;

        rev += 1;
        upsertOne.run(
          rec.kind,
          rec.scopeKey,
          rec.id,
          rec.text,
          createdAt,
          rec.updatedAt,
          rec.deletedAt,
          rec.mediaKey,
          rec.attachmentCount,
          rec.sourceItemId,
          rec.sourceExcerpt,
          rec.sourceContext,
          rec.sourceOrdinal,
          rec.sourceCreatedAt,
          rec.sourceRole,
          rev,
        );
        // Clean up orphaned media bytes on delete or media replacement.
        if (existing?.media_key && existing.media_key !== rec.mediaKey) {
          deleteMedia.run(existing.media_key);
        }
        applied += 1;
        appliedItems.push({ ...rec, createdAt, rev });
      }
      if (applied > 0) {
        setRev(conn, rev);
      }
      conn.exec('COMMIT');
    } catch (error) {
      conn.exec('ROLLBACK');
      throw error;
    }

    return { rev, applied, items: appliedItems };
  }

  function remove({ kind = 'note', scopeKey, id, deletedAt = Date.now() }) {
    const ts = Math.max(1, toInt(deletedAt, Date.now()));
    return applyBatch([{ kind, scopeKey, id, deletedAt: ts, updatedAt: ts, text: '' }]);
  }

  function sync({ sinceRev = 0, items = [] } = {}) {
    const pushRes = Array.isArray(items) && items.length > 0
      ? applyBatch(items)
      : { rev: getRev(), applied: 0, items: [] };
    const cleanSince = Math.max(0, toInt(sinceRev, 0));
    const pullRes = list({
      sinceRev: cleanSince,
      includeDeleted: true,
    });
    return {
      rev: pullRes.rev,
      applied: pushRes.applied,
      items: pullRes.items,
      serverTime: Date.now(),
    };
  }

  function putMedia({ mediaKey, items }) {
    const key = optStr(mediaKey, MAX_MEDIA_KEY_LEN);
    if (!key) throw new Error('Invalid mediaKey');
    if (!Array.isArray(items)) throw new Error('Invalid media items');
    const cleanItems = [];
    for (const entry of items) {
      if (!entry || typeof entry !== 'object') continue;
      const dataBase64 = typeof entry.dataBase64 === 'string' ? entry.dataBase64 : '';
      if (!dataBase64) continue;
      cleanItems.push({
        kind: String(entry.kind || 'file').slice(0, 32),
        name: String(entry.name || 'attachment').slice(0, 260),
        mime: String(entry.mime || 'application/octet-stream').slice(0, 128),
        dataBase64,
      });
    }
    const serialized = JSON.stringify(cleanItems);
    if (Buffer.byteLength(serialized, 'utf8') > MAX_MEDIA_JSON_BYTES) {
      throw new Error('Media payload exceeds 20 MB limit');
    }
    const conn = open();
    if (cleanItems.length === 0) {
      conn.prepare('DELETE FROM note_media WHERE media_key = ?').run(key);
      return { mediaKey: key, count: 0 };
    }
    conn.prepare(`
      INSERT INTO note_media (media_key, items_json, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(media_key) DO UPDATE SET
        items_json = excluded.items_json,
        updated_at = excluded.updated_at
    `).run(key, serialized, Date.now());
    return { mediaKey: key, count: cleanItems.length };
  }

  function getMedia(mediaKey) {
    const key = optStr(mediaKey, MAX_MEDIA_KEY_LEN);
    if (!key) return { mediaKey: '', items: null };
    const row = open().prepare('SELECT items_json FROM note_media WHERE media_key = ?').get(key);
    if (!row) return { mediaKey: key, items: null };
    try {
      const parsed = JSON.parse(row.items_json);
      return { mediaKey: key, items: Array.isArray(parsed) ? parsed : null };
    } catch {
      return { mediaKey: key, items: null };
    }
  }

  function summary() {
    const conn = open();
    const counts = conn.prepare(`
      SELECT kind, COUNT(*) AS cnt
      FROM notes
      WHERE deleted_at IS NULL
      GROUP BY kind
    `).all();
    const mediaRow = conn.prepare('SELECT COUNT(*) AS cnt FROM note_media').get();
    const map = { note: 0, favorite: 0 };
    for (const c of counts) map[c.kind] = toInt(c.cnt, 0);
    return {
      rev: getRev(),
      notes: map.note,
      favorites: map.favorite,
      mediaEntries: toInt(mediaRow?.cnt, 0),
    };
  }

  function close() {
    try { db?.close(); } catch {}
    db = undefined;
  }

  return {
    getRev,
    list,
    applyBatch,
    remove,
    sync,
    putMedia,
    getMedia,
    summary,
    close,
  };
}
