import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  aggregateItemStats,
  inspectGitRepos,
  mergeSubagents,
  normalizeSubagentStatus,
} from '../thread_detail.mjs';
import { toMobileItem } from '../presentation.mjs';

test('normalizeSubagentStatus groups running, failed, and completed states', () => {
  assert.equal(normalizeSubagentStatus('running'), 'inProgress');
  assert.equal(normalizeSubagentStatus('in_progress'), 'inProgress');
  assert.equal(normalizeSubagentStatus('queued'), 'inProgress');
  assert.equal(normalizeSubagentStatus('failed'), 'failed');
  assert.equal(normalizeSubagentStatus('cancelled'), 'failed');
  assert.equal(normalizeSubagentStatus('done'), 'completed');
  assert.equal(normalizeSubagentStatus(''), 'completed');
});

test('aggregateItemStats counts messages, tools, subagents, and deduplicates file changes', () => {
  const stats = aggregateItemStats([
    { kind: 'user', text: 'hi' },
    { kind: 'assistant', text: 'hello' },
    { kind: 'tool', status: 'inProgress', changes: [{ path: 'a.js', additions: 4, deletions: 1 }] },
    { kind: 'tool', status: 'completed', changes: [{ path: 'a.js', additions: 2, deletions: 3 }, { path: 'b.js', additions: 5, deletions: 0 }] },
    { kind: 'subagent', status: 'inProgress' },
    { kind: 'subagent', status: 'completed' },
  ]);
  assert.deepEqual(stats, {
    messages: 2,
    userMessages: 1,
    assistantMessages: 1,
    chars: 7,
    userChars: 2,
    assistantChars: 5,
    automationMessages: 0,
    automationChars: 0,
    systemMessages: 0,
    systemChars: 0,
    tools: 2,
    runningTools: 1,
    subagents: 2,
    activeSubagents: 1,
    filesChanged: 2,
    additions: 11,
    deletions: 4,
  });
});

test('mergeSubagents deduplicates by childThreadId/id and sorts running first', () => {
  const merged = mergeSubagents(
    [
      { id: 's1', childThreadId: 't3:c1', title: 'Research', status: 'completed', completedAt: 200, messageCount: 3 },
      { id: 's2', title: 'Fixer', status: 'inProgress', startedAt: 150, messageCount: 1 },
    ],
    [
      { id: 's1-item', childThreadId: 't3:c1', title: 'Research Fallback', status: 'inProgress', prompt: 'find bugs', messageCount: 1 },
      { id: 's3', title: 'Verifier', status: 'completed', completedAt: 300 },
    ],
  );
  assert.equal(merged.length, 3);
  assert.equal(merged[0].status, 'inProgress');
  assert.equal(merged[1].status, 'inProgress');
  const c1 = merged.find((x) => x.childThreadId === 't3:c1');
  assert.equal(c1.title, 'Research');
  assert.equal(c1.prompt, 'find bugs');
  assert.equal(c1.messageCount, 3);
  assert.equal(c1.status, 'inProgress');
});

test('inspectGitRepos returns empty array for empty/non-git directory', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'vh-td-'));
  try {
    assert.deepEqual(await inspectGitRepos(''), []);
    assert.deepEqual(await inspectGitRepos(dir, { force: true }), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('toMobileItem converts subAgentActivity and collabAgentToolCall with subagent metadata', () => {
  const sub = toMobileItem({
    id: 'sa-1',
    type: 'subAgentActivity',
    kind: 'completed',
    agentThreadId: 'child-1',
    agentPath: '/agents/Codebase Auditor',
    prompt: 'audit',
    status: 'completed',
  });
  assert.equal(sub.kind, 'subagent');
  assert.equal(sub.subagent.childThreadId, 'child-1');
  assert.equal(sub.subagent.role, 'Codebase Auditor');

  const collab = toMobileItem({
    id: 'co-1',
    type: 'collabAgentToolCall',
    tool: 'spawn_agent',
    receiverThreadIds: ['child-2'],
    prompt: 'fix bug',
    status: 'inProgress',
  });
  assert.equal(collab.kind, 'subagent');
  assert.equal(collab.subagent.childThreadId, 'child-2');
  assert.equal(collab.subagent.prompt, 'fix bug');
});
