import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createJarvisJournal } from '../jarvis_journal.mjs';

test('Jarvis journal persists and deduplicates replayed events with pagination', () => {
  const directory = mkdtempSync(join(tmpdir(), 'vibe-jarvis-'));
  const journal = createJarvisJournal(directory);
  const events = [
    { id: 'phone-1', kind: 'request', request: 'SSD备份' },
    { id: 'phone-2', kind: 'result', response: '完成', target: 'host::thread', apiKey: 'ignored' },
  ];
  assert.equal(journal.append(events).accepted, 2);
  journal.append(events);
  const reopened = createJarvisJournal(directory);
  const page = reopened.read({ limit: 1 });
  assert.equal(page.items[0].id, 'phone-2');
  assert.equal(page.items[0].target, 'host::thread');
  assert.ok(!('apiKey' in page.items[0]));
  assert.equal(reopened.read({ before: page.nextBefore, limit: 1 }).items[0].id, 'phone-1');
  assert.equal(reopened.read({ limit: 20 }).items.length, 2);
});
