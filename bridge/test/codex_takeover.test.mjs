import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  inspectRolloutTurnState,
  resolveCodexTakeover,
} from '../codex_takeover.mjs';

function makeTempDir() {
  return mkdtempSync(join(tmpdir(), 'vh-takeover-'));
}

function makeFakeStore({ threads = {}, projects = { 'C:\\repo': { id: 'proj-1' } } } = {}) {
  return {
    findThreadByNativeId: (id) => threads[id] || null,
    listThreads: () => Object.values(threads),
    projectForDirectory: (cwd) => projects[cwd] || null,
  };
}

function makeFakeApp(calls, { forkId = 'forked-1', turns = [] } = {}) {
  return {
    ensure: async () => {},
    call: async (method, params) => {
      calls.push([method, params]);
      if (method === 'thread/fork') return { thread: { id: forkId, cwd: params.cwd || 'C:\\repo' } };
      if (method === 'thread/turns/list') return { turns };
      return {};
    },
  };
}

test('inspectRolloutTurnState detects idle vs active and lastCompletedTurnId', () => {
  const dir = makeTempDir();
  try {
    const idlePath = join(dir, 'idle.jsonl');
    writeFileSync(idlePath, [
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 't1' } }),
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 't1' } }),
    ].join('\n'));
    assert.deepEqual(inspectRolloutTurnState(idlePath), {
      active: false,
      lastCompletedTurnId: 't1',
      lastTurnId: 't1',
    });

    const activePath = join(dir, 'active.jsonl');
    writeFileSync(activePath, [
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 't1' } }),
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 't1' } }),
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 't2' } }),
    ].join('\n'));
    assert.deepEqual(inspectRolloutTurnState(activePath), {
      active: true,
      lastCompletedTurnId: 't1',
      lastTurnId: 't2',
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover imports directly when unlocked and not yet imported', async () => {
  const dir = makeTempDir();
  try {
    const threads = {};
    const calls = [];
    const res = await resolveCodexTakeover({
      rawId: 'src-1',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Hello' },
      app: makeFakeApp(calls),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async (_cli, method) => {
        if (method === 'agentSessions.import') {
          threads['src-1'] = { id: 't3:import:codex:src-1', rawId: 'import:codex:src-1', nativeThreadIds: ['src-1'], title: 'Hello', projectTitle: 'repo' };
          return { importedCount: 1, skippedCount: 0 };
        }
        return {};
      },
      isLocked: () => false,
      readOwner: () => null,
    });
    assert.equal(res.threadId, 't3:import:codex:src-1');
    assert.equal(res.forked, false);
    assert.equal(res.writerUnlocked, true);
    assert.equal(calls.length, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover releases bridge self-lock without forking', async () => {
  const dir = makeTempDir();
  try {
    let locked = true;
    const threads = {
      'src-2': { id: 't3:import:codex:src-2', rawId: 'import:codex:src-2', nativeThreadIds: ['src-2'], title: 'Self Locked', projectTitle: 'repo' },
    };
    const calls = [];
    const res = await resolveCodexTakeover({
      rawId: 'src-2',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Self Locked' },
      app: makeFakeApp(calls),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async () => ({}),
      releaseWriter: async () => { locked = false; },
      isLocked: () => locked,
      readOwner: () => null,
    });
    assert.equal(res.threadId, 't3:import:codex:src-2');
    assert.equal(res.alreadyTakenOver, true);
    assert.equal(res.releasedLock, true);
    assert.equal(res.forked, false);
    assert.equal(calls.length, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover unsubscribes idle desktop-owner lock without forking', async () => {
  const dir = makeTempDir();
  try {
    let locked = true;
    const ownerCalls = [];
    const threads = {
      'src-3': { id: 't3:import:codex:src-3', rawId: 'import:codex:src-3', nativeThreadIds: ['src-3'], title: 'Desktop Locked', projectTitle: 'repo' },
    };
    const res = await resolveCodexTakeover({
      rawId: 'src-3',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Desktop Locked' },
      app: makeFakeApp([]),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async () => ({}),
      isLocked: () => locked,
      readOwner: () => ({ url: 'ws://127.0.0.1:1234/', token: 'a'.repeat(64), activeTurns: {} }),
      connectOwner: async () => ({
        call: async (method, params) => {
          ownerCalls.push([method, params]);
          if (method === 'thread/unsubscribe') locked = false;
        },
        close: () => {},
      }),
    });
    assert.deepEqual(ownerCalls, [['thread/unsubscribe', { threadId: 'src-3' }]]);
    assert.equal(res.releasedLock, true);
    assert.equal(res.forked, false);
    assert.equal(res.threadId, 't3:import:codex:src-3');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover auto-forks idle externally locked already-imported thread and reuses alias', async () => {
  const dir = makeTempDir();
  try {
    const lockedSet = new Set(['src-4']);
    const threads = {
      'src-4': { id: 't3:import:codex:src-4', rawId: 'import:codex:src-4', nativeThreadIds: ['src-4'], title: 'Imported Locked', projectTitle: 'repo' },
    };
    const calls = [];
    const res = await resolveCodexTakeover({
      rawId: 'src-4',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Imported Locked' },
      app: makeFakeApp(calls, { forkId: 'fork-4' }),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async (_cli, method) => {
        if (method === 'agentSessions.import') {
          threads['fork-4'] = { id: 't3:import:codex:fork-4', rawId: 'import:codex:fork-4', nativeThreadIds: ['fork-4'], title: 'Imported Locked · T3接管', projectTitle: 'repo' };
          return { importedCount: 1, skippedCount: 0 };
        }
        return {};
      },
      isLocked: (_h, id) => lockedSet.has(id),
      readOwner: () => null,
    });
    assert.equal(res.forked, true);
    assert.equal(res.wasActive, false);
    assert.equal(res.threadId, 't3:import:codex:fork-4');
    assert.equal(res.nativeThreadId, 'fork-4');
    assert.equal(res.writerUnlocked, true);
    assert.equal(calls[0][0], 'thread/fork');
    assert.equal(calls[0][1].lastTurnId, undefined);
    assert.equal(calls[1][0], 'thread/setName');
    assert.equal(calls[2][0], 'thread/inject_items');
    assert.equal(calls[3][0], 'thread/unsubscribe');
    assert.equal(calls[3][1].threadId, 'fork-4');

    // Second call reuses alias without forking again.
    const calls2 = [];
    const res2 = await resolveCodexTakeover({
      rawId: 'src-4',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Imported Locked' },
      app: makeFakeApp(calls2, { forkId: 'fork-should-not-happen' }),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async () => ({}),
      isLocked: (_h, id) => lockedSet.has(id),
      readOwner: () => null,
    });
    assert.equal(res2.threadId, 't3:import:codex:fork-4');
    assert.equal(res2.alreadyTakenOver, true);
    assert.equal(calls2.length, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover auto-forks active thread pinning lastCompletedTurnId without touching desktop owner', async () => {
  const dir = makeTempDir();
  try {
    const rolloutPath = join(dir, 'run.jsonl');
    writeFileSync(rolloutPath, [
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'turn-1' } }),
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 'turn-1' } }),
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'turn-2' } }),
    ].join('\n'));
    const threads = {};
    const calls = [];
    let ownerConnected = false;
    const res = await resolveCodexTakeover({
      rawId: 'src-5',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Running Task', rollout_path: rolloutPath },
      app: makeFakeApp(calls, { forkId: 'fork-5' }),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async (_cli, method) => {
        if (method === 'agentSessions.import') {
          threads['fork-5'] = { id: 't3:import:codex:fork-5', rawId: 'import:codex:fork-5', nativeThreadIds: ['fork-5'], title: 'Running Task · T3接管', projectTitle: 'repo' };
          return { importedCount: 1, skippedCount: 0 };
        }
        return {};
      },
      isLocked: (_h, id) => id === 'src-5',
      readOwner: () => ({ url: 'ws://127.0.0.1:1234/', token: 'a'.repeat(64), activeTurns: {} }),
      connectOwner: async () => { ownerConnected = true; throw new Error('must not touch running desktop owner'); },
    });
    assert.equal(ownerConnected, false);
    assert.equal(res.forked, true);
    assert.equal(res.wasActive, true);
    assert.equal(res.threadId, 't3:import:codex:fork-5');
    assert.equal(calls[0][0], 'thread/fork');
    assert.equal(calls[0][1].lastTurnId, 'turn-1');
    assert.equal(calls[2][0], 'thread/inject_items');
    assert.equal(calls[3][0], 'thread/unsubscribe');
    assert.equal(calls[3][1].threadId, 'fork-5');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolveCodexTakeover scans before importing and retries existing unlocked alias before forking again', async () => {
  const dir = makeTempDir();
  try {
    writeFileSync(join(dir, 'vibe-hub-takeovers.json'), JSON.stringify({ 'src-6': 'alias-6' }), 'utf8');
    const threads = {};
    const rpcCalls = [];
    const appCalls = [];
    const res = await resolveCodexTakeover({
      rawId: 'src-6',
      codexHome: dir,
      row: { cwd: 'C:\\repo', title: 'Retry Alias' },
      app: makeFakeApp(appCalls, { forkId: 'must-not-fork' }),
      t3Cli: {},
      t3Store: makeFakeStore({ threads }),
      callRpc: async (_cli, method) => {
        rpcCalls.push(method);
        if (method === 'agentSessions.import') {
          assert.ok(rpcCalls.includes('agentSessions.scan'), 'must call agentSessions.scan before import');
          threads['alias-6'] = { id: 't3:import:codex:alias-6', rawId: 'import:codex:alias-6', nativeThreadIds: ['alias-6'], title: 'Retry Alias · T3接管', projectTitle: 'repo' };
          return { importedCount: 1, skippedCount: 0 };
        }
        return {};
      },
      isLocked: (_h, id) => id === 'src-6',
      readOwner: () => null,
    });
    assert.deepEqual(rpcCalls, ['agentSessions.scan', 'agentSessions.import']);
    assert.equal(appCalls.length, 0);
    assert.equal(res.threadId, 't3:import:codex:alias-6');
    assert.equal(res.nativeThreadId, 'alias-6');
    assert.equal(res.forked, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
