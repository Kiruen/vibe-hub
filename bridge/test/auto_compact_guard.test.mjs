import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createAutoCompactGuardManager } from '../auto_compact_guard.mjs';

test('auto compact guard installs PreCompact hook once and toggles state file', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vibe-hub-compact-guard-'));
  try {
    const hooksPath = join(dir, 'hooks.json');
    writeFileSync(
      hooksPath,
      JSON.stringify({ hooks: { SessionStart: [{ hooks: [{ type: 'command', command: 'echo hi' }] }] } }, null, 2),
      'utf8',
    );

    const mgr = createAutoCompactGuardManager({ codexHome: dir, nodePath: 'C:\\Program Files\\nodejs\\node.exe' });
    const initial = mgr.getStatus();
    assert.equal(initial.blockAutoCompact, false);
    assert.equal(initial.hookInstalled, false);

    const enabled = mgr.setEnabled(true);
    assert.equal(enabled.blockAutoCompact, true);
    assert.equal(enabled.hookInstalled, true);

    const hooksAfter = JSON.parse(readFileSync(hooksPath, 'utf8'));
    assert.equal(hooksAfter.hooks.SessionStart.length, 1);
    assert.equal(hooksAfter.hooks.PreCompact.length, 1);
    assert.equal(hooksAfter.hooks.PreCompact[0].matcher, '^auto$');

    // Toggling off and back on must not duplicate the hook entry.
    const disabled = mgr.setEnabled(false);
    assert.equal(disabled.blockAutoCompact, false);
    assert.equal(disabled.hookInstalled, true);

    const reEnabled = mgr.setEnabled(true);
    assert.equal(reEnabled.blockAutoCompact, true);
    const hooksFinal = JSON.parse(readFileSync(hooksPath, 'utf8'));
    assert.equal(hooksFinal.hooks.PreCompact.length, 1);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
