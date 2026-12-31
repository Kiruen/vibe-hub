import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createNotesStore } from '../notes_store.mjs';

test('notes_store supports LWW upsert, tombstones, incremental sync, and media', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vibehub-notes-'));
  const store = createNotesStore(dir);
  try {
    assert.equal(store.getRev(), 0);

    // Insert a note and a favorite
    const push1 = store.applyBatch([
      {
        kind: 'note',
        scopeKey: 'vibe_notes__global',
        id: 'n1',
        text: 'hello note',
        createdAt: 1000,
        updatedAt: 1000,
        sourceItemId: 'item-1',
        sourceExcerpt: 'excerpt',
        sourceOrdinal: 3,
      },
      {
        kind: 'favorite',
        scopeKey: 'vibe_favs_scope:m:pc1',
        id: 'f1',
        text: 'starred command',
        createdAt: 1100,
        updatedAt: 1100,
      },
    ]);
    assert.equal(push1.applied, 2);
    assert.equal(push1.rev, 2);

    // Older edit must be ignored
    const stale = store.applyBatch([
      {
        kind: 'note',
        scopeKey: 'vibe_notes__global',
        id: 'n1',
        text: 'stale edit',
        createdAt: 1000,
        updatedAt: 900,
      },
    ]);
    assert.equal(stale.applied, 0);
    assert.equal(store.list({ kind: 'note' }).items[0].text, 'hello note');

    // Newer edit wins and preserves original createdAt
    const newer = store.applyBatch([
      {
        kind: 'note',
        scopeKey: 'vibe_notes__global',
        id: 'n1',
        text: 'updated note',
        createdAt: 2000,
        updatedAt: 2000,
        mediaKey: 'note_m1',
        attachmentCount: 1,
      },
    ]);
    assert.equal(newer.applied, 1);
    assert.equal(newer.rev, 3);
    const updatedRow = store.list({ kind: 'note' }).items[0];
    assert.equal(updatedRow.text, 'updated note');
    assert.equal(updatedRow.createdAt, 1000);
    assert.equal(updatedRow.mediaKey, 'note_m1');

    // Save media and read back
    store.putMedia({
      mediaKey: 'note_m1',
      items: [{ kind: 'image', name: 'a.png', mime: 'image/png', dataBase64: 'YWJj' }],
    });
    assert.equal(store.getMedia('note_m1').items.length, 1);
    assert.equal(store.getMedia('note_m1').items[0].dataBase64, 'YWJj');

    // Delete with same timestamp beats live row (tombstone tie-break) and cleans media
    const del = store.remove({
      kind: 'note',
      scopeKey: 'vibe_notes__global',
      id: 'n1',
      deletedAt: 2000,
    });
    assert.equal(del.applied, 1);
    assert.equal(del.rev, 4);
    assert.equal(store.getMedia('note_m1').items, null);
    assert.equal(store.list({ kind: 'note' }).items.length, 0);
    assert.equal(store.list({ kind: 'note', includeDeleted: true }).items[0].deletedAt, 2000);

    // Incremental sync from rev 2 returns n1 tombstone only
    const inc = store.sync({ sinceRev: 2 });
    assert.equal(inc.rev, 4);
    assert.equal(inc.items.length, 1);
    assert.equal(inc.items[0].id, 'n1');
    assert.equal(inc.items[0].deletedAt, 2000);

    // Summary reflects live counts
    const sum = store.summary();
    assert.deepEqual(sum, { rev: 4, notes: 0, favorites: 1, mediaEntries: 0 });
  } finally {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
