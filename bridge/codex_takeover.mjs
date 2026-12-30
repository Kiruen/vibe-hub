import { randomUUID } from 'node:crypto';
import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  readSync,
  renameSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { connectDesktopOwner, readDesktopOwner } from './desktop_owner.mjs';

const LOCK_ERROR_CODES = new Set(['EBUSY', 'EPERM', 'EACCES']);
const TERMINAL_TURN_EVENTS = new Set([
  'task_complete',
  'turn_aborted',
  'turn_completed',
  'turn_failed',
]);
const ACTIVE_TURN_STATUSES = new Set(['inProgress', 'in_progress', 'running', 'streaming']);

export function cleanWindowsPath(raw) {
  return String(raw || '')
    .replace(/^\\\\\?\\UNC\\/i, '\\\\')
    .replace(/^\\\\\?\\/, '')
    .trim();
}

export function lockFilePath(codexHome, threadId) {
  return join(codexHome, 'thread-writer-locks', `${String(threadId || '').trim()}.lock`);
}

/**
 * Checks whether a Codex thread writer lock is actively held by another process.
 * On Windows, Codex uses a byte-range lock (LockFileEx), so openSync() succeeds
 * while readFileSync() / readSync() throws EBUSY.
 */
export function isCodexThreadLocked(codexHome, threadId) {
  const id = String(threadId || '').trim();
  if (!codexHome || !id) return false;
  const p = lockFilePath(codexHome, id);
  if (!existsSync(p)) return false;
  try {
    readFileSync(p);
    return false;
  } catch (err) {
    if (err && LOCK_ERROR_CODES.has(err.code)) return true;
    return false;
  }
}

export async function waitForCodexUnlock(
  codexHome,
  threadId,
  { timeoutMs = 1500, pollMs = 80, isLocked = isCodexThreadLocked } = {},
) {
  const deadline = Date.now() + Math.max(0, timeoutMs);
  while (isLocked(codexHome, threadId)) {
    if (Date.now() >= deadline) return false;
    await new Promise((resolve) => setTimeout(resolve, pollMs));
  }
  return true;
}

/**
 * Scans the tail of a Codex rollout JSONL file to determine whether the latest
 * turn is currently running and what the last completed turn_id is.
 */
export function inspectRolloutTurnState(rolloutPath, { maxBytes = 4 * 1024 * 1024 } = {}) {
  const fallback = { active: false, lastCompletedTurnId: null, lastTurnId: null };
  if (!rolloutPath || !existsSync(rolloutPath)) return fallback;
  let size = 0;
  try {
    size = statSync(rolloutPath).size;
  } catch {
    return fallback;
  }
  if (size <= 0) return fallback;

  const chunkSizes = [512 * 1024, Math.min(size, maxBytes)];
  let lastCompletedTurnId = null;
  let lastEventType = '';
  let lastTurnId = null;
  let parsedAny = false;

  for (const want of chunkSizes) {
    const len = Math.min(size, want);
    let fd;
    let text = '';
    try {
      fd = openSync(rolloutPath, 'r');
      const buf = Buffer.alloc(len);
      readSync(fd, buf, 0, len, size - len);
      text = buf.toString('utf8');
    } catch {
      return fallback;
    } finally {
      if (fd !== undefined) {
        try { closeSync(fd); } catch {}
      }
    }

    const lines = text.split(/\r?\n/);
    // Drop possibly truncated first line when reading mid-file
    if (len < size && lines.length > 0) lines.shift();

    lastCompletedTurnId = null;
    lastEventType = '';
    lastTurnId = null;
    parsedAny = false;
    for (const line of lines) {
      if (!line || !line.includes('"event_msg"')) continue;
      let obj;
      try { obj = JSON.parse(line); } catch { continue; }
      if (obj?.type !== 'event_msg') continue;
      const evType = String(obj?.payload?.type || '');
      if (evType !== 'task_started' && !TERMINAL_TURN_EVENTS.has(evType)) continue;
      parsedAny = true;
      lastEventType = evType;
      const tid = String(obj?.payload?.turn_id || '').trim() || null;
      if (tid) lastTurnId = tid;
      if (TERMINAL_TURN_EVENTS.has(evType) && tid) {
        lastCompletedTurnId = tid;
      }
    }
    if (lastCompletedTurnId || len >= size || len >= maxBytes) break;
  }

  return {
    active: parsedAny && lastEventType === 'task_started',
    lastCompletedTurnId,
    lastTurnId,
  };
}

export function aliasesFilePath(codexHome) {
  return join(codexHome, 'vibe-hub-takeovers.json');
}

export function loadTakeoverAliases(codexHome) {
  if (!codexHome) return {};
  try {
    const raw = readFileSync(aliasesFilePath(codexHome), 'utf8');
    const data = JSON.parse(raw);
    return data && typeof data === 'object' && !Array.isArray(data) ? data : {};
  } catch {
    return {};
  }
}

export function saveTakeoverAlias(codexHome, sourceThreadId, forkedThreadId) {
  if (!codexHome || !sourceThreadId || !forkedThreadId) return;
  const file = aliasesFilePath(codexHome);
  const current = loadTakeoverAliases(codexHome);
  current[sourceThreadId] = String(forkedThreadId);
  try {
    mkdirSync(dirname(file), { recursive: true });
    const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
    writeFileSync(tmp, JSON.stringify(current, null, 2), 'utf8');
    renameSync(tmp, file);
  } catch {}
}

export async function tryReleaseDesktopOwnerLock(
  codexHome,
  threadId,
  {
    isActive = false,
    timeoutMs = 1500,
    readOwner = readDesktopOwner,
    connect = connectDesktopOwner,
    isLocked = isCodexThreadLocked,
  } = {},
) {
  // Never forcibly unsubscribe an actively running turn in Desktop Codex.
  if (isActive) return { attempted: false, unlocked: false, reason: 'active' };
  const endpoint = readOwner(codexHome);
  if (!endpoint) return { attempted: false, unlocked: false, reason: 'no-owner' };
  if (endpoint.activeTurns?.[threadId]) {
    return { attempted: false, unlocked: false, reason: 'owner-active' };
  }
  let client;
  try {
    client = await connect(endpoint);
    await client.call('thread/unsubscribe', { threadId }, 5000);
  } catch {
    return { attempted: true, unlocked: false, reason: 'rpc-failed' };
  } finally {
    try { client?.close(); } catch {}
  }
  const unlocked = await waitForCodexUnlock(codexHome, threadId, { timeoutMs, isLocked });
  return { attempted: true, unlocked, reason: unlocked ? 'released' : 'still-locked' };
}

function buildForkTitle(rawTitle) {
  const firstLine = String(rawTitle || '').split(/\r?\n/)[0].trim();
  const base = firstLine.replace(/\s*·\s*T3接管$/, '').trim().slice(0, 64) || 'Codex 会话';
  return `${base} · T3接管`;
}

async function resolveLastCompletedTurnIdFromApp(app, threadId) {
  try {
    const res = await app.call('thread/turns/list', { threadId, limit: 15 });
    const turns = Array.isArray(res?.turns) ? res.turns : [];
    for (let i = turns.length - 1; i >= 0; i--) {
      const t = turns[i];
      if (!t?.id) continue;
      if (!ACTIVE_TURN_STATUSES.has(String(t.status || ''))) {
        return String(t.id);
      }
    }
  } catch {}
  return null;
}

export async function ensureT3Project({ cleanCwd, t3Store, t3Cli, callRpc }) {
  let project = t3Store.projectForDirectory(cleanCwd);
  if (!project && cleanCwd) {
    const newProjectId = randomUUID();
    const projTitle = basename(cleanCwd.replace(/[\\/]+$/, '')) || 'Project';
    try {
      await callRpc(
        t3Cli,
        'projects.mutate',
        {
          type: 'project.create',
          commandId: `takeover-proj-${randomUUID()}`,
          projectId: newProjectId,
          title: projTitle,
          workspaceRoot: cleanCwd,
        },
        { timeoutMs: 15_000 },
      );
      project = t3Store.projectForDirectory(cleanCwd) || { id: newProjectId };
    } catch (err) {
      const reason = String(err?.message || err || '').trim();
      throw new Error(
        `请先在 T3 Code 中打开该项目目录：${cleanCwd}${reason ? `（自动添加失败：${reason}）` : ''}`,
      );
    }
  }
  if (!project) {
    throw new Error(`请先在 T3 Code 中打开该项目目录：${cleanCwd || '（未知路径）'}`);
  }
  return project;
}

async function importAndWait({ t3Cli, t3Store, callRpc, projectId, nativeId, findOwned }) {
  // T3's AgentSessionScanner caches discovered candidate files in memory across
  // agentSessions.import calls; calling scan first forces a fresh disk scan so
  // a newly forked Codex rollout is discovered immediately.
  await callRpc(t3Cli, 'agentSessions.scan', {}, { timeoutMs: 30_000 }).catch(() => {});
  const imported = await callRpc(
    t3Cli,
    'agentSessions.import',
    { projectId },
    { timeoutMs: 45_000 },
  );
  let owner = findOwned(nativeId);
  for (const delayMs of [150, 250, 350, 450, 500]) {
    if (owner) break;
    await new Promise((resolve) => setTimeout(resolve, delayMs));
    owner = findOwned(nativeId);
  }
  return { imported, owner };
}

/**
 * Automatically takes over a Codex thread into T3 Code for both idle and
 * actively running conversations:
 * 1. If the writer lock is free, imports directly (preserving thread ID).
 * 2. If locked by our own Bridge app-server, releases it first.
 * 3. If idle and locked by desktop-owner Codex, unsubscribes it cleanly.
 * 4. If still locked (external Codex client or actively running turn), forks
 *    a brand-new unlocked Codex thread (pinning lastTurnId when active),
 *    immediately unsubscribes the fork, waits for unlock, and imports it to T3.
 */
export async function resolveCodexTakeover({
  rawId,
  codexHome,
  row = {},
  app,
  t3Cli,
  t3Store,
  callRpc,
  releaseWriter,
  isThreadActive = () => false,
  autoFork = true,
  isLocked = isCodexThreadLocked,
  readOwner = readDesktopOwner,
  connectOwner = connectDesktopOwner,
  inspectRollout = inspectRolloutTurnState,
  loadAliases = loadTakeoverAliases,
  saveAlias = saveTakeoverAlias,
  unlockTimeoutMs = 1500,
}) {
  const sourceId = String(rawId || '').trim();
  if (!sourceId) throw new Error('缺少 Codex 会话 ID');

  const findOwned = (id) =>
    t3Store.findThreadByNativeId?.(id) ||
    t3Store.listThreads().find((t) => Array.isArray(t.nativeThreadIds) && t.nativeThreadIds.includes(id)) ||
    null;

  const aliases = loadAliases(codexHome);
  const aliasedId = typeof aliases[sourceId] === 'string' && aliases[sourceId].trim()
    ? aliases[sourceId].trim()
    : null;

  // Prefer a previously forked unlocked target if one already exists in T3,
  // or retry importing an existing unlocked alias before creating another fork.
  if (aliasedId && aliasedId !== sourceId) {
    let aliasedOwner = findOwned(aliasedId);
    let aliasedLocked = isLocked(codexHome, aliasedId);
    if (aliasedLocked && typeof releaseWriter === 'function') {
      await Promise.resolve(releaseWriter(aliasedId)).catch(() => {});
      aliasedLocked = !(await waitForCodexUnlock(codexHome, aliasedId, { timeoutMs: unlockTimeoutMs, isLocked }));
    }
    if (aliasedOwner && !aliasedLocked) {
      return {
        threadId: aliasedOwner.id,
        nativeThreadId: aliasedId,
        sourceThreadId: sourceId,
        alreadyTakenOver: true,
        forked: true,
        writerUnlocked: true,
        title: aliasedOwner.title,
        projectTitle: aliasedOwner.projectTitle,
      };
    }
    if (!aliasedOwner && !aliasedLocked) {
      const cleanCwdForAlias = cleanWindowsPath(row?.cwd);
      const aliasProject = t3Store.projectForDirectory(cleanCwdForAlias);
      if (aliasProject) {
        const retried = await importAndWait({
          t3Cli,
          t3Store,
          callRpc,
          projectId: aliasProject.id,
          nativeId: aliasedId,
          findOwned,
        });
        aliasedOwner = retried.owner;
        if (aliasedOwner) {
          return {
            threadId: aliasedOwner.id,
            nativeThreadId: aliasedId,
            sourceThreadId: sourceId,
            alreadyTakenOver: false,
            forked: true,
            writerUnlocked: true,
            importedCount: retried.imported?.importedCount ?? 0,
            skippedCount: retried.imported?.skippedCount ?? 0,
            title: aliasedOwner.title,
            projectTitle: aliasedOwner.projectTitle,
          };
        }
      }
    }
  }

  const rolloutState = inspectRollout(row?.rollout_path);
  const isActive = Boolean(isThreadActive(sourceId) || rolloutState.active);
  const existing = findOwned(sourceId);
  let targetId = sourceId;
  let releasedLock = false;

  let locked = isLocked(codexHome, targetId);
  if (locked && typeof releaseWriter === 'function') {
    await Promise.resolve(releaseWriter(targetId)).catch(() => {});
    const unlocked = await waitForCodexUnlock(codexHome, targetId, { timeoutMs: unlockTimeoutMs, isLocked });
    if (unlocked) {
      locked = false;
      releasedLock = true;
    }
  }
  if (locked && !isActive) {
    const res = await tryReleaseDesktopOwnerLock(codexHome, targetId, {
      isActive,
      timeoutMs: unlockTimeoutMs,
      readOwner,
      connect: connectOwner,
      isLocked,
    });
    if (res.unlocked) {
      locked = false;
      releasedLock = true;
    }
  }

  // Already imported and writer lock is clear — safe to continue directly in T3.
  if (existing && !locked) {
    return {
      threadId: existing.id,
      nativeThreadId: targetId,
      sourceThreadId: sourceId,
      alreadyTakenOver: true,
      forked: false,
      releasedLock,
      writerUnlocked: true,
      title: existing.title,
      projectTitle: existing.projectTitle,
    };
  }

  const cleanCwd = cleanWindowsPath(row?.cwd);
  const project = await ensureT3Project({ cleanCwd, t3Store, t3Cli, callRpc });

  // Not locked and not yet imported — direct lossless import.
  if (!locked && !existing) {
    const { imported, owner } = await importAndWait({
      t3Cli,
      t3Store,
      callRpc,
      projectId: project.id,
      nativeId: targetId,
      findOwned,
    });
    if (!owner) {
      throw new Error(
        `T3 已完成导入扫描（新增 ${imported?.importedCount ?? 0}，跳过 ${imported?.skippedCount ?? 0}），但未找到该会话（可能超过 30 天导入窗口或尚未落盘）`,
      );
    }
    return {
      threadId: owner.id,
      nativeThreadId: targetId,
      sourceThreadId: sourceId,
      alreadyTakenOver: false,
      forked: false,
      wasActive: isActive,
      releasedLock,
      writerUnlocked: !isLocked(codexHome, targetId),
      importedCount: imported?.importedCount ?? 0,
      skippedCount: imported?.skippedCount ?? 0,
      title: owner.title,
      projectTitle: owner.projectTitle,
    };
  }

  // Still locked by another Codex client or running turn: auto-fork an unlocked clone.
  if (!autoFork) {
    throw new Error('该 Codex 会话正被另一个客户端占用，请退出桌面端或启用自动分叉接管');
  }

  await app.ensure();
  let lastTurnId = isActive ? rolloutState.lastCompletedTurnId : null;
  if (isActive && !lastTurnId) {
    lastTurnId = await resolveLastCompletedTurnIdFromApp(app, sourceId);
  }
  const forkParams = {
    threadId: sourceId,
    excludeTurns: true,
    ...(cleanCwd ? { cwd: cleanCwd } : {}),
    ...(isActive && lastTurnId ? { lastTurnId } : {}),
  };

  let forkRes;
  try {
    forkRes = await app.call('thread/fork', forkParams);
  } catch (err) {
    const msg = String(err?.message || err || '');
    if (/in[_\s-]?progress|active turn|running/i.test(msg)) {
      const retryTurnId = await resolveLastCompletedTurnIdFromApp(app, sourceId);
      if (retryTurnId && retryTurnId !== lastTurnId) {
        forkRes = await app.call('thread/fork', {
          threadId: sourceId,
          excludeTurns: true,
          ...(cleanCwd ? { cwd: cleanCwd } : {}),
          lastTurnId: retryTurnId,
        });
      } else {
        throw new Error('该会话第一轮仍在运行且尚无已完成回合，请稍后再由 T3 接管');
      }
    } else {
      throw new Error(`自动分叉接管失败：${msg || '未知错误'}`);
    }
  }

  const forkedId = String(forkRes?.thread?.id || '').trim();
  if (!forkedId) throw new Error('自动分叉未返回新会话 ID');

  const forkName = buildForkTitle(row?.name || row?.title || existing?.title);
  await app.call('thread/setName', { threadId: forkedId, name: forkName }).catch(() => {});
  // Modern Codex creates thin/linked forks with only 2 header lines; T3's
  // agentSessions.import skips rollouts that contain no response_item message.
  // Inject a minimal official boundary marker so T3 discovers the fork while
  // keeping full inherited parent history intact.
  const boundaryText = isActive
    ? '[T3 接管边界] 原对话仍在运行，已基于最近已完成回合继承上下文，可直接继续。'
    : '[T3 接管边界] 已继承原对话完整上下文，可直接继续。';
  await app.call('thread/inject_items', {
    threadId: forkedId,
    items: [{
      type: 'message',
      role: 'user',
      content: [{ type: 'input_text', text: boundaryText }],
    }],
  }).catch(() => {});
  // Immediately release Bridge's own lock on the newly forked thread so T3 can write to it!
  await app.call('thread/unsubscribe', { threadId: forkedId }).catch(() => {});
  const forkUnlocked = await waitForCodexUnlock(codexHome, forkedId, {
    timeoutMs: Math.max(unlockTimeoutMs, 3000),
    isLocked,
  });

  saveAlias(codexHome, sourceId, forkedId);

  const { imported, owner } = await importAndWait({
    t3Cli,
    t3Store,
    callRpc,
    projectId: project.id,
    nativeId: forkedId,
    findOwned,
  });
  if (!owner) {
    throw new Error(
      `已自动创建解锁副本（${forkedId}），但 T3 导入扫描未找到它（新增 ${imported?.importedCount ?? 0}，跳过 ${imported?.skippedCount ?? 0}）`,
    );
  }

  return {
    threadId: owner.id,
    nativeThreadId: forkedId,
    sourceThreadId: sourceId,
    alreadyTakenOver: false,
    forked: true,
    wasActive: isActive,
    releasedLock,
    writerUnlocked: forkUnlocked && !isLocked(codexHome, forkedId),
    importedCount: imported?.importedCount ?? 0,
    skippedCount: imported?.skippedCount ?? 0,
    title: owner.title,
    projectTitle: owner.projectTitle,
  };
}
