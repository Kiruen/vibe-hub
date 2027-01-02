import { existsSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, extname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { isInterruptedTurn } from './turn_status.mjs';
import { createCursorStore } from './history_lag.mjs';
import { classifyUserMessage, cleanAssistantMessage } from './message_stats.mjs';
import { sanitizeAssistantText, stripContextHandoff } from './providers/handoff.mjs';

function guessAttachmentMime(filePath) {
  const lower = String(filePath || '').toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  return 'application/octet-stream';
}

function originalAttachmentName(filePath) {
  const base = basename(String(filePath || ''));
  const m = base.match(/^\d{10,}-[0-9a-f]{6,}-(.+)$/i);
  return m ? m[1] : base;
}

export function extractInlineT3Citations(rawText) {
  const input = String(rawText || '');
  const annotations = [];
  const re = /\[[^\]]*\]\((t3-citation:\/\/[^)\s]+)\)/g;
  const cleaned = input
    .replace(re, (_full, uri) => {
      try {
        const quoted = new URL(uri).searchParams.get('text');
        const trimmed = String(quoted || '').trim();
        if (trimmed) annotations.push(trimmed);
        return '';
      } catch {
        return '';
      }
    })
    .replace(/[ \t]{2,}/g, ' ')
    .trim();
  return { text: cleaned, annotations };
}

export function extractInlineT3Attachments(rawText, { fileExists = existsSync, onAllowPath = null } = {}) {
  const text = String(rawText || '');
  const match = text.match(/(?:^|\n\n)(?:\[Attachments\]|请查看以下附件：)\n((?:-\s+.+(?:\n|$))+)\s*$/);
  if (!match) return { text, attachments: [] };
  const stripped = text.slice(0, match.index).trim();
  const attachments = [];
  for (const line of match[1].split(/\r?\n/)) {
    const p = line.replace(/^-\s+/, '').trim();
    if (!p || !fileExists(p)) continue;
    onAllowPath?.(p);
    const mime = guessAttachmentMime(p);
    attachments.push({
      kind: mime.startsWith('image/') ? 'image' : 'file',
      name: originalAttachmentName(p),
      path: p,
      mime,
    });
  }
  return { text: stripped, attachments };
}

function toEpochSec(iso) {
  if (!iso) return 0;
  const ms = Date.parse(String(iso));
  return Number.isFinite(ms) ? Math.floor(ms / 1000) : 0;
}

export function createT3Store(t3UserDataDir = join(homedir(), '.t3', 'userdata'), allowMediaPath = null) {
  const dbPath = join(t3UserDataDir, 'statev2.sqlite');
  let db = null;
  let listStmt = null;
  let activeRunsStmt = null;
  let lastExecutedRunStmt = null;
  let nativeThreadsStmt = null;
  let findByNativeIdStmt = null;
  let threadStmt = null;
  let timelineStmt = null;
  let htmlRendersStmt = null;
  let queuedRowsMsgIdsStmt = null;
  let projectsStmt = null;
  let lastSelectionStmt = null;
  let listQueuedRunsStmt = null;
  let activeRunOneStmt = null;
  let msgByIdStmt = null;
  const cursors = createCursorStore();
  const pageSize = 120;
  let cachedListVersion = '';
  let cachedList = [];
  let cachedActiveVersion = '';
  let cachedActiveStarts = new Map();
  let lastReadErrorAt = 0;
  let lastListOk = true;
  const cachedThreads = new Map(); // rawId -> { version, value }

  function logReadError(label, err) {
    const now = Date.now();
    if (now - lastReadErrorAt < 10_000) return;
    lastReadErrorAt = now;
    try {
      console.error(`[t3_store] ${label}:`, err?.message || err);
    } catch {}
  }

  function getDbVersion() {
    if (!existsSync(dbPath)) return '';
    try {
      const dbStat = statSync(dbPath);
      const walPath = `${dbPath}-wal`;
      const walKey = existsSync(walPath)
        ? (() => { const w = statSync(walPath); return `${w.mtimeMs}:${w.size}`; })()
        : '0:0';
      return `${dbStat.mtimeMs}:${dbStat.size}|${walKey}`;
    } catch {
      return '';
    }
  }

  function ensureDb() {
    if (db) return true;
    if (!existsSync(dbPath)) return false;
    try {
      db = new DatabaseSync(dbPath, { readOnly: true });
      // Speed up cold reads against T3's large WAL database without mutating anything.
      try {
        db.exec('PRAGMA busy_timeout = 3000; PRAGMA mmap_size = 268435456; PRAGMA cache_size = -65536; PRAGMA temp_store = MEMORY;');
      } catch {}
      // Inspect optional columns once so queries stay compatible with older T3 schemas.
      const runColumns = new Set(db.prepare('PRAGMA table_info(orchestration_v2_projection_runs)').all().map((c) => c.name));
      const msgColumns = new Set(db.prepare('PRAGMA table_info(orchestration_v2_projection_messages)').all().map((c) => c.name));
      const itemColumns = new Set(db.prepare('PRAGMA table_info(orchestration_v2_projection_turn_items)').all().map((c) => c.name));
      const hasRunOrdinal = runColumns.has('ordinal');
      const hasTimelineRunOrder = hasRunOrdinal && msgColumns.has('run_id') && itemColumns.has('run_id');
      listStmt = db.prepare(`
        SELECT
          t.thread_id,
          t.project_id,
          t.title,
          t.default_provider,
          t.created_at,
          ${hasTimelineRunOrder ? `COALESCE(
            (SELECT m.created_at
             FROM orchestration_v2_projection_messages m
             LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = m.run_id
             WHERE m.thread_id = t.thread_id AND m.role IN ('user','assistant')
             ORDER BY COALESCE(r.ordinal, 0) DESC, m.created_at DESC, m.message_id DESC
             LIMIT 1),
            (SELECT COALESCE(r.completed_at, r.requested_at)
             FROM orchestration_v2_projection_runs r
             WHERE r.thread_id = t.thread_id
             ORDER BY r.ordinal DESC
             LIMIT 1),
            t.created_at
          )` : `COALESCE((SELECT MAX(m.created_at) FROM orchestration_v2_projection_messages m
                    WHERE m.thread_id = t.thread_id AND m.role IN ('user','assistant')), t.created_at)`} AS activity_at,
          json_extract(t.payload_json, '$.pinnedAt') AS pinned_at,
          json_extract(t.payload_json, '$.lineage.parentThreadId') AS parent_thread_id,
          json_extract(t.payload_json, '$.lineage.relationshipToParent') AS parent_rel,
          json_extract(t.payload_json, '$.forkedFrom.threadId') AS forked_from_thread_id,
          json_extract(t.payload_json, '$.forkedFrom.runId') AS forked_from_run_id,
          parent.title AS parent_title,
          p.title AS project_title,
          p.workspace_root AS workspace_root
        FROM orchestration_v2_projection_threads t
        LEFT JOIN orchestration_v2_projection_threads parent
          ON parent.thread_id = COALESCE(
            NULLIF(json_extract(t.payload_json, '$.forkedFrom.threadId'), ''),
            CASE WHEN json_extract(t.payload_json, '$.lineage.relationshipToParent') = 'fork'
              THEN json_extract(t.payload_json, '$.lineage.parentThreadId') END
          )
        LEFT JOIN projection_projects p ON t.project_id = p.project_id
        WHERE t.deleted_at IS NULL
          AND t.archived_at IS NULL
          AND (
            t.thread_id NOT LIKE 'import:codex:%'
            OR EXISTS (SELECT 1 FROM orchestration_v2_projection_runs r WHERE r.thread_id = t.thread_id)
          )
          AND t.thread_id NOT LIKE 'thread:subagent:%'
        ORDER BY CASE WHEN json_extract(t.payload_json, '$.pinnedAt') IS NOT NULL THEN 0 ELSE 1 END, activity_at DESC
        LIMIT 500
      `);
      // Keep the partial-index predicate and exclude idle subagents from active work.
      lastExecutedRunStmt = db.prepare(`
        SELECT run_id, status, completed_at
        FROM orchestration_v2_projection_runs
        WHERE thread_id = ? AND status <> 'queued'
          ${runColumns.has('payload_json') ? "AND NOT (status = 'cancelled' AND json_extract(payload_json, '$.startedAt') IS NULL)" : ''}
        ORDER BY (completed_at IS NULL) DESC,
                 ${hasRunOrdinal ? 'ordinal DESC,' : 'completed_at DESC, requested_at DESC,'}
                 run_id DESC
        LIMIT 1
      `);
      activeRunsStmt = db.prepare(`
        SELECT thread_id, requested_at AS started_at
        FROM orchestration_v2_projection_runs
        WHERE completed_at IS NULL
          AND status IN ('preparing', 'running', 'queued', 'starting', 'in_progress', 'waiting', 'pending')
          AND status <> 'queued'
        UNION ALL
        SELECT thread_id, COALESCE(json_extract(payload_json, '$.startedAt'), updated_at) AS started_at
        FROM orchestration_v2_projection_turn_items
        WHERE type IN ('command_execution', 'dynamic_tool', 'subagent')
          AND status NOT IN ('completed', 'interrupted', 'failed', 'cancelled')
          AND status IN ('preparing', 'running', 'queued', 'starting', 'in_progress', 'waiting', 'pending')
          ${itemColumns.has('run_id') ? `AND NOT EXISTS (
            SELECT 1 FROM orchestration_v2_projection_runs r
            WHERE r.run_id = orchestration_v2_projection_turn_items.run_id
              AND r.status IN ('interrupted', 'cancelled', 'rolled_back')
          )` : ''}
      `);
      threadStmt = db.prepare(`
        SELECT
          t.thread_id,
          t.project_id,
          t.title,
          t.default_provider,
          t.created_at,
          t.updated_at,
          t.deleted_at,
          t.archived_at,
          t.payload_json,
          parent.title AS parent_title,
          p.title AS project_title,
          p.workspace_root AS workspace_root
        FROM orchestration_v2_projection_threads t
        LEFT JOIN orchestration_v2_projection_threads parent
          ON parent.thread_id = COALESCE(
            NULLIF(json_extract(t.payload_json, '$.forkedFrom.threadId'), ''),
            CASE WHEN json_extract(t.payload_json, '$.lineage.relationshipToParent') = 'fork'
              THEN json_extract(t.payload_json, '$.lineage.parentThreadId') END
          )
        LEFT JOIN projection_projects p ON t.project_id = p.project_id
        WHERE t.thread_id = ?
        LIMIT 1
      `);
      timelineStmt = db.prepare(
        hasTimelineRunOrder
          ? `
        WITH timeline AS (
          SELECT m.message_id, NULL AS turn_item_id, m.role, m.streaming, m.created_at,
                 NULL AS type, NULL AS status, NULL AS updated_at, m.payload_json,
                 COALESCE(r.ordinal, 0) AS run_order,
                 m.created_at AS sort_key, 'm:' || m.message_id AS item_key
          FROM orchestration_v2_projection_messages m
          LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = m.run_id
          WHERE m.thread_id = ?
          UNION ALL
          SELECT NULL, ti.turn_item_id, NULL, NULL, NULL, ti.type, ti.status, ti.updated_at, ti.payload_json,
                 COALESCE(r.ordinal, 0) AS run_order,
                 CASE WHEN json_valid(ti.payload_json) THEN
                   CASE WHEN ti.type = 'dynamic_tool' AND ti.payload_json LIKE '%htmlRender%' THEN
                     COALESCE(json_extract(ti.payload_json, '$.completedAt'),
                              json_extract(ti.payload_json, '$.startedAt'), ti.updated_at)
                   ELSE COALESCE(json_extract(ti.payload_json, '$.createdAt'), ti.updated_at) END
                 ELSE ti.updated_at END,
                 't:' || ti.turn_item_id
          FROM orchestration_v2_projection_turn_items ti
          LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = ti.run_id
          WHERE ti.thread_id = ?
            AND ti.type IN ('reasoning', 'command_execution', 'dynamic_tool', 'file_change', 'web_search', 'file_search', 'subagent', 'error')
        )
        SELECT * FROM timeline WHERE (run_order, sort_key, item_key) < (?, ?, ?)
        ORDER BY run_order DESC, sort_key DESC, item_key DESC LIMIT ?
      `
          : `
        WITH timeline AS (
          SELECT message_id, NULL AS turn_item_id, role, streaming, created_at,
                 NULL AS type, NULL AS status, NULL AS updated_at, payload_json,
                 0 AS run_order,
                 created_at AS sort_key, 'm:' || message_id AS item_key
          FROM orchestration_v2_projection_messages WHERE thread_id = ?
          UNION ALL
          SELECT NULL, turn_item_id, NULL, NULL, NULL, type, status, updated_at, payload_json,
                 0 AS run_order,
                 CASE WHEN json_valid(payload_json) THEN
                   CASE WHEN type = 'dynamic_tool' AND payload_json LIKE '%htmlRender%' THEN
                     COALESCE(json_extract(payload_json, '$.completedAt'),
                              json_extract(payload_json, '$.startedAt'), updated_at)
                   ELSE COALESCE(json_extract(payload_json, '$.createdAt'), updated_at) END
                 ELSE updated_at END,
                 't:' || turn_item_id
          FROM orchestration_v2_projection_turn_items
          WHERE thread_id = ?
            AND type IN ('reasoning', 'command_execution', 'dynamic_tool', 'file_change', 'web_search', 'file_search', 'subagent', 'error')
        )
        SELECT * FROM timeline WHERE (run_order, sort_key, item_key) < (?, ?, ?)
        ORDER BY run_order DESC, sort_key DESC, item_key DESC LIMIT ?
      `,
      );
      return true;
    } catch {
      try { db?.close(); } catch {}
      db = null;
      listStmt = null;
      activeRunsStmt = null;
      lastExecutedRunStmt = null;
      nativeThreadsStmt = null;
      findByNativeIdStmt = null;
      threadStmt = null;
      timelineStmt = null;
      htmlRendersStmt = null;
      queuedRowsMsgIdsStmt = null;
      projectsStmt = null;
      lastSelectionStmt = null;
      countMessagesStmt = null;
      statsRolesStmt = null;
      statsDailyStmt = null;
      statsHourlyStmt = null;
      listQueuedRunsStmt = null;
      activeRunOneStmt = null;
      msgByIdStmt = null;
      return false;
    }
  }

  function listHtmlRenders(rawId) {
    if (!ensureDb()) return [];
    try {
      htmlRendersStmt ??= db.prepare(`
        SELECT turn_item_id, updated_at, payload_json
        FROM orchestration_v2_projection_turn_items
        WHERE thread_id = ?
          AND type = 'dynamic_tool'
          AND payload_json LIKE '%htmlRender%'
        ORDER BY ordinal ASC
      `);
      const rows = htmlRendersStmt.all(rawId);
      const renders = [];
      for (const r of rows) {
        try {
          const p = JSON.parse(r.payload_json || '{}');
          const out = typeof p.output === 'string' ? JSON.parse(p.output) : p.output;
          const hr = out?.htmlRender;
          if (hr?.attachmentId) {
            const attId = String(hr.attachmentId).trim();
            const htmlPath = join(t3UserDataDir, 'attachments', `${attId}.html`);
            if (existsSync(htmlPath)) {
              renders.push({
                id: String(r.turn_item_id),
                createdAt: String(p.completedAt || p.startedAt || r.updated_at || ''),
                title: String(hr.title || '可视化图表'),
                attachmentId: attId,
              });
            }
          }
        } catch {}
      }
      return renders;
    } catch {
      return [];
    }
  }

  function getHtmlAttachmentPath(attachmentId) {
    const clean = String(attachmentId || '').trim();
    if (!/^[a-zA-Z0-9_-]+$/.test(clean)) return '';
    const full = join(t3UserDataDir, 'attachments', `${clean}.html`);
    return existsSync(full) ? full : '';
  }

  function getActiveThreadStarts(version = getDbVersion()) {
    if (version && version === cachedActiveVersion) return cachedActiveStarts;
    if (!ensureDb()) return new Map();
    try {
      const starts = new Map();
      for (const r of activeRunsStmt.all()) {
        const tid = String(r.thread_id || '');
        if (!tid) continue;
        const ts = toEpochSec(r.started_at);
        const prev = starts.get(tid);
        if (prev === undefined || (ts > 0 && (prev === 0 || ts < prev))) {
          starts.set(tid, ts);
        }
      }
      cachedActiveVersion = version;
      cachedActiveStarts = starts;
      return starts;
    } catch (err) {
      logReadError('getActiveThreadStarts', err);
      return cachedActiveStarts;
    }
  }

  function readTurnStatus(rawId, isActive) {
    const last = lastExecutedRunStmt.get(rawId);
    return {
      runId: last?.run_id ?? null,
      runStatus: last?.status ?? null,
      status: isActive ? 'active' : isInterruptedTurn(last?.status) ? 'paused' : 'idle',
    };
  }

  function listThreads() {
    const version = getDbVersion();
    if (version && version === cachedListVersion) return cachedList;
    if (!ensureDb()) {
      lastListOk = false;
      return cachedList;
    }
    try {
      const activeStarts = getActiveThreadStarts(version);
      const nativeThreads = new Map();
      try {
        nativeThreadsStmt ??= db.prepare(`
          SELECT thread_id, payload_json
          FROM orchestration_v2_projection_provider_threads WHERE provider = 'codex'
        `);
        for (const row of nativeThreadsStmt.all()) {
          let id;
          try { id = JSON.parse(row.payload_json)?.nativeThreadRef?.nativeId; } catch {}
          if (typeof id !== 'string' || !id) continue;
          if (!nativeThreads.has(row.thread_id)) nativeThreads.set(row.thread_id, new Set());
          nativeThreads.get(row.thread_id).add(id);
        }
      } catch {} // Older T3 stores may not have provider thread projections.
      const rows = listStmt.all();
      const result = rows.map((r) => {
        const rawId = String(r.thread_id);
        const isActive = activeStarts.has(rawId);
        const activeSince = isActive ? (activeStarts.get(rawId) || 0) : 0;
        const rawParentId = String(
          r.forked_from_thread_id ||
            (r.parent_rel === 'fork' ? r.parent_thread_id : '') ||
            '',
        ).trim();
        const forkedFrom = rawParentId
          ? {
              threadId: rawParentId.startsWith('t3:') || rawParentId.startsWith('import:codex:')
                ? rawParentId
                : `t3:${rawParentId}`,
              title: String(r.parent_title || '原对话').slice(0, 150),
              ...(r.forked_from_run_id ? { runId: String(r.forked_from_run_id) } : {}),
            }
          : null;
        return {
          id: `t3:${rawId}`,
          rawId,
          nativeThreadIds: [...(nativeThreads.get(rawId) ?? [])],
          title: String(r.title || 'T3 对话').slice(0, 300),
          preview: `T3 · ${r.default_provider || 'antigravity'}`,
          cwd: String(r.workspace_root || ''),
          projectTitle: String(r.project_title || ''),
          defaultProvider: String(r.default_provider || 'antigravity'),
          pinned: Boolean(r.pinned_at),
          ...(forkedFrom ? { forkedFrom } : {}),
          ...readTurnStatus(rawId, isActive),
          activeSince: activeSince > 0 ? activeSince : null,
          createdAt: toEpochSec(r.created_at),
          updatedAt: Math.max(toEpochSec(r.activity_at), activeSince),
        };
      });
      cachedListVersion = version;
      cachedList = result;
      lastListOk = true;
      return result;
    } catch (err) {
      logReadError('listThreads', err);
      lastListOk = false;
      return cachedList;
    }
  }

  function readExactContextUsage(rawId, activeProviderThreadId = '') {
    let ctx = null;
    try {
      const ptRows = db.prepare(`
        SELECT provider_thread_id, updated_at,
          json_extract(payload_json, '$.contextUsage.usedTokens') AS used_tokens,
          json_extract(payload_json, '$.contextUsage.maxTokens') AS max_tokens
        FROM orchestration_v2_projection_provider_threads
        WHERE thread_id = ?
          AND json_type(payload_json, '$.contextUsage') = 'object'
        ORDER BY CASE WHEN provider_thread_id = ? THEN 0 ELSE 1 END, updated_at DESC
        LIMIT 5
      `).all(rawId, String(activeProviderThreadId || ''));
      for (const r of ptRows) {
        const used = Number(r?.used_tokens);
        const limit = Number(r?.max_tokens);
        if (Number.isFinite(used) && used >= 0 && Number.isFinite(limit) && limit > 0) {
          const candidate = {
            used: Math.round(used),
            limit: Math.round(limit),
            percent: Math.min(100, Math.round((used / limit) * 100)),
            input: 0,
            cachedInput: 0,
            cacheWrite: 0,
            output: 0,
            reasoning: 0,
            sessionTotal: 0,
            sessionInput: 0,
            sessionCachedInput: 0,
            sessionCacheWrite: 0,
            sessionOutput: 0,
            sessionReasoning: 0,
            turnCount: 0,
            usageScope: 'turn',
            source: 't3-native',
            estimated: false,
          };
          if (!ctx) ctx = candidate;
          if (used > 0) {
            ctx = candidate;
            break;
          }
        }
      }
    } catch {}
    if (!ctx) return null;
    try {
      const turnAgg = db.prepare(`
        SELECT
          COUNT(*) AS turn_count,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.inputTokens') AS REAL), 0)) AS session_input,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.cachedInputTokens') AS REAL), 0)) AS session_cached_input,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.cacheCreationTokens') AS REAL), 0)) AS session_cache_write,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.outputTokens') AS REAL), 0)) AS session_output,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.reasoningTokens') AS REAL), 0)) AS session_reasoning,
          SUM(COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.inputTokens') AS REAL), 0)
            + COALESCE(CAST(json_extract(payload_json, '$.turnTokenUsage.outputTokens') AS REAL), 0)) AS session_total
        FROM orchestration_v2_projection_provider_turns
        WHERE thread_id = ?
          AND json_extract(payload_json, '$.turnTokenUsage.usageStatus') IN ('complete', 'partial')
      `).get(rawId);
      const lastTurn = db.prepare(`
        SELECT
          json_extract(payload_json, '$.turnTokenUsage.inputTokens') AS input_tokens,
          json_extract(payload_json, '$.turnTokenUsage.cachedInputTokens') AS cached_input_tokens,
          json_extract(payload_json, '$.turnTokenUsage.cacheCreationTokens') AS cache_write_tokens,
          json_extract(payload_json, '$.turnTokenUsage.outputTokens') AS output_tokens,
          json_extract(payload_json, '$.turnTokenUsage.reasoningTokens') AS reasoning_tokens
        FROM orchestration_v2_projection_provider_turns
        WHERE thread_id = ?
          AND json_extract(payload_json, '$.turnTokenUsage.usageStatus') IN ('complete', 'partial')
        ORDER BY ordinal DESC
        LIMIT 1
      `).get(rawId);
      if (lastTurn) {
        ctx.input = Math.max(0, Math.round(Number(lastTurn.input_tokens) || 0));
        ctx.cachedInput = Math.max(0, Math.round(Number(lastTurn.cached_input_tokens) || 0));
        ctx.cacheWrite = Math.max(0, Math.round(Number(lastTurn.cache_write_tokens) || 0));
        ctx.output = Math.max(0, Math.round(Number(lastTurn.output_tokens) || 0));
        ctx.reasoning = Math.max(0, Math.round(Number(lastTurn.reasoning_tokens) || 0));
      }
      ctx.sessionTotal = Math.max(0, Math.round(Number(turnAgg?.session_total) || 0));
      ctx.sessionInput = Math.max(0, Math.round(Number(turnAgg?.session_input) || 0));
      ctx.sessionCachedInput = Math.max(0, Math.round(Number(turnAgg?.session_cached_input) || 0));
      ctx.sessionCacheWrite = Math.max(0, Math.round(Number(turnAgg?.session_cache_write) || 0));
      ctx.sessionOutput = Math.max(0, Math.round(Number(turnAgg?.session_output) || 0));
      ctx.sessionReasoning = Math.max(0, Math.round(Number(turnAgg?.session_reasoning) || 0));
      ctx.turnCount = Math.max(0, Math.round(Number(turnAgg?.turn_count) || 0));
    } catch {}
    return ctx;
  }

  function readThread(prefixedId, before = null) {
    const rawId = String(prefixedId || '').replace(/^t3:/, '');
    if (!rawId) return null;
    const version = getDbVersion();
    const hit = cachedThreads.get(rawId);
    if (before === null && version && hit && hit.version === version) {
      cachedThreads.delete(rawId);
      cachedThreads.set(rawId, hit);
      return hit.value;
    }
    if (!ensureDb()) return null;
    try {
      const row = threadStmt.get(rawId);
      if (!row) return null;
      const cursor = before === null
        ? { runOrder: Number.MAX_SAFE_INTEGER, sortKey: '~', itemKey: '~' }
        : cursors.resolve(rawId, before);
      if (!cursor) return null;
      const rows = timelineStmt.all(rawId, rawId, cursor.runOrder ?? 0, cursor.sortKey, cursor.itemKey, pageSize + 1);
      const visible = rows.slice(0, pageSize);
      const oldest = visible.at(-1);
      const more = rows.length > pageSize;
      const order = new Map(visible.map((entry, index) => [entry.item_key, index]));
      const queuedMessageIds = new Set();
      try {
        queuedRowsMsgIdsStmt ??= db.prepare(`
          SELECT json_extract(payload_json, '$.userMessageId') AS msg_id
          FROM orchestration_v2_projection_runs
          WHERE thread_id = ? AND status = 'queued' AND completed_at IS NULL
        `);
        const queuedRows = queuedRowsMsgIdsStmt.all(rawId);
        for (const qr of queuedRows) {
          if (qr?.msg_id) queuedMessageIds.add(String(qr.msg_id));
        }
      } catch {}
      const msgRows = visible.filter(entry => entry.message_id !== null && !queuedMessageIds.has(String(entry.message_id)));
      const timeline = [];
      for (const m of msgRows) {
        let payload = null;
        try {
          payload = JSON.parse(m.payload_json || '{}');
        } catch {
          payload = {};
        }
        let text = String(payload?.text || '').trim();
        // Clean T3 internal inline image refs and placeholder text
        text = text
          .replace(/!\[[^\]]*\]\(t3-context:\/\/[^)]+\)/g, '')
          .replace(/\[User attached one or more files without additional text\.[^\]]*\]/g, '')
          .trim();
        const attachments = [];
        const rawAtts = Array.isArray(payload?.attachments) ? payload.attachments : [];
        for (const att of rawAtts) {
          const aid = String(att?.id || att?.attachmentId || '').trim();
          const mime = String(att?.mimeType || att?.mime_type || 'image/png').toLowerCase();
          const name = String(att?.name || 'image.png').trim();
          if (!/^[A-Za-z0-9_.-]+$/.test(aid)) continue;
          const ext = att?.type === 'file' ? extname(name).toLowerCase() : mime.includes('jpeg') || mime.includes('jpg')
            ? '.jpg'
            : (mime.includes('webp') ? '.webp' : (mime.includes('gif') ? '.gif' : '.png'));
          let filePath = join(t3UserDataDir, 'attachments', `${aid}${ext}`);
          if (!existsSync(filePath)) {
            filePath = join(t3UserDataDir, 'attachments', `${aid}.png`);
          }
          if (existsSync(filePath)) {
            allowMediaPath?.(filePath);
            attachments.push({
              kind: mime.startsWith('image/') ? 'image' : 'file',
              name,
              path: filePath,
              mime,
            });
          }
        }
        let annotations = [];
        let role = m.role === 'user' ? 'user' : 'assistant';
        if (role === 'user') {
          text = stripContextHandoff(text);
          const extractedCitations = extractInlineT3Citations(text);
          if (extractedCitations.annotations.length) {
            text = extractedCitations.text;
            annotations = extractedCitations.annotations;
          }
          const extractedAtts = extractInlineT3Attachments(text, {
            fileExists: existsSync,
            onAllowPath: allowMediaPath,
          });
          if (extractedAtts.attachments.length) {
            text = extractedAtts.text;
            attachments.push(...extractedAtts.attachments);
          }
          const notifKind = String(payload?.notification?.source?.kind || '').toLowerCase();
          const isSystemNotif =
            notifKind === 'background_task' ||
            notifKind === 'background_command' ||
            (notifKind === 'system' && payload?.createdBy !== 'user') ||
            (payload?.createdBy === 'agent' &&
              payload?.creationSource === 'provider' &&
              /^Background task (?:completed|failed|updated)\.?$/i.test(text));
          if (isSystemNotif) {
            role = 'system';
            if (/^Background task completed\.?$/i.test(text)) text = '后台任务已完成';
            else if (/^Background task failed\.?$/i.test(text)) text = '后台任务失败';
            else if (/^Background task updated\.?$/i.test(text)) text = '后台任务状态更新';
          }
        } else {
          const cleaned = sanitizeAssistantText(text);
          text = cleaned.text;
          if (!text && cleaned.systemSummaries.length > 0 && attachments.length === 0) {
            role = 'system';
            text = cleaned.systemSummaries.join(' · ');
          }
        }
        if (!text && attachments.length === 0 && annotations.length === 0) continue;
        timeline.push({
          order: order.get(m.item_key),
          item: {
            id: String(m.message_id || `t3m-${timeline.length}`),
            ...(String(m.message_id).startsWith('m-local-') ? { clientId: m.message_id } : {}),
            kind: role,
            text: text.length > 16000 ? `${text.slice(0, 16000)}\n…（内容已截短）` : text,
            annotations,
            attachments,
            status: m.streaming ? 'streaming' : 'completed',
            createdAt: toEpochSec(m.created_at),
            provider: String(row.default_provider || 'antigravity'),
          },
        });
      }
      // Include intermediate thinking (reasoning) and tool operations so active/past T3 turns show full progress
      const tItems = visible.filter(entry => entry.turn_item_id !== null);
      for (const ti of tItems) {
        let p = {};
        try {
          p = JSON.parse(ti.payload_json || '{}');
        } catch {}
        const tType = String(ti.type || '');
        const tStatus =
          ti.status === 'running' || ti.status === 'in_progress' || ti.status === 'waiting'
            ? 'inProgress'
            : (ti.status === 'failed' || ti.status === 'error' ? 'failed' : 'completed');
        if (tType === 'subagent') {
          const startedAt = toEpochSec(p.startedAt || p.createdAt || ti.updated_at);
          const completedAt = toEpochSec(p.completedAt || (tStatus !== 'inProgress' ? ti.updated_at : ''));
          const durationSec = startedAt > 0 && completedAt >= startedAt ? completedAt - startedAt : 0;
          const rawChildId = String(p.childThreadId || '').trim();
          const role = String(p.title || p.role || '子代理').trim().slice(0, 120);
          const prompt = String(p.prompt || '').trim();
          const resultText = typeof p.result === 'string'
            ? p.result.trim()
            : (p.result && typeof p.result === 'object' ? JSON.stringify(p.result).slice(0, 1200) : '');
          timeline.push({
            order: order.get(ti.item_key),
            item: {
              id: String(ti.turn_item_id),
              kind: 'subagent',
              title: role,
              text: prompt ? prompt.slice(0, 240) : role,
              detail: [prompt, resultText].filter(Boolean).join('\n\n').slice(0, 2000),
              status: tStatus,
              createdAt: startedAt || toEpochSec(ti.updated_at),
              provider: String(p.driver || p.providerInstanceId || row.default_provider || 'antigravity'),
              subagent: {
                id: String(p.subagentId || ti.turn_item_id),
                childThreadId: rawChildId ? (rawChildId.startsWith('t3:') ? rawChildId : `t3:${rawChildId}`) : '',
                driver: String(p.driver || p.providerInstanceId || row.default_provider || ''),
                role,
                prompt: prompt.slice(0, 2000),
                result: resultText.slice(0, 2000),
                startedAt,
                completedAt,
                durationSec,
              },
            },
          });
        } else if (tType === 'error') {
          const errTitle = String(p.title || '运行失败').trim();
          const errMsg = String(p.failure?.message || p.message || p.error || '').trim();
          const errCode = p.failure?.code ? `错误码: ${p.failure.code}` : '';
          if (!errTitle && !errMsg) continue;
          timeline.push({
            order: order.get(ti.item_key),
            item: {
              id: String(ti.turn_item_id),
              kind: 'error',
              title: errTitle,
              text: errMsg || errTitle,
              detail: errCode,
              status: 'failed',
              createdAt: toEpochSec(p.completedAt || p.startedAt || ti.updated_at),
            },
          });
        } else if (tType === 'reasoning') {
          const rText = String(p.text || p.summary || p.content || '').trim();
          if (!rText) continue;
          timeline.push({
            order: order.get(ti.item_key),
            item: {
              id: String(ti.turn_item_id),
              kind: 'reasoning',
              title: '思考过程',
              text: rText.length > 16000 ? `${rText.slice(0, 16000)}\n…` : rText,
              status: tStatus,
              createdAt: toEpochSec(p.createdAt || ti.updated_at),
            },
          });
        } else {
          // Skip htmlRender dynamic_tool here since listHtmlRenders handles it with interactive card
          if (tType === 'dynamic_tool' && String(ti.payload_json || '').includes('htmlRender')) continue;
          const rawCmd =
            typeof p.command === 'string' && p.command.trim()
              ? p.command.trim()
              : (typeof p.input === 'string' && p.input.trim() ? p.input.trim() : '');
          const toolTitle = String(
            p.title || p.toolName || p.name || (rawCmd ? rawCmd.split(/\r?\n/)[0] : tType),
          ).trim().slice(0, 80);
          const detailParts = [];
          if (rawCmd) detailParts.push(`$ ${rawCmd}`);
          if (p.path || p.filePath) detailParts.push(`文件: ${p.path || p.filePath}`);
          if (p.output && typeof p.output === 'string') detailParts.push(p.output.slice(0, 1200));
          else if (p.text && typeof p.text === 'string') detailParts.push(p.text.slice(0, 1200));
          const detailStr = detailParts.join('\n\n').slice(0, 1500);
          timeline.push({
            order: order.get(ti.item_key),
            item: {
              id: String(ti.turn_item_id),
              kind: 'tool',
              title: toolTitle || tType,
              text: toolTitle || tType,
              detail: detailStr,
              status: tStatus,
              createdAt: toEpochSec(p.createdAt || ti.updated_at),
            },
          });
        }
      }
      const hasRenders = tItems.some(ti => ti.type === 'dynamic_tool' && ti.payload_json?.includes('htmlRender'));
      for (const hr of hasRenders ? listHtmlRenders(rawId) : []) {
        const index = order.get(`t:${hr.id}`);
        if (index === undefined) continue;
        timeline.push({
          order: index,
          item: {
            id: `t3html-${hr.attachmentId}`,
            kind: 'assistant',
            text: `> 📊 **交互式可视化图表**：[${hr.title}](t3-html://${hr.attachmentId})\n>\n> *点击上方标题即可在应用内全屏查看完整交互图表*`,
            status: 'completed',
            provider: String(row.default_provider || 'antigravity'),
          },
        });
      }
      timeline.sort((a, b) => b.order - a.order);
      const items = timeline.map((x) => x.item);
      let model = '';
      let reasoningEffort = '';
      let forkedFrom = null;
      try {
        const tp = JSON.parse(row.payload_json || '{}');
        const ms = tp?.modelSelection;
        if (ms && typeof ms === 'object') {
          model = String(ms.model || '').trim();
          const opts = Array.isArray(ms.options) ? ms.options : [];
          const efOpt = opts.find((o) =>
            ['thought_level', 'reasoning_effort', 'reasoningEffort', 'effort'].includes(String(o?.id || '')),
          );
          if (efOpt?.value) reasoningEffort = String(efOpt.value).trim();
        }
        const ff = tp?.forkedFrom;
        const lin = tp?.lineage;
        const rawParentId = String(
          ff?.threadId || (lin?.relationshipToParent === 'fork' ? lin?.parentThreadId : '') || '',
        ).trim();
        if (rawParentId) {
          forkedFrom = {
            threadId: rawParentId.startsWith('t3:') || rawParentId.startsWith('import:codex:')
              ? rawParentId
              : `t3:${rawParentId}`,
            title: String(row.parent_title || '原对话').slice(0, 150),
            ...(ff?.runId ? { runId: String(ff.runId) } : {}),
          };
        }
      } catch {}
      const activeStarts = getActiveThreadStarts(version);
      const isActive = activeStarts.has(rawId);
      const activeSince = isActive ? (activeStarts.get(rawId) || 0) : 0;
      const activeProviderThreadId = (() => {
        try {
          const tp = JSON.parse(row.payload_json || '{}');
          return String(tp?.activeProviderThreadId || '').trim();
        } catch {
          return '';
        }
      })();
      const contextUsage = before === null ? readExactContextUsage(rawId, activeProviderThreadId) : null;
      const value = {
        id: `t3:${rawId}`,
        title: String(row.title || 'T3 对话').slice(0, 300),
        cwd: String(row.workspace_root || ''),
        provider: String(row.default_provider || 'antigravity'),
        model,
        reasoningEffort,
        ...(forkedFrom ? { forkedFrom } : {}),
        ...(contextUsage ? { contextUsage } : {}),
        ...readTurnStatus(rawId, isActive),
        activeSince: activeSince > 0 ? activeSince : null,
        items,
        prompts: [],
        more,
        before: more
          ? cursors.remember(rawId, { runOrder: oldest.run_order ?? 0, sortKey: oldest.sort_key, itemKey: oldest.item_key })
          : null,
      };
      if (version && before === null) {
        cachedThreads.delete(rawId);
        if (cachedThreads.size >= 40) {
          cachedThreads.delete(cachedThreads.keys().next().value);
        }
        cachedThreads.set(rawId, { version, value });
      }
      return value;
    } catch (err) {
      logReadError('readThread', err);
      return null;
    }
  }

  function projectForDirectory(cwd) {
    if (!ensureDb() || !cwd) return null;
    const pathKey = path =>
      String(path || '')
        .replace(/^\\\\\?\\UNC\\/i, '\\\\')
        .replace(/^\\\\\?\\/, '')
        .replace(/[\\/]+/g, '/')
        .replace(/\/+$/, '')
        .toLowerCase();
    const target = pathKey(cwd);
    projectsStmt ??= db.prepare(`
      SELECT project_id, workspace_root, default_model_selection_json
      FROM projection_projects WHERE deleted_at IS NULL AND archived_at IS NULL
    `);
    const rows = projectsStmt.all().sort((a, b) => String(b.workspace_root || '').length - String(a.workspace_root || '').length);
    const project = rows.find(row => {
      const root = pathKey(row.workspace_root);
      return root && (target === root || target.startsWith(root + '/'));
    });
    if (!project) return null;
    lastSelectionStmt ??= db.prepare(`
      SELECT json_extract(payload_json, '$.modelSelection') AS selection
      FROM orchestration_v2_projection_threads
      WHERE project_id = ? AND deleted_at IS NULL AND archived_at IS NULL
        AND json_type(payload_json, '$.modelSelection') = 'object'
      ORDER BY updated_at DESC LIMIT 1
    `);
    const last = lastSelectionStmt.get(project.project_id);
    let modelSelection = null;
    try {
      modelSelection = JSON.parse(project.default_model_selection_json || last?.selection || 'null');
    } catch {}
    return {
      id: project.project_id,
      modelSelection,
    };
  }

  let cachedMsgCount = 0;
  let cachedMsgChars = 0;
  let cachedStatsAt = 0;
  let cachedStatsVersion = '';
  let cachedStats = null;
  let cachedHourBuckets = new Map();
  let cachedMinuteBuckets = new Map();
  let statsAllMsgsStmt = null;

  function pad2(n) {
    return n < 10 ? `0${n}` : `${n}`;
  }
  function formatLocalKeys(epochSec) {
    const dt = new Date(epochSec * 1000);
    const day = `${dt.getFullYear()}-${pad2(dt.getMonth() + 1)}-${pad2(dt.getDate())}`;
    const hr = dt.getHours();
    const hourKey = `${day} ${pad2(hr)}`;
    const minuteKey = `${hourKey}:${pad2(dt.getMinutes())}`;
    return { day, hr, hourKey, minuteKey };
  }
  function bumpBucket(map, key, isUser) {
    let e = map.get(key);
    if (!e) {
      e = { user: 0, assistant: 0 };
      map.set(key, e);
    }
    if (isUser) e.user += 1;
    else e.assistant += 1;
  }
  function parseMsgEpochSec(raw) {
    if (typeof raw === 'number' && Number.isFinite(raw)) {
      return raw > 100000000000 ? Math.floor(raw / 1000) : Math.floor(raw);
    }
    return toEpochSec(raw);
  }
  function emptyStats() {
    return {
      user: 0,
      assistant: 0,
      total: 0,
      userChars: 0,
      assistantChars: 0,
      totalChars: 0,
      automationMessages: 0,
      automationChars: 0,
      systemMessages: 0,
      systemChars: 0,
      rawUserChars: 0,
      wrapperChars: 0,
      daily: [],
      hourly: new Array(24).fill(0),
      hourlyUser: new Array(24).fill(0),
      latestActivityAt: 0,
    };
  }
  function refreshMessageStats() {
    if (!ensureDb()) return false;
    const version = getDbVersion();
    if (cachedStats && ((version && cachedStatsVersion === version) || Date.now() - cachedStatsAt < 15_000)) return true;
    try {
      // Exclude imported Codex history rows (creationSource='server') to avoid
      // double-counting messages already counted in Codex thread_history_1.sqlite.
      // Keep post-takeover turns created in T3 (web/mobile/provider).
      statsAllMsgsStmt ??= db.prepare(`
        SELECT role, created_at, payload_json
        FROM orchestration_v2_projection_messages
        WHERE role IN ('user','assistant')
          AND (thread_id NOT LIKE 'import:codex:%' OR COALESCE(json_extract(payload_json, '$.creationSource'), '') != 'server')
      `);
      const rows = statsAllMsgsStmt.all();
      const cutoffSec = Math.floor(Date.now() / 1000) - 366 * 86400;
      let user = 0;
      let assistant = 0;
      let userChars = 0;
      let assistantChars = 0;
      let automationMessages = 0;
      let automationChars = 0;
      let systemMessages = 0;
      let systemChars = 0;
      let rawUserChars = 0;
      let wrapperChars = 0;
      const dailyMap = new Map();
      const hourly = new Array(24).fill(0);
      const hourlyUser = new Array(24).fill(0);
      const hourBuckets = new Map();
      const minuteBuckets = new Map();
      let latestActivityAt = 0;

      for (const r of rows) {
        let p = {};
        try { p = JSON.parse(r.payload_json || '{}'); } catch {}
        const rawText = typeof p.text === 'string' ? p.text : '';
        const hasAttachments = Array.isArray(p.attachments) && p.attachments.length > 0;
        const sec = parseMsgEpochSec(r.created_at);

        if (r.role === 'user') {
          const cls = classifyUserMessage(rawText, {
            createdBy: p.createdBy,
            creationSource: p.creationSource,
            notificationKind: p?.notification?.source?.kind,
            hasAttachments,
          });
          rawUserChars += cls.rawChars;
          if (cls.category === 'real_user') {
            user += 1;
            userChars += cls.chars;
            wrapperChars += cls.wrapperChars;
            if (sec > 0) {
              const { day, hr, hourKey, minuteKey } = formatLocalKeys(sec);
              if (sec >= cutoffSec) {
                const dk = `${day}|user`;
                dailyMap.set(dk, (dailyMap.get(dk) || 0) + 1);
              }
              hourly[hr] += 1;
              hourlyUser[hr] += 1;
              bumpBucket(hourBuckets, hourKey, true);
              bumpBucket(minuteBuckets, minuteKey, true);
              if (sec * 1000 > latestActivityAt) latestActivityAt = sec * 1000;
            }
          } else if (cls.category === 'automation') {
            automationMessages += 1;
            automationChars += cls.rawChars;
          } else if (cls.category === 'system') {
            systemMessages += 1;
            systemChars += cls.rawChars;
          } else {
            wrapperChars += cls.rawChars;
          }
        } else {
          const cls = cleanAssistantMessage(rawText, { hasAttachments });
          if (cls.category === 'assistant') {
            assistant += 1;
            assistantChars += cls.chars;
            if (sec > 0) {
              const { day, hr, hourKey, minuteKey } = formatLocalKeys(sec);
              if (sec >= cutoffSec) {
                const dk = `${day}|assistant`;
                dailyMap.set(dk, (dailyMap.get(dk) || 0) + 1);
              }
              hourly[hr] += 1;
              bumpBucket(hourBuckets, hourKey, false);
              bumpBucket(minuteBuckets, minuteKey, false);
              if (sec * 1000 > latestActivityAt) latestActivityAt = sec * 1000;
            }
          } else if (cls.category === 'system') {
            systemMessages += 1;
            systemChars += cls.rawChars;
          }
        }
      }

      const daily = [];
      for (const [k, cnt] of dailyMap.entries()) {
        const sep = k.indexOf('|');
        daily.push({ day: k.slice(0, sep), role: k.slice(sep + 1), cnt });
      }
      cachedMsgCount = user + assistant;
      cachedMsgChars = userChars + assistantChars;
      cachedHourBuckets = hourBuckets;
      cachedMinuteBuckets = minuteBuckets;
      cachedStats = {
        user,
        assistant,
        total: user + assistant,
        userChars,
        assistantChars,
        totalChars: userChars + assistantChars,
        automationMessages,
        automationChars,
        systemMessages,
        systemChars,
        rawUserChars,
        wrapperChars,
        daily,
        hourly,
        hourlyUser,
        latestActivityAt,
      };
      cachedStatsVersion = version;
      cachedStatsAt = Date.now();
      return true;
    } catch {
      return false;
    }
  }
  function countMessages() {
    refreshMessageStats();
    return cachedMsgCount;
  }
  function countMessageChars() {
    refreshMessageStats();
    return cachedMsgChars;
  }
  function getStats() {
    if (!refreshMessageStats()) return emptyStats();
    return cachedStats;
  }

  function close() {
    try { db?.close(); } catch {}
    db = null;
    cachedListVersion = '';
    cachedActiveVersion = '';
    cachedStatsVersion = '';
    cachedStats = null;
    cachedHourBuckets = new Map();
    cachedMinuteBuckets = new Map();
    cachedThreads.clear();
  }

  function listQueuedRuns(prefixedId) {
    const rawId = String(prefixedId || '').replace(/^t3:/, '').trim();
    if (!rawId || !ensureDb()) {
      return { items: [], activeRunId: null, canStart: false, canSteer: false, canCancel: false, canWait: false, isHeld: false };
    }
    try {
      listQueuedRunsStmt ??= db.prepare(`
        SELECT run_id, ordinal, provider, requested_at, payload_json
        FROM orchestration_v2_projection_runs
        WHERE thread_id = ? AND status = 'queued' AND completed_at IS NULL
        ORDER BY COALESCE(json_extract(payload_json, '$.queuePosition'), ordinal) ASC, ordinal ASC
      `);
      activeRunOneStmt ??= db.prepare(`
        SELECT run_id
        FROM orchestration_v2_projection_runs
        WHERE thread_id = ? AND completed_at IS NULL
          AND status IN ('preparing', 'running', 'starting', 'in_progress', 'waiting', 'pending')
        ORDER BY ordinal DESC
        LIMIT 1
      `);
      msgByIdStmt ??= db.prepare(`
        SELECT message_id, created_at, payload_json
        FROM orchestration_v2_projection_messages
        WHERE message_id = ?
        LIMIT 1
      `);
      const queuedRows = listQueuedRunsStmt.all(rawId);
      const activeRow = activeRunOneStmt.get(rawId);
      const activeRunId = activeRow?.run_id ? String(activeRow.run_id) : null;
      const msgStmt = msgByIdStmt;
      const items = [];
      let isHeld = false;
      for (const r of queuedRows) {
        let runPayload = {};
        try { runPayload = JSON.parse(r.payload_json || '{}'); } catch {}
        if (runPayload.queueHeld === true) isHeld = true;
        const userMessageId = String(runPayload.userMessageId || '').trim();
        const msgRow = userMessageId ? msgStmt.get(userMessageId) : null;
        let msgPayload = {};
        try { msgPayload = JSON.parse(msgRow?.payload_json || '{}'); } catch {}
        let text = stripContextHandoff(String(msgPayload?.context?.guest?.text || msgPayload?.text || '')).trim();
        text = text
          .replace(/!\[[^\]]*\]\(t3-context:\/\/[^)]+\)/g, '')
          .replace(/\[User attached one or more files without additional text\.[^\]]*\]/g, '')
          .trim();
        const tsRaw = msgRow?.created_at || r.requested_at;
        const createdAt = typeof tsRaw === 'number'
          ? (tsRaw > 100000000000 ? Math.floor(tsRaw / 1000) : Math.floor(tsRaw))
          : (tsRaw ? Math.floor(Date.parse(tsRaw) / 1000) : 0);
        items.push({
          id: `queue-${r.run_id}`,
          runId: String(r.run_id),
          ...(userMessageId ? { clientId: userMessageId } : {}),
          kind: 'user',
          text: text || '排队消息',
          status: 'queued',
          queueHeld: runPayload.queueHeld === true,
          createdAt: Number.isFinite(createdAt) ? createdAt : 0,
        });
      }
      return {
        items,
        activeRunId,
        canStart: items.length > 0 && !activeRunId,
        canSteer: items.length > 0 && Boolean(activeRunId),
        canCancel: items.length > 0,
        canWait: false,
        isHeld,
      };
    } catch {
      return { items: [], activeRunId: null, canStart: false, canSteer: false, canCancel: false, canWait: false, isHeld: false };
    }
  }

  function getSeries({ granularity = 'hour', before = '', limit = 240 } = {}) {
    const g = granularity === 'minute' ? 'minute' : 'hour';
    const lim = Math.max(1, Math.min(1000, Math.floor(Number(limit) || 240)));
    const beforeKey = String(before || '').trim();
    if (!refreshMessageStats()) return { granularity: g, items: [], hasMore: false, nextBefore: null };
    const source = g === 'minute' ? cachedMinuteBuckets : cachedHourBuckets;
    const keys = [...source.keys()]
      .filter((k) => !beforeKey || k < beforeKey)
      .sort((a, b) => b.localeCompare(a));
    const hasMore = keys.length > lim;
    const sliced = keys.slice(0, lim).reverse();
    const items = sliced.map((k) => {
      const e = source.get(k);
      const user = Number(e?.user) || 0;
      const assistant = Number(e?.assistant) || 0;
      return {
        key: k,
        label: g === 'minute' ? k.slice(11, 16) : k.slice(5, 13),
        user,
        assistant,
        total: user + assistant,
      };
    });
    return {
      granularity: g,
      items,
      hasMore,
      nextBefore: hasMore && items.length > 0 ? items[0].key : null,
    };
  }

  function listRecentUserTexts(limit = 400) {
    if (!ensureDb()) return [];
    try {
      const lim = Math.max(1, Math.min(1000, Math.floor(Number(limit) || 400)));
      const rows = db.prepare(`
        SELECT created_at, payload_json
        FROM orchestration_v2_projection_messages
        WHERE role = 'user'
        ORDER BY created_at DESC
        LIMIT ?
      `).all(lim);
      const out = [];
      for (const r of rows) {
        let p;
        try { p = JSON.parse(r.payload_json || '{}'); } catch { continue; }
        let text = '';
        if (typeof p.text === 'string') text = p.text;
        else if (Array.isArray(p.parts)) {
          text = p.parts
            .filter((x) => x && x.type === 'text' && typeof x.text === 'string')
            .map((x) => x.text)
            .join('\n');
        }
        if (!text.trim()) continue;
        const tsRaw = Number(Date.parse(String(r.created_at || '')));
        out.push({ text: text.slice(0, 2000), ts: Number.isFinite(tsRaw) ? Math.floor(tsRaw / 1000) : 0 });
      }
      return out;
    } catch {
      return [];
    }
  }

  function findThreadByNativeId(nativeId) {
    const clean = String(nativeId || '').trim();
    if (!clean || !ensureDb()) return null;
    try {
      findByNativeIdStmt ??= db.prepare(`
        SELECT t.thread_id, t.title, t.default_provider, p.title AS project_title, p.workspace_root AS workspace_root
        FROM orchestration_v2_projection_provider_threads pt
        JOIN orchestration_v2_projection_threads t ON t.thread_id = pt.thread_id
        LEFT JOIN projection_projects p ON p.project_id = t.project_id
        WHERE pt.provider = 'codex'
          AND json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') = ?
          AND t.deleted_at IS NULL
          AND t.archived_at IS NULL
        ORDER BY CASE WHEN t.thread_id LIKE 'import:codex:%' THEN 0 ELSE 1 END, t.updated_at DESC
        LIMIT 1
      `);
      const row = findByNativeIdStmt.get(clean);
      if (row) {
        const rawId = String(row.thread_id);
        return {
          id: `t3:${rawId}`,
          rawId,
          nativeThreadIds: [clean],
          title: String(row.title || 'T3 对话').slice(0, 300),
          cwd: String(row.workspace_root || ''),
          projectTitle: String(row.project_title || ''),
          defaultProvider: String(row.default_provider || 'codex'),
        };
      }
    } catch {} // Older T3 stores may not have provider thread projections.
    try {
      const importedId = `import:codex:${clean}`;
      const row = threadStmt.get(importedId);
      if (!row || row.deleted_at || row.archived_at) return null;
      return {
        id: `t3:${importedId}`,
        rawId: importedId,
        nativeThreadIds: [clean],
        title: String(row.title || 'T3 对话').slice(0, 300),
        cwd: String(row.workspace_root || ''),
        projectTitle: String(row.project_title || ''),
        defaultProvider: String(row.default_provider || 'codex'),
      };
    } catch {
      return null;
    }
  }

  function getThreadDetails(prefixedId) {
    if (!ensureDb()) return null;
    const rawId = String(prefixedId || '').replace(/^t3:/, '');
    if (!rawId) return null;
    try {
      const row = threadStmt.get(rawId);
      if (!row) return null;
      let tp = {};
      try { tp = JSON.parse(row.payload_json || '{}'); } catch {}
      const activeStarts = getActiveThreadStarts();
      const subagents = [];
      try {
        const subRows = db.prepare(`
          SELECT s.subagent_id, s.child_thread_id, s.provider, s.driver, s.status,
                 s.started_at, s.completed_at, s.updated_at, s.payload_json,
                 (SELECT COUNT(*) FROM orchestration_v2_projection_messages m WHERE m.thread_id = s.child_thread_id) AS msg_cnt,
                 (SELECT COUNT(*) FROM orchestration_v2_projection_turn_items ti WHERE ti.thread_id = s.child_thread_id) AS item_cnt
          FROM orchestration_v2_projection_subagents s
          WHERE s.thread_id = ?
          ORDER BY COALESCE(s.completed_at, s.started_at, s.updated_at) DESC
          LIMIT 60
        `).all(rawId);
        for (const s of subRows) {
          let sp = {};
          try { sp = JSON.parse(s.payload_json || '{}'); } catch {}
          const rawSt = String(s.status || sp.status || '').toLowerCase();
          const st = ['running', 'in_progress', 'starting', 'waiting', 'queued', 'pending'].includes(rawSt)
            ? 'inProgress'
            : (['failed', 'error', 'cancelled', 'interrupted'].includes(rawSt) ? 'failed' : 'completed');
          const startedAt = toEpochSec(s.started_at || sp.startedAt);
          const completedAt = toEpochSec(s.completed_at || sp.completedAt);
          const durationSec = startedAt > 0 && completedAt >= startedAt ? completedAt - startedAt : 0;
          const childRaw = String(s.child_thread_id || sp.childThreadId || '').trim();
          const resultText = typeof sp.result === 'string'
            ? sp.result.trim()
            : (sp.result && typeof sp.result === 'object' ? JSON.stringify(sp.result).slice(0, 1500) : '');
          subagents.push({
            id: String(s.subagent_id || ''),
            title: String(sp.title || '子代理').slice(0, 120),
            driver: String(s.driver || sp.driver || s.provider || ''),
            status: st,
            childThreadId: childRaw ? (childRaw.startsWith('t3:') ? childRaw : `t3:${childRaw}`) : '',
            prompt: String(sp.prompt || '').slice(0, 2000),
            result: resultText.slice(0, 2000),
            startedAt,
            completedAt,
            durationSec,
            messageCount: Number(s.msg_cnt) || 0,
            itemCount: Number(s.item_cnt) || 0,
          });
        }
      } catch {}
      const sideChats = [];
      try {
        const childRows = db.prepare(`
          SELECT thread_id, title, default_provider, updated_at,
                 json_extract(payload_json, '$.lineage.relationshipToParent') AS rel
          FROM orchestration_v2_projection_threads
          WHERE deleted_at IS NULL AND archived_at IS NULL
            AND json_extract(payload_json, '$.lineage.parentThreadId') = ?
            AND COALESCE(json_extract(payload_json, '$.lineage.relationshipToParent'), '') != 'subagent'
          ORDER BY updated_at DESC
          LIMIT 25
        `).all(rawId);
        for (const c of childRows) {
          const cid = String(c.thread_id);
          sideChats.push({
            threadId: cid.startsWith('t3:') ? cid : `t3:${cid}`,
            title: String(c.title || '子会话').slice(0, 150),
            provider: String(c.default_provider || 'antigravity'),
            status: activeStarts.has(cid) ? 'active' : 'idle',
            relationship: String(c.rel || 'fork'),
            updatedAt: toEpochSec(c.updated_at),
          });
        }
      } catch {}
      const ff = tp?.forkedFrom;
      const lin = tp?.lineage;
      const rawParentId = String(
        ff?.threadId || (lin?.relationshipToParent === 'fork' || lin?.relationshipToParent === 'subagent' ? lin?.parentThreadId : '') || '',
      ).trim();
      const parent = rawParentId
        ? {
            threadId: rawParentId.startsWith('t3:') ? rawParentId : `t3:${rawParentId}`,
            title: String(row.parent_title || '父对话').slice(0, 150),
            relationship: String(lin?.relationshipToParent || (ff ? 'fork' : 'parent')),
          }
        : null;
      let totalStats = null;
      try {
        const msgRows = db.prepare(`
          SELECT role, payload_json
          FROM orchestration_v2_projection_messages
          WHERE thread_id = ? AND role IN ('user','assistant')
        `).all(rawId);
        let userMessages = 0;
        let assistantMessages = 0;
        let userChars = 0;
        let assistantChars = 0;
        let automationMessages = 0;
        let automationChars = 0;
        let systemMessages = 0;
        let systemChars = 0;
        let rawUserChars = 0;
        let wrapperChars = 0;
        for (const mr of msgRows) {
          let mp = {};
          try { mp = JSON.parse(mr.payload_json || '{}'); } catch {}
          const rawText = typeof mp.text === 'string' ? mp.text : '';
          const hasAttachments = Array.isArray(mp.attachments) && mp.attachments.length > 0;
          if (mr.role === 'user') {
            const cls = classifyUserMessage(rawText, {
              createdBy: mp.createdBy,
              creationSource: mp.creationSource,
              notificationKind: mp?.notification?.source?.kind,
              hasAttachments,
            });
            rawUserChars += cls.rawChars;
            if (cls.category === 'real_user') {
              userMessages += 1;
              userChars += cls.chars;
              wrapperChars += cls.wrapperChars;
            } else if (cls.category === 'automation') {
              automationMessages += 1;
              automationChars += cls.rawChars;
            } else if (cls.category === 'system') {
              systemMessages += 1;
              systemChars += cls.rawChars;
            } else {
              wrapperChars += cls.rawChars;
            }
          } else {
            const cls = cleanAssistantMessage(rawText, { hasAttachments });
            if (cls.category === 'assistant') {
              assistantMessages += 1;
              assistantChars += cls.chars;
            } else if (cls.category === 'system') {
              systemMessages += 1;
              systemChars += cls.rawChars;
            }
          }
        }
        const itemAgg = db.prepare(`
          SELECT
            SUM(CASE WHEN type IN ('command_execution','dynamic_tool','file_search','mcp_tool','web_search') THEN 1 ELSE 0 END) AS tools,
            SUM(CASE WHEN type IN ('command_execution','dynamic_tool','file_search','mcp_tool','web_search') AND status IN ('running','in_progress','waiting') THEN 1 ELSE 0 END) AS running_tools,
            SUM(CASE WHEN type = 'file_change' THEN 1 ELSE 0 END) AS file_edits,
            SUM(CASE WHEN type = 'subagent' THEN 1 ELSE 0 END) AS sub_items,
            SUM(CASE WHEN type = 'subagent' AND lower(COALESCE(status,'')) IN ('running','in_progress','starting','waiting','queued','pending') THEN 1 ELSE 0 END) AS running_sub_items
          FROM orchestration_v2_projection_turn_items
          WHERE thread_id = ?
        `).get(rawId);
        let subAgg = null;
        try {
          subAgg = db.prepare(`
            SELECT
              COUNT(*) AS total,
              SUM(CASE WHEN lower(COALESCE(status,'')) IN ('running','in_progress','starting','waiting','queued','pending') THEN 1 ELSE 0 END) AS active
            FROM orchestration_v2_projection_subagents
            WHERE thread_id = ?
          `).get(rawId);
        } catch {}
        const subCount = Math.max(Number(subAgg?.total) || 0, Number(itemAgg?.sub_items) || 0);
        const activeSubCount = Math.max(Number(subAgg?.active) || 0, Number(itemAgg?.running_sub_items) || 0);
        totalStats = {
          messages: userMessages + assistantMessages,
          userMessages,
          assistantMessages,
          chars: userChars + assistantChars,
          userChars,
          assistantChars,
          automationMessages,
          automationChars,
          systemMessages,
          systemChars,
          rawUserChars,
          wrapperChars,
          tools: Number(itemAgg?.tools) || 0,
          runningTools: Number(itemAgg?.running_tools) || 0,
          subagents: subCount,
          activeSubagents: activeSubCount,
          fileEdits: Number(itemAgg?.file_edits) || 0,
        };
      } catch {}
      const scheduledTasks = listScheduledTasks(rawId, row.project_id);
      return {
        provider: String(row.default_provider || 'antigravity'),
        runtimeMode: String(tp?.runtimeMode || ''),
        interactionMode: String(tp?.interactionMode || ''),
        branch: String(tp?.branch || ''),
        worktreePath: String(tp?.worktreePath || ''),
        projectTitle: String(row.project_title || ''),
        cwd: String(row.workspace_root || ''),
        pullRequests: Array.isArray(tp?.pullRequests) ? tp.pullRequests : (tp?.linkedPullRequest ? [tp.linkedPullRequest] : []),
        issues: Array.isArray(tp?.issues) ? tp.issues : [],
        lineage: { parent },
        subagents,
        sideChats,
        scheduledTasks,
        ...(totalStats ? { totalStats } : {}),
      };
    } catch (err) {
      logReadError('getThreadDetails', err);
      return null;
    }
  }

  function listScheduledTasks(prefixedId, knownProjectId = null) {
    if (!ensureDb()) return [];
    const rawId = String(prefixedId || '').replace(/^t3:/, '');
    if (!rawId) return [];
    try {
      let projectId = knownProjectId;
      if (projectId == null) {
        const row = threadStmt.get(rawId);
        if (!row) return [];
        projectId = row.project_id || null;
      }
      const cutoffIso = new Date(Date.now() - 7 * 24 * 60 * 60 * 1000).toISOString();
      const rows = db.prepare(`
        SELECT task_id, title, prompt, enabled, schedule_json, project_id, thread_id,
               thread_mode, send_mode, next_run_at, last_run_at, last_run_status,
               last_run_error, last_run_queued, run_count, created_at, updated_at
        FROM scheduled_tasks
        WHERE (thread_id = ? OR (thread_id IS NULL AND project_id = ?))
          AND (enabled = 1 OR (last_run_at IS NOT NULL AND last_run_at >= ?))
        ORDER BY enabled DESC,
                 CASE WHEN thread_id = ? THEN 0 ELSE 1 END,
                 COALESCE(next_run_at, '9999-12-31T23:59:59.999Z') ASC,
                 updated_at DESC
        LIMIT 20
      `).all(rawId, String(projectId || ''), cutoffIso, rawId);
      return rows.map((r) => {
        let rawSched = {};
        try { rawSched = JSON.parse(r.schedule_json || '{}'); } catch {}
        const sched = {
          type: String(rawSched?.type || ''),
          ...(Number.isFinite(Number(rawSched?.everyMs)) && Number(rawSched.everyMs) > 0
            ? { everyMs: Number(rawSched.everyMs) }
            : {}),
          ...(rawSched?.timeOfDay ? { timeOfDay: String(rawSched.timeOfDay) } : {}),
          ...(Array.isArray(rawSched?.weekdays) ? { weekdays: rawSched.weekdays.map(Number).filter(Number.isFinite) } : {}),
          ...(rawSched?.runAt ? { runAt: String(rawSched.runAt) } : {}),
        };
        return {
          id: String(r.task_id || ''),
          title: String(r.title || '').trim().slice(0, 140),
          prompt: String(r.prompt || '').trim().slice(0, 600),
          enabled: Boolean(r.enabled),
          scope: r.thread_id ? 'thread' : 'project',
          threadId: r.thread_id ? (String(r.thread_id).startsWith('t3:') ? String(r.thread_id) : `t3:${r.thread_id}`) : '',
          scheduleType: sched.type,
          schedule: sched,
          threadMode: String(r.thread_mode || ''),
          sendMode: String(r.send_mode || ''),
          nextRunAt: toEpochSec(r.next_run_at) || null,
          lastRunAt: toEpochSec(r.last_run_at) || null,
          lastRunStatus: String(r.last_run_status || ''),
          lastRunError: r.last_run_error ? String(r.last_run_error).slice(0, 300) : '',
          lastRunQueued: Boolean(r.last_run_queued),
          runCount: Number(r.run_count) || 0,
        };
      });
    } catch {
      // Older T3 databases may not have scheduled_tasks yet.
      return [];
    }
  }

  return { listThreads, findThreadByNativeId, readThread, getThreadDetails, listScheduledTasks, listQueuedRuns, projectForDirectory, getHtmlAttachmentPath, getDbVersion, countMessages, countMessageChars, getStats, getSeries, listRecentUserTexts, close, isLastListOk: () => lastListOk };
}
