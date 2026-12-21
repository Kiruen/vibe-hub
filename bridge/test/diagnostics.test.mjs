import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createDiagnostics } from '../diagnostics.mjs';

test('diagnostics records outcomes without message contents and rolls over', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vh-diagnostics-'));
  try {
    const log = createDiagnostics(dir, {maxBytes: 1, backups: 2});
    for (let i = 0; i < 4; i++) {
      log.record('delivery.result', {messageId: 'id-' + i, result: 'queued',
        text: 'private-message', token: 'private-token', elapsedMs: 12, attachments: 1});
    }
    assert.equal(readdirSync(dir).length, 3);
    const row = JSON.parse(readFileSync(log.path, 'utf8').trim());
    assert.equal(row.messageId, 'id-3');
    assert.equal(row.result, 'queued');
    assert.equal(row.attachments, 1);
    assert.ok(!JSON.stringify(row).includes('private-'));
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
