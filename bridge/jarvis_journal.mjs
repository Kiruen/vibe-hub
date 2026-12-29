import { DatabaseSync } from 'node:sqlite';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';

// Separate authenticated Jarvis transcript journal. Keep operational diagnostics
// free of conversation text and never persist credentials or model request bodies.
export function createJarvisJournal(directory) {
  let db;
  function open() {
    if (db) return db;
    mkdirSync(directory, { recursive: true });
    db = new DatabaseSync(join(directory, 'jarvis-journal.sqlite'));
    db.exec('PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000; CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, payload TEXT NOT NULL)');
    return db;
  }
  function append(events) {
    if (!Array.isArray(events) || events.length > 100) throw Error('Invalid journal batch');
    const connection = open();
    const insert = connection.prepare('INSERT OR IGNORE INTO events (id,payload) VALUES (?,?)');
    let accepted = 0;
    connection.exec('BEGIN');
    try {
      for (const event of events) {
        if (!event || typeof event.id !== 'string' || !event.id.trim() || event.id.length > 100 ||
            !['recognized', 'request', 'result', 'superseded', 'import'].includes(event.kind)) continue;
        const row = {
          id: event.id,
          kind: event.kind,
          at: Number.isFinite(event.at) ? event.at : Date.now(),
          request: String(event.request ?? '').slice(0, 1500),
          response: String(event.response ?? '').slice(0, 1500),
          reason: String(event.reason ?? '').slice(0, 120),
          target: String(event.target ?? '').slice(0, 220),
          elapsedMs: Number.isFinite(event.elapsedMs) ? event.elapsedMs : undefined,
          confidence: Number.isFinite(event.confidence) ? event.confidence : undefined,
        };
        const res = insert.run(row.id, JSON.stringify(row));
        if (res?.changes === 1) accepted++;
      }
      connection.exec('DELETE FROM events WHERE rowid <= (SELECT max(rowid) - 20000 FROM events)');
      connection.exec('COMMIT');
    } catch (error) {
      connection.exec('ROLLBACK');
      throw error;
    }
    return { accepted };
  }
  function read(params = {}) {
    const limit = Math.round(Math.max(1, Math.min(200, Number(params.limit) || 60)));
    const parsedBefore = Number(params.before);
    const before = Number.isFinite(parsedBefore) && params.before !== null && params.before !== undefined && params.before !== ''
      ? parsedBefore
      : Number.MAX_SAFE_INTEGER;
    const rows = open().prepare('SELECT rowid,payload FROM events WHERE rowid < ? ORDER BY rowid DESC LIMIT ?').all(before, limit);
    return { items: rows.map(row => JSON.parse(row.payload)), nextBefore: rows.length === limit ? rows.at(-1).rowid : null };
  }
  function close() { try { db?.close(); } catch {} db = undefined; }
  return { append, read, close };
}
