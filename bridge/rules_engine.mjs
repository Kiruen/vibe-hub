import {
  appendFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { randomUUID } from 'node:crypto';
import { basename, dirname, join, resolve } from 'node:path';
import { execFile, spawn } from 'node:child_process';
import { validateUploads } from './delivery.mjs';
import { ACTION_MAP, getCatalogMeta, TRIGGER_MAP } from './rules_catalog.mjs';
import {
  callJarvisLlm,
  compileSafeRegex,
  interpolateTemplate,
  isInTimeWindow,
  matchesCron,
  parseJsonObject,
  readJarvisModelConfig,
  resolveQuotaPreset,
  sendCapclipNotify,
} from './rules_integrations.mjs';

const RULES_FILE = 'automation-rules.json';
const CONFIG_FILE = 'automation-rules-config.json';
const LOGS_FILE = 'automation-rule-logs.jsonl';
const MAX_CHAIN_DEPTH = 3;
const MAX_RULES = 200;
const MAX_LOGS_RETURN = 200;
const MAX_LOGS_BYTES = 2 * 1024 * 1024;
const MAX_EVENT_CACHE = 500;
const ATTACHMENT_ACTION_TYPES = new Set([
  'chat.send',
  'chat.send_draft',
  'chat.new_thread',
  'chat.queue_add',
]);

const DEFAULT_QUOTA_SOURCE = {
  mode: 'auto',
  url: '',
  apiKey: '',
  authHeader: 'Authorization',
  authPrefix: 'Bearer ',
  useCodexAuth: true,
};

const DEFAULT_CONFIG = {
  paused: false,
  capclipWsUrl: '',
  capclipGroupId: '',
  capclipClientId: 'vibe-hub-bridge',
  capclipUserId: '',
  llmBase: '',
  llmModel: '',
  llmApiKey: '',
  quotaSources: {
    codex: { ...DEFAULT_QUOTA_SOURCE },
    antigravity: { ...DEFAULT_QUOTA_SOURCE },
  },
  pollIntervalMs: 10_000,
  quotaPollIntervalMs: 60_000,
};

function sanitizeFileName(name, fallback = 'file.bin') {
  const clean = basename(String(name || fallback)).replace(/[<>:"/\\|?*\x00-\x1f]/g, '_').trim();
  return (clean || fallback).slice(0, 120);
}

function normalizeRuleTrigger(raw) {
  if (!raw || typeof raw !== 'object') {
    throw new Error('缺少触发条件 trigger');
  }
  const type = String(raw.type || '').trim();
  if (!TRIGGER_MAP.has(type)) {
    throw new Error(`不支持的触发条件类型: ${type}`);
  }
  const cfg = raw.config && typeof raw.config === 'object' ? { ...raw.config } : {};
  return { type, config: cfg };
}

function normalizeAction(raw) {
  if (!raw || typeof raw !== 'object') {
    throw new Error('动作格式无效');
  }
  const type = String(raw.type || '').trim();
  if (!ACTION_MAP.has(type)) {
    throw new Error(`不支持的动作类型: ${type}`);
  }
  return {
    id: raw.id ? String(raw.id) : `act-${randomUUID().slice(0, 8)}`,
    type,
    config: raw.config && typeof raw.config === 'object' ? { ...raw.config } : {},
    continueOnError: raw.continueOnError === true,
  };
}

function safePublicQuotaSources(qs) {
  const src = qs && typeof qs === 'object' ? qs : {};
  const out = {};
  for (const harness of new Set(['codex', 'antigravity', ...Object.keys(src)])) {
    const item = src[harness] && typeof src[harness] === 'object' ? src[harness] : {};
    const key = typeof item.apiKey === 'string' ? item.apiKey : '';
    out[harness] = {
      ...DEFAULT_QUOTA_SOURCE,
      ...item,
      apiKey: key ? '***' : '',
      hasApiKey: Boolean(key),
    };
  }
  return out;
}

function safePublicConfig(cfg) {
  return {
    ...cfg,
    llmApiKey: cfg.llmApiKey ? '***' : '',
    hasLlmApiKey: Boolean(cfg.llmApiKey),
    quotaSources: safePublicQuotaSources(cfg.quotaSources),
  };
}

export function createRulesEngine({
  codexHome,
  hostId = 'local',
  hostName = 'local',
  eventBus = null,
  chatgpt = null,
  antigravity = null,
  jarvisJournal = null,
  backupMgr = null,
  autoCompactGuard = null,
  getThreadInfo = () => null,
  sendMessage = async () => { throw new Error('sendMessage 未接线'); },
  startNewThread = async () => { throw new Error('startNewThread 未接线'); },
  queueAdd = async () => { throw new Error('queueAdd 未接线'); },
  queueStart = async () => { throw new Error('queueStart 未接线'); },
  interruptThread = async () => { throw new Error('interruptThread 未接线'); },
  branchThread = async () => { throw new Error('branchThread 未接线'); },
  releaseWriter = async () => { throw new Error('releaseWriter 未接线'); },
  setThreadProvider = () => {},
  onRulesChanged = () => {},
  fetchImpl = fetch,
  capclipSender = sendCapclipNotify,
  llmCaller = callJarvisLlm,
  nowFn = () => Date.now(),
  enableSystemCommands = true,
} = {}) {
  const rulesPath = join(codexHome, RULES_FILE);
  const configPath = join(codexHome, CONFIG_FILE);
  const logsPath = join(codexHome, LOGS_FILE);
  const attachmentsRoot = join(codexHome, 'rule-attachments');
  const outputsRoot = join(codexHome, 'rule-outputs');

  let config = loadConfig();
  let rules = loadRules();
  let lastQuota = null;
  let lastQuotaAt = 0;
  let ticking = false;

  // Per-rule runtime tracking (ephemeral unless persisted inside rule.runtime)
  const lastEventCache = new Map(); // threadId -> { text, ts, itemCount, status, error, type }
  const executingRuleIds = new Set(); // prevent concurrent TOCTOU double-fire for same rule

  function loadConfig() {
    try {
    if (!existsSync(configPath)) {
        return {
          ...DEFAULT_CONFIG,
          quotaSources: {
            codex: { ...DEFAULT_QUOTA_SOURCE },
            antigravity: { ...DEFAULT_QUOTA_SOURCE },
          },
        };
      }
      const parsed = JSON.parse(readFileSync(configPath, 'utf8'));
      const rawQs = parsed?.quotaSources && typeof parsed.quotaSources === 'object' ? parsed.quotaSources : {};
      const mergedQs = {
        codex: { ...DEFAULT_QUOTA_SOURCE, ...(rawQs.codex || {}) },
        antigravity: { ...DEFAULT_QUOTA_SOURCE, ...(rawQs.antigravity || {}) },
      };
      for (const [k, v] of Object.entries(rawQs)) {
        if (k !== 'codex' && k !== 'antigravity' && v && typeof v === 'object') {
          mergedQs[k] = { ...DEFAULT_QUOTA_SOURCE, ...v };
        }
      }
      return {
        ...DEFAULT_CONFIG,
        ...(parsed && typeof parsed === 'object' ? parsed : {}),
        quotaSources: mergedQs,
      };
    } catch {
      return { ...DEFAULT_CONFIG };
    }
  }

  function saveConfigFile() {
    try {
      mkdirSync(dirname(configPath), { recursive: true });
      writeFileSync(configPath, JSON.stringify(config, null, 2), 'utf8');
    } catch {}
  }

  function loadRules() {
    try {
      if (!existsSync(rulesPath)) return [];
      const parsed = JSON.parse(readFileSync(rulesPath, 'utf8'));
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  function saveRulesFile() {
    try {
      mkdirSync(dirname(rulesPath), { recursive: true });
      writeFileSync(rulesPath, JSON.stringify(rules, null, 2), 'utf8');
    } catch {}
  }

  function notifyChanged(reason = 'update', ruleId = null) {
    try {
      onRulesChanged({ reason, ruleId, count: rules.length, ts: nowFn() });
    } catch {}
  }

  function appendLog(entry) {
    const record = {
      id: `rlog-${randomUUID().slice(0, 8)}`,
      ts: nowFn(),
      isoTime: new Date(nowFn()).toISOString(),
      hostId,
      hostName,
      ...entry,
    };
    try {
      mkdirSync(dirname(logsPath), { recursive: true });
      try {
        if (existsSync(logsPath) && statSync(logsPath).size >= MAX_LOGS_BYTES) {
          renameSync(logsPath, `${logsPath}.1`);
        }
      } catch {}
      appendFileSync(logsPath, `${JSON.stringify(record)}\n`, 'utf8');
    } catch {}
    return record;
  }

  function listLogs({ ruleId = '', limit = 50 } = {}) {
    if (!existsSync(logsPath)) return [];
    const max = Math.max(1, Math.min(MAX_LOGS_RETURN, Number(limit) || 50));
    try {
      const lines = readFileSync(logsPath, 'utf8').trim().split(/\r?\n/).filter(Boolean);
      const out = [];
      for (let i = lines.length - 1; i >= 0 && out.length < max; i--) {
        try {
          const item = JSON.parse(lines[i]);
          if (ruleId && item.ruleId !== ruleId) continue;
          out.push(item);
        } catch {}
      }
      return out;
    } catch {
      return [];
    }
  }

  function clearLogs() {
    try {
      if (existsSync(logsPath)) rmSync(logsPath, { force: true });
    } catch {}
    return { ok: true };
  }

  function saveRuleAttachments(ruleId, uploads = []) {
    if (!Array.isArray(uploads) || !uploads.length) return [];
    validateUploads(uploads);
    const dir = join(attachmentsRoot, ruleId);
    mkdirSync(dir, { recursive: true });
    const saved = [];
    for (let i = 0; i < uploads.length; i++) {
      const f = uploads[i];
      const safeName = sanitizeFileName(f.name || `attachment-${i + 1}`);
      const storedName = `${i + 1}-${randomUUID().slice(0, 6)}-${safeName}`;
      const fullPath = join(dir, storedName);
      const buf = Buffer.from(f.dataBase64, 'base64');
      writeFileSync(fullPath, buf);
      saved.push({
        name: safeName,
        mime: String(f.mime || 'application/octet-stream'),
        kind: f.kind === 'image' ? 'image' : 'file',
        size: buf.length,
        storedName,
      });
    }
    return saved;
  }

  function readRuleAttachmentsAsUploads(rule) {
    const list = Array.isArray(rule?.attachments) ? rule.attachments : [];
    const dir = join(attachmentsRoot, rule.id);
    const out = [];
    for (const att of list) {
      if (!att?.storedName) continue;
      const fullPath = resolve(dir, basename(att.storedName));
      if (!fullPath.startsWith(resolve(dir)) || !existsSync(fullPath)) continue;
      try {
        const buf = readFileSync(fullPath);
        out.push({
          name: att.name || att.storedName,
          mime: att.mime || 'application/octet-stream',
          kind: att.kind === 'image' ? 'image' : 'file',
          dataBase64: buf.toString('base64'),
        });
      } catch {}
    }
    return out;
  }

  function deleteRuleAttachmentsDir(ruleId) {
    const dir = resolve(attachmentsRoot, basename(String(ruleId || '')));
    if (!dir.startsWith(resolve(attachmentsRoot))) return;
    try {
      if (existsSync(dir)) rmSync(dir, { recursive: true, force: true });
    } catch {}
  }

  function publicRule(rule) {
    const { runtime, ...rest } = rule;
    return {
      ...rest,
      runtime: runtime ? { ...runtime } : {},
      attachmentCount: Array.isArray(rule.attachments) ? rule.attachments.length : 0,
    };
  }

  function getConfig() {
    const jarvis = readJarvisModelConfig(codexHome);
    return {
      ...safePublicConfig(config),
      jarvisConfigured: Boolean(jarvis),
      jarvisBase: jarvis?.base || '',
      jarvisModel: jarvis?.model || '',
    };
  }

  function saveConfig(patch = {}) {
    if (typeof patch.paused === 'boolean') config.paused = patch.paused;
    if (typeof patch.capclipWsUrl === 'string') config.capclipWsUrl = patch.capclipWsUrl.trim();
    if (typeof patch.capclipGroupId === 'string') config.capclipGroupId = patch.capclipGroupId.trim();
    if (typeof patch.capclipClientId === 'string') config.capclipClientId = patch.capclipClientId.trim() || 'vibe-hub-bridge';
    if (typeof patch.capclipUserId === 'string') config.capclipUserId = patch.capclipUserId.trim();
    if (typeof patch.llmBase === 'string') config.llmBase = patch.llmBase.trim();
    if (typeof patch.llmModel === 'string') config.llmModel = patch.llmModel.trim();
    if (typeof patch.llmApiKey === 'string' && patch.llmApiKey !== '***') {
      config.llmApiKey = patch.llmApiKey.trim();
    }
    let timerRestartNeeded = false;
    if (Number.isFinite(Number(patch.pollIntervalMs))) {
      const nextInterval = Math.max(1000, Math.min(300_000, Math.floor(Number(patch.pollIntervalMs))));
      if (nextInterval !== config.pollIntervalMs) {
        config.pollIntervalMs = nextInterval;
        timerRestartNeeded = true;
      }
    }
    if (Number.isFinite(Number(patch.quotaPollIntervalMs))) {
      config.quotaPollIntervalMs = Math.max(10_000, Math.min(3_600_000, Math.floor(Number(patch.quotaPollIntervalMs))));
    }
    if (patch.quotaSources && typeof patch.quotaSources === 'object') {
      const nextQs = config.quotaSources && typeof config.quotaSources === 'object'
        ? { ...config.quotaSources }
        : {
            codex: { ...DEFAULT_QUOTA_SOURCE },
            antigravity: { ...DEFAULT_QUOTA_SOURCE },
          };
      for (const [harness, raw] of Object.entries(patch.quotaSources)) {
        if (!raw || typeof raw !== 'object') continue;
        const prev = nextQs[harness] && typeof nextQs[harness] === 'object'
          ? { ...DEFAULT_QUOTA_SOURCE, ...nextQs[harness] }
          : { ...DEFAULT_QUOTA_SOURCE };
        const merged = { ...prev };
        for (const [k, v] of Object.entries(raw)) {
          if (k === 'hasApiKey') continue;
          if (k === 'apiKey') {
            if (typeof v === 'string' && v !== '***') merged.apiKey = v.trim();
          } else if (k === 'authPrefix' && typeof v === 'string') {
            merged[k] = v;
          } else if (typeof v === 'string') {
            merged[k] = v.trim();
          } else if (typeof v === 'boolean' || typeof v === 'number') {
            merged[k] = v;
          }
        }
        nextQs[harness] = merged;
      }
      config.quotaSources = nextQs;
    }
    saveConfigFile();
    if (timerRestartNeeded && timer) {
      stop();
      start();
    }
    notifyChanged('config');
    return getConfig();
  }

  function getMeta() {
    const jarvis = readJarvisModelConfig(codexHome);
    return {
      hostId,
      hostName,
      ...getCatalogMeta(),
      config: getConfig(),
      llmAvailable: Boolean((config.llmBase && config.llmModel) || jarvis),
      capclipConfigured: Boolean(config.capclipWsUrl && config.capclipGroupId),
      ruleCount: rules.length,
      enabledCount: rules.filter((r) => r.enabled).length,
    };
  }

  function listRules({ scope = '', threadId = '', enabledOnly = false } = {}) {
    let out = rules;
    if (scope === 'global' || scope === 'thread') {
      out = out.filter((r) => r.scope === scope);
    }
    if (threadId) {
      out = out.filter((r) => r.threadId === threadId);
    }
    if (enabledOnly) {
      out = out.filter((r) => r.enabled);
    }
    return out.map(publicRule);
  }

  function getRule(id) {
    const r = rules.find((x) => x.id === id);
    return r ? publicRule(r) : null;
  }

  function createRule(input = {}) {
    if (rules.length >= MAX_RULES) {
      throw new Error(`规则数量已达上限（${MAX_RULES}）`);
    }
    const now = nowFn();
    const id = `rule-${randomUUID().slice(0, 8)}`;
    const scope = input.scope === 'thread' ? 'thread' : 'global';
    const threadId = String(input.threadId || '').trim();
    if (scope === 'thread' && !threadId) {
      throw new Error('对话级规则必须指定 threadId');
    }
    const trigger = normalizeRuleTrigger(input.trigger);
    const extraTriggers = Array.isArray(input.conditions)
      ? input.conditions.map(normalizeRuleTrigger)
      : [];
    const actionsRaw = Array.isArray(input.actions) && input.actions.length ? input.actions : null;
    if (!actionsRaw) {
      throw new Error('至少需要配置一个执行动作 actions');
    }
    const actions = actionsRaw.map(normalizeAction);

    // Handle time.delay relative to creation time immediately
    if (trigger.type === 'time.delay') {
      const secs = Math.max(1, Number(trigger.config.delaySeconds || 60));
      trigger.config.delaySeconds = secs;
      if (!trigger.config.targetAtMs) {
        trigger.config.targetAtMs = now + secs * 1000;
      }
    }

    const attachments = Array.isArray(input.attachments) && input.attachments.length
      ? saveRuleAttachments(id, input.attachments)
      : [];

    const rule = {
      id,
      name: String(input.name || '未命名规则').trim().slice(0, 80) || '未命名规则',
      description: String(input.description || '').trim().slice(0, 300),
      scope,
      threadId,
      cwd: String(input.cwd || '').trim(),
      enabled: input.enabled !== false,
      oneShot: input.oneShot === true,
      dryRun: input.dryRun === true,
      origin: String(input.origin || 'desktop'),
      conditionMode: input.conditionMode === 'any' ? 'any' : 'all',
      trigger,
      conditions: extraTriggers,
      actions,
      draftText: typeof input.draftText === 'string' ? input.draftText : '',
      attachments,
      cooldownSeconds: Math.max(0, Math.floor(Number(input.cooldownSeconds || 0))),
      maxRuns: Math.max(0, Math.floor(Number(input.maxRuns || 0))),
      expiresAtMs: input.expiresAtMs ? Number(input.expiresAtMs) : null,
      quietHours: input.quietHours && input.quietHours.enabled
        ? { enabled: true, start: String(input.quietHours.start || '23:00'), end: String(input.quietHours.end || '07:00') }
        : { enabled: false, start: '23:00', end: '07:00' },
      createdAtMs: now,
      updatedAtMs: now,
      lastTriggeredAtMs: null,
      lastStatus: 'idle',
      lastError: '',
      runCount: 0,
      runtime: {
        createdAtMs: now,
        quotaLimitedSeen: false,
        lastCronMinute: '',
        lastIntervalAtMs: now,
        idleFired: false,
        queueSawItems: false,
        lastResetPrimaryMs: null,
        lastResetSecondaryMs: null,
      },
    };

    rules.unshift(rule);
    saveRulesFile();
    eventBus?.emit?.('rule.created', { ruleId: rule.id, ruleName: rule.name, scope: rule.scope, threadId: rule.threadId });
    notifyChanged('create', rule.id);
    return publicRule(rule);
  }

  function updateRule(id, patch = {}) {
    const idx = rules.findIndex((x) => x.id === id);
    if (idx < 0) throw new Error('规则不存在');
    const prev = rules[idx];
    const now = nowFn();
    const next = { ...prev };

    if (typeof patch.name === 'string') next.name = patch.name.trim().slice(0, 80) || prev.name;
    if (typeof patch.description === 'string') next.description = patch.description.trim().slice(0, 300);
    if (typeof patch.enabled === 'boolean') next.enabled = patch.enabled;
    if (typeof patch.oneShot === 'boolean') next.oneShot = patch.oneShot;
    if (typeof patch.dryRun === 'boolean') next.dryRun = patch.dryRun;
    if (typeof patch.draftText === 'string') next.draftText = patch.draftText;
    if (typeof patch.cwd === 'string') next.cwd = patch.cwd.trim();
    if (patch.conditionMode === 'any' || patch.conditionMode === 'all') next.conditionMode = patch.conditionMode;
    if (patch.trigger) {
      next.trigger = normalizeRuleTrigger(patch.trigger);
      if (next.trigger.type === 'time.delay' && !next.trigger.config.targetAtMs) {
        const secs = Math.max(1, Number(next.trigger.config.delaySeconds || 60));
        next.trigger.config.targetAtMs = now + secs * 1000;
      }
    }
    if (Array.isArray(patch.conditions)) next.conditions = patch.conditions.map(normalizeRuleTrigger);
    if (Array.isArray(patch.actions) && patch.actions.length) next.actions = patch.actions.map(normalizeAction);
    if (patch.cooldownSeconds !== undefined) next.cooldownSeconds = Math.max(0, Math.floor(Number(patch.cooldownSeconds || 0)));
    if (patch.maxRuns !== undefined) next.maxRuns = Math.max(0, Math.floor(Number(patch.maxRuns || 0)));
    if (patch.expiresAtMs !== undefined) next.expiresAtMs = patch.expiresAtMs ? Number(patch.expiresAtMs) : null;
    if (patch.quietHours && typeof patch.quietHours === 'object') {
      next.quietHours = {
        enabled: patch.quietHours.enabled === true,
        start: String(patch.quietHours.start || '23:00'),
        end: String(patch.quietHours.end || '07:00'),
      };
    }
    if (Array.isArray(patch.attachments)) {
      if (patch.attachments.length) validateUploads(patch.attachments);
      const nextAttachments = patch.attachments.length ? saveRuleAttachments(id, patch.attachments) : [];
      // Remove stale files only after new uploads are validated & written
      const oldDir = resolve(attachmentsRoot, basename(String(id || '')));
      if (oldDir.startsWith(resolve(attachmentsRoot)) && existsSync(oldDir)) {
        const keep = new Set(nextAttachments.map((a) => a.storedName));
        try {
          for (const f of readdirSync(oldDir)) {
            if (!keep.has(f)) rmSync(join(oldDir, f), { force: true });
          }
        } catch {}
      }
      next.attachments = nextAttachments;
    }
    next.updatedAtMs = now;
    rules[idx] = next;
    saveRulesFile();
    notifyChanged('update', id);
    return publicRule(next);
  }

  function deleteRule(id) {
    const idx = rules.findIndex((x) => x.id === id);
    if (idx < 0) return { deleted: 0, id };
    rules.splice(idx, 1);
    deleteRuleAttachmentsDir(id);
    saveRulesFile();
    notifyChanged('delete', id);
    return { deleted: 1, id };
  }

  function toggleRule(id, enabled) {
    return updateRule(id, { enabled: Boolean(enabled) });
  }

  function cloneRule(id) {
    const prev = rules.find((x) => x.id === id);
    if (!prev) throw new Error('规则不存在');
    const triggerCopy = prev.trigger ? { ...prev.trigger, config: { ...(prev.trigger.config || {}) } } : prev.trigger;
    if (triggerCopy?.type === 'time.delay') {
      delete triggerCopy.config.targetAtMs;
    }
    const copy = createRule({
      ...prev,
      trigger: triggerCopy,
      name: `${prev.name} (副本)`,
      enabled: false,
      attachments: [],
    });
    return copy;
  }

  function effectiveLlmOverride() {
    if (config.llmBase && config.llmModel) {
      return { base: config.llmBase, model: config.llmModel, apiKey: config.llmApiKey };
    }
    return null;
  }

  function buildTemplateContext(rule, event = {}, extras = {}) {
    const now = nowFn();
    const info = rule.threadId ? getThreadInfo(rule.threadId) : null;
    const quota = lastQuota?.codex || {};
    const primaryResetMs = typeof quota.primaryResetAt === 'number'
      ? (quota.primaryResetAt < 1e12 ? quota.primaryResetAt * 1000 : quota.primaryResetAt)
      : null;
    const secondaryResetMs = typeof quota.secondaryResetAt === 'number'
      ? (quota.secondaryResetAt < 1e12 ? quota.secondaryResetAt * 1000 : quota.secondaryResetAt)
      : null;
    const text = String(event.text || event.summary || event.error || '');
    return {
      now: { ms: now, iso: new Date(now).toISOString() },
      host: { id: hostId, name: hostName },
      rule: { id: rule.id, name: rule.name, scope: rule.scope, runCount: rule.runCount },
      thread: {
        id: event.threadId || rule.threadId || '',
        title: event.threadTitle || info?.title || '',
        cwd: event.cwd || rule.cwd || info?.cwd || '',
        provider: event.provider || info?.provider || '',
      },
      event: {
        type: event.type || 'manual',
        text,
        summary: String(event.summary || text).slice(0, 600),
        error: String(event.error || ''),
        source: String(event.source || ''),
        durationSeconds: event.durationSeconds ?? '',
      },
      quota: {
        allowed: quota.allowed,
        limitReached: quota.limitReached,
        primaryUsedPct: quota.primaryUsedPct ?? '',
        secondaryUsedPct: quota.secondaryUsedPct ?? '',
        primaryResetIso: primaryResetMs ? new Date(primaryResetMs).toISOString() : '',
        secondaryResetIso: secondaryResetMs ? new Date(secondaryResetMs).toISOString() : '',
      },
      match: extras.match || {},
      llm: extras.llm || {},
      extracted: extras.extracted || {},
    };
  }

  async function evaluateSingleCondition(rule, cond, { event = null, now = nowFn(), quota = null, mode = 'poll' }) {
    const type = cond.type;
    const cfg = cond.config || {};
    const def = TRIGGER_MAP.get(type);
    if (!def) return { matched: false };

    const rt = rule.runtime || (rule.runtime = {});
    const isThreadScoped = rule.scope === 'thread' && Boolean(rule.threadId);
    const info = rule.threadId ? getThreadInfo(rule.threadId) : null;

    if (event && isThreadScoped && event.threadId && event.threadId !== rule.threadId) {
      return { matched: false };
    }

    // --- Event-mode triggers ---
    if (mode === 'event') {
      if (!event) return { matched: false };
      if (def.mode !== 'event') return { matched: false };
      if (def.eventTypes && !def.eventTypes.includes('*') && !def.eventTypes.includes(event.type)) {
        return { matched: false };
      }

      const text = String(event.text || event.summary || event.error || '');

      switch (type) {
        case 'reply.regex':
        case 'user.message_regex': {
          const rx = compileSafeRegex(cfg.pattern, cfg.flags || 'i');
          if (!rx) return { matched: false };
          const m = text.match(rx);
          const hit = Boolean(m);
          const matched = cfg.negate ? !hit : hit;
          if (!matched) return { matched: false };
          const matchObj = {};
          if (m) {
            m.forEach((v, i) => { matchObj[String(i)] = v ?? ''; });
            if (m.groups) Object.assign(matchObj, m.groups);
          }
          return { matched: true, extras: { match: matchObj } };
        }
        case 'reply.contains': {
          const kws = Array.isArray(cfg.keywords)
            ? cfg.keywords.map((s) => String(s).trim()).filter(Boolean)
            : String(cfg.keywords || '').split(/[,，\n]/).map((s) => s.trim()).filter(Boolean);
          if (!kws.length) return { matched: false };
          const hay = cfg.caseSensitive ? text : text.toLowerCase();
          const check = (kw) => hay.includes(cfg.caseSensitive ? kw : kw.toLowerCase());
          const hit = cfg.matchMode === 'all' ? kws.every(check) : kws.some(check);
          return { matched: cfg.negate ? !hit : hit };
        }
        case 'reply.length_over': {
          const threshold = Number(cfg.chars || 0);
          const op = cfg.operator || '>=';
          const ok = op === '<=' ? text.length <= threshold : op === '>' ? text.length > threshold : op === '<' ? text.length < threshold : text.length >= threshold;
          return { matched: ok, extras: { match: { length: text.length } } };
        }
        case 'reply.code_block': {
          const lang = String(cfg.language || '').trim();
          const rx = lang
            ? compileSafeRegex(`\`\`\`${lang.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\b`, 'i')
            : /```/;
          return { matched: rx ? rx.test(text) : false };
        }
        case 'reply.mentions_error': {
          const rx = compileSafeRegex(cfg.pattern || '(报错|错误|失败|异常|回滚|Exception|Traceback|ERROR|FAILED)', 'i');
          const m = rx ? text.match(rx) : null;
          return m ? { matched: true, extras: { match: { 0: m[0] } } } : { matched: false };
        }
        case 'reply.asks_confirmation': {
          const rx = compileSafeRegex(cfg.pattern || '(是否继续|请确认|要不要|确认执行|confirm|proceed\\?|should I)', 'i');
          const m = rx ? text.match(rx) : null;
          return m ? { matched: true, extras: { match: { 0: m[0] } } } : { matched: false };
        }
        case 'context.token_threshold': {
          const thresholdTokens = Number(cfg.thresholdTokens ?? 120000);
          const thresholdPercent = Number(cfg.thresholdPercent ?? 0);
          const used = Number(event.contextUsed ?? event.used ?? event.contextUsage?.used ?? 0);
          const percent = Number(event.contextPercent ?? event.percent ?? event.contextUsage?.percent ?? 0);
          const hitTokens = thresholdTokens > 0 && used >= thresholdTokens;
          const hitPercent = thresholdPercent > 0 && percent >= thresholdPercent;
          if (!hitTokens && !hitPercent) return { matched: false };
          return {
            matched: true,
            reason: `上下文 ${used} tokens (${percent}%) 达到阈值`,
            meta: { used, percent, thresholdTokens, thresholdPercent },
          };
        }
        case 'turn.completed': {
          const minSec = Number(cfg.minDurationSeconds || 0);
          if (minSec > 0 && Number(event.durationSeconds || 0) < minSec) return { matched: false };
          if (cfg.onlyProvider && event.provider && event.provider !== cfg.onlyProvider) return { matched: false };
          return { matched: true };
        }
        case 'turn.failed': {
          if (cfg.errorPattern) {
            const rx = compileSafeRegex(cfg.errorPattern, 'i');
            if (rx && !rx.test(`${event.error || ''} ${text}`)) return { matched: false };
          }
          return { matched: true };
        }
        case 'turn.count_reached': {
          const count = Number(info?.turnCount ?? event.turnCount ?? 0);
          return { matched: count >= Number(cfg.count || 1) };
        }
        case 'thread.created': {
          if (cfg.projectPattern) {
            const rx = compileSafeRegex(cfg.projectPattern, 'i');
            if (rx && !rx.test(`${event.cwd || ''} ${event.projectName || ''}`)) return { matched: false };
          }
          return { matched: true };
        }
        case 'prompt.waiting': {
          return { matched: true };
        }
        case 'file.changed': {
          if (cfg.pathPattern) {
            const rx = compileSafeRegex(cfg.pathPattern, 'i');
            const paths = Array.isArray(event.files) ? event.files.join('\n') : String(event.filePath || event.summary || '');
            if (rx && !rx.test(paths)) return { matched: false };
          }
          return { matched: true };
        }
        case 'event.bus_match': {
          if (cfg.eventType && cfg.eventType !== '*' && event.type !== cfg.eventType) return { matched: false };
          if (cfg.pattern) {
            const rx = compileSafeRegex(cfg.pattern, 'i');
            if (rx && !rx.test(JSON.stringify(event))) return { matched: false };
          }
          return { matched: true };
        }
        case 'llm.judge_reply':
        case 'llm.judge_context':
        case 'llm.classify_intent':
        case 'llm.score_threshold': {
          const contextSnippet = type === 'llm.judge_context' && Array.isArray(event.recentContext)
            ? event.recentContext.slice(-(Number(cfg.maxContextTurns) || 4))
                .map((m) => `[${m.role}] ${m.text}`).join('\n---\n')
            : text;
          if (!contextSnippet.trim()) return { matched: false };
          let llmPrompt = '';
          if (type === 'llm.classify_intent') {
            const cats = Array.isArray(cfg.categories) && cfg.categories.length
              ? cfg.categories
              : ['done', 'blocked', 'needs_review', 'error'];
            llmPrompt = `Classify the assistant reply into ONE of [${cats.join(', ')}]. Return strict JSON {"category":"...","confidence":0.0,"reason":"..."}.\n\nContent:\n${contextSnippet.slice(0, 6000)}`;
          } else if (type === 'llm.score_threshold') {
            llmPrompt = `Score the following content from 0 to 10 according to criteria: "${cfg.criteria || 'quality'}". Return strict JSON {"score":0,"reason":"..."}.\n\nContent:\n${contextSnippet.slice(0, 6000)}`;
          } else {
            llmPrompt = `Evaluate whether the content satisfies this condition: "${cfg.prompt || ''}". Return strict JSON {"matched":true|false,"confidence":0.0,"reason":"..."}.\n\nContent:\n${contextSnippet.slice(0, 6000)}`;
          }
          const resp = await llmCaller({
            codexHome,
            overrideConfig: effectiveLlmOverride(),
            prompt: llmPrompt,
            fetchImpl,
          });
          const parsed = parseJsonObject(resp.content) || {};
          if (type === 'llm.classify_intent') {
            const targets = Array.isArray(cfg.targetCategories) ? cfg.targetCategories : [];
            const cat = String(parsed.category || '');
            return {
              matched: targets.includes(cat),
              extras: { llm: { category: cat, confidence: parsed.confidence ?? 1, reason: parsed.reason || '', raw: resp.content } },
            };
          }
          if (type === 'llm.score_threshold') {
            const score = Number(parsed.score);
            const thr = Number(cfg.threshold ?? 7);
            const op = cfg.operator || '>=';
            const ok = Number.isFinite(score) && (op === '<=' ? score <= thr : op === '>' ? score > thr : op === '<' ? score < thr : score >= thr);
            return {
              matched: ok,
              extras: { llm: { score: Number.isFinite(score) ? score : null, reason: parsed.reason || '', raw: resp.content } },
            };
          }
          const conf = parsed.confidence === undefined ? 1 : Number(parsed.confidence);
          const minConf = Number(cfg.minConfidence ?? 0.5);
          return {
            matched: parsed.matched === true && conf >= minConf,
            extras: { llm: { matched: parsed.matched === true, confidence: conf, reason: parsed.reason || '', raw: resp.content } },
          };
        }
        default:
          return { matched: false };
      }
    }

    // --- Poll-mode triggers ---
    if (mode === 'poll') {
      if (def.mode !== 'poll') return { matched: false };
      const q = quota?.codex || {};
      const toMs = (raw) => (typeof raw === 'number' && raw > 0 ? (raw < 1e12 ? raw * 1000 : raw) : null);

      switch (type) {
        case 'time.at': {
          const targetMs = Number(cfg.runAt || 0) + Number(cfg.bufferSeconds || 0) * 1000;
          return { matched: targetMs > 0 && now >= targetMs };
        }
        case 'time.delay': {
          const targetMs = Number(cfg.targetAtMs || (rule.createdAtMs + Number(cfg.delaySeconds || 60) * 1000));
          return { matched: now >= targetMs };
        }
        case 'time.cron': {
          const minuteKey = `${Math.floor(now / 60_000)}`;
          if (rt.lastCronMinute === minuteKey) return { matched: false };
          let hit = false;
          if (cfg.cron && String(cfg.cron).trim()) {
            hit = matchesCron(cfg.cron, now);
          } else if (cfg.time) {
            const d = new Date(now);
            const hhmm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
            const days = Array.isArray(cfg.weekdays) && cfg.weekdays.length ? cfg.weekdays : [0, 1, 2, 3, 4, 5, 6];
            hit = hhmm === String(cfg.time).trim() && days.includes(d.getDay());
          }
          if (hit) {
            rt.lastCronMinute = minuteKey;
            return { matched: true };
          }
          return { matched: false };
        }
        case 'time.interval': {
          const intervalMs = Math.max(60_000, Number(cfg.intervalMinutes || 60) * 60_000);
          const lastAt = Number(rt.lastIntervalAtMs || rule.createdAtMs || 0);
          if (now - lastAt >= intervalMs) {
            rt.lastIntervalAtMs = now;
            return { matched: true };
          }
          return { matched: false };
        }
        case 'time.window_start': {
          const inside = isInTimeWindow(now, cfg.start || '09:00', cfg.end || '22:00');
          if (inside && !rt.wasInWindow) {
            rt.wasInWindow = true;
            return { matched: true };
          }
          rt.wasInWindow = inside;
          return { matched: false };
        }
        case 'time.idle_for': {
          if (!info || info.isActive) {
            rt.idleFired = false;
            return { matched: false };
          }
          const lastAt = Number(info.lastActivityAtMs || 0);
          const thresholdMs = Math.max(10_000, Number(cfg.idleMinutes || 30) * 60_000);
          if (lastAt > 0 && now - lastAt >= thresholdMs && !rt.idleFired) {
            rt.idleFired = true;
            return { matched: true };
          }
          return { matched: false };
        }
        case 'time.turn_duration_over': {
          if (!info || !info.isActive || !info.activeTurnStartedAtMs) return { matched: false };
          const elapsedSec = (now - info.activeTurnStartedAtMs) / 1000;
          return { matched: elapsedSec >= Number(cfg.seconds || 300), extras: { match: { elapsedSeconds: Math.round(elapsedSec) } } };
        }
        case 'quota.primary_reset': {
          const resetMs = toMs(q.primaryResetAt);
          const bufferMs = Number(cfg.bufferSeconds || 0) * 1000;
          if (q.limitReached) rt.quotaLimitedSeen = true;
          if (cfg.requirePreviouslyLimited && !rt.quotaLimitedSeen) return { matched: false };
          if (rt.lastResetPrimaryMs === null) {
            if (!resetMs) return { matched: false };
            rt.lastResetPrimaryMs = resetMs;
            return { matched: false };
          }
          const targetMs = rt.lastResetPrimaryMs;
          // Fire even if the latest quota poll transiently returned null once the captured reset timestamp has passed.
          if (now >= targetMs + bufferMs && rt.firedForResetPrimaryMs !== targetMs) {
            rt.firedForResetPrimaryMs = targetMs;
            rt.lastResetPrimaryMs = resetMs && resetMs > targetMs ? resetMs : targetMs;
            rt.quotaLimitedSeen = false;
            return { matched: true };
          }
          if (resetMs && resetMs > targetMs && rt.firedForResetPrimaryMs === targetMs) {
            rt.lastResetPrimaryMs = resetMs;
          }
          return { matched: false };
        }
        case 'quota.secondary_reset': {
          const resetMs = toMs(q.secondaryResetAt);
          const bufferMs = Number(cfg.bufferSeconds || 0) * 1000;
          if (q.limitReached) rt.quotaLimitedSeen = true;
          if (cfg.requirePreviouslyLimited && !rt.quotaLimitedSeen) return { matched: false };
          if (rt.lastResetSecondaryMs === null) {
            if (!resetMs) return { matched: false };
            rt.lastResetSecondaryMs = resetMs;
            return { matched: false };
          }
          const targetMs = rt.lastResetSecondaryMs;
          if (now >= targetMs + bufferMs && rt.firedForResetSecondaryMs !== targetMs) {
            rt.firedForResetSecondaryMs = targetMs;
            rt.lastResetSecondaryMs = resetMs && resetMs > targetMs ? resetMs : targetMs;
            rt.quotaLimitedSeen = false;
            return { matched: true };
          }
          if (resetMs && resetMs > targetMs && rt.firedForResetSecondaryMs === targetMs) {
            rt.lastResetSecondaryMs = resetMs;
          }
          return { matched: false };
        }
        case 'quota.available': {
          const isAvail = q.loggedIn === true && q.allowed !== false && q.limitReached !== true;
          if (q.limitReached === true || q.allowed === false) rt.quotaLimitedSeen = true;
          if (cfg.requireTransition && !rt.quotaLimitedSeen) return { matched: false };
          if (isAvail) {
            rt.quotaLimitedSeen = false;
            return { matched: true };
          }
          return { matched: false };
        }
        case 'quota.used_above': {
          const pct = cfg.window === 'secondary' ? q.secondaryUsedPct : q.primaryUsedPct;
          return { matched: typeof pct === 'number' && pct >= Number(cfg.percent ?? 85) };
        }
        case 'quota.used_below': {
          const pct = cfg.window === 'secondary' ? q.secondaryUsedPct : q.primaryUsedPct;
          return { matched: typeof pct === 'number' && pct <= Number(cfg.percent ?? 20) };
        }
        case 'quota.antigravity_ready': {
          const agy = quota?.antigravity || {};
          return { matched: agy.available === true && agy.loggedIn === true };
        }
        case 'reply.stream_idle': {
          if (!info || !info.isActive || !info.lastOutputAtMs) return { matched: false };
          const idleSec = (now - info.lastOutputAtMs) / 1000;
          return { matched: idleSec >= Number(cfg.seconds || 120) };
        }
        case 'thread.idle_and_unlocked': {
          if (!info || info.isActive || info.writerLocked) return { matched: false };
          const idleSec = info.lastActivityAtMs ? (now - info.lastActivityAtMs) / 1000 : 0;
          return { matched: idleSec >= Number(cfg.minIdleSeconds ?? 0) };
        }
        case 'queue.drained': {
          if (!info) return { matched: false };
          const qLen = Number(info.queueLength || 0);
          if (qLen > 0) {
            rt.queueSawItems = true;
            return { matched: false };
          }
          if (rt.queueSawItems && qLen === 0 && !info.isActive) {
            rt.queueSawItems = false;
            return { matched: true };
          }
          return { matched: false };
        }
        default:
          return { matched: false };
      }
    }

    return { matched: false };
  }

  function showDesktopToast(title, body) {
    if (!enableSystemCommands || process.platform !== 'win32') return { skipped: true, reason: 'non-windows' };
    const safeTitle = String(title || 'VibeHub').slice(0, 120);
    const safeBody = String(body || '').slice(0, 300);
    const ps = `[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null; $t = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02); $x = $t.GetElementsByTagName('text'); $x.Item(0).AppendChild($t.CreateTextNode($env:VH_TOAST_TITLE)) > $null; $x.Item(1).AppendChild($t.CreateTextNode($env:VH_TOAST_BODY)) > $null; $n = [Windows.UI.Notifications.ToastNotification]::new($t); [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('VibeHub').Show($n)`;
    const child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', ps], {
      windowsHide: true,
      stdio: 'ignore',
      env: { ...process.env, VH_TOAST_TITLE: safeTitle, VH_TOAST_BODY: safeBody },
    });
    child.unref?.();
    return { ok: true };
  }

  function playSystemSound(repeats = 1) {
    if (!enableSystemCommands || process.platform !== 'win32') return { skipped: true, reason: 'non-windows' };
    const count = Math.max(1, Math.min(5, Math.floor(Number(repeats) || 1)));
    const ps = `1..${count} | ForEach-Object { [System.Media.SystemSounds]::Asterisk.Play(); Start-Sleep -Milliseconds 350 }`;
    const child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', ps], {
      windowsHide: true,
      stdio: 'ignore',
    });
    child.unref?.();
    return { ok: true, repeats: count };
  }

  async function executeSingleAction(rule, action, ctx, { depth = 0, dryRun = false } = {}) {
    const cfg = action.config || {};
    const targetThreadId = interpolateTemplate(cfg.threadId || '', ctx) || rule.threadId || ctx.thread.id || '';
    const render = (v) => interpolateTemplate(String(v ?? ''), ctx);
    const needsAttachments = !dryRun && cfg.useRuleAttachments !== false && ATTACHMENT_ACTION_TYPES.has(action.type);
    const atts = needsAttachments ? readRuleAttachmentsAsUploads(rule) : [];
    const previewAttCount = cfg.useRuleAttachments !== false && ATTACHMENT_ACTION_TYPES.has(action.type)
      ? (Array.isArray(rule?.attachments) ? rule.attachments.length : 0)
      : 0;

    if (dryRun) {
      return {
        type: action.type,
        ok: true,
        dryRun: true,
        preview: {
          threadId: targetThreadId,
          text: render(cfg.text || rule.draftText || cfg.title || ''),
          attachmentCount: previewAttCount,
        },
      };
    }

    switch (action.type) {
      case 'chat.send': {
        const text = render(cfg.text || '');
        if (!targetThreadId) throw new Error('chat.send 缺少目标 threadId');
        const res = await sendMessage({
          threadId: targetThreadId,
          text,
          attachments: atts,
          provider: cfg.provider || undefined,
          model: cfg.model || undefined,
          reasoningEffort: cfg.reasoningEffort || undefined,
        });
        return { ok: true, result: res };
      }
      case 'chat.send_draft': {
        const text = render(rule.draftText || cfg.text || '');
        if (!targetThreadId) throw new Error('chat.send_draft 缺少目标 threadId');
        const res = await sendMessage({
          threadId: targetThreadId,
          text,
          attachments: atts,
        });
        return { ok: true, result: res };
      }
      case 'chat.new_thread': {
        const text = render(cfg.text || rule.draftText || '');
        const cwd = render(cfg.cwd || rule.cwd || '');
        const res = await startNewThread({
          cwd: cwd || undefined,
          text,
          attachments: atts,
          provider: cfg.provider || 'codex',
          model: cfg.model || undefined,
          reasoningEffort: cfg.reasoningEffort || undefined,
          autoApproveCommands: cfg.autoApproveCommands === true,
        });
        return { ok: true, result: res };
      }
      case 'chat.queue_add': {
        if (!targetThreadId) throw new Error('chat.queue_add 缺少目标 threadId');
        const res = await queueAdd({ threadId: targetThreadId, text: render(cfg.text || rule.draftText || ''), attachments: atts });
        return { ok: true, result: res };
      }
      case 'chat.queue_start': {
        if (!targetThreadId) throw new Error('chat.queue_start 缺少目标 threadId');
        const res = await queueStart({ threadId: targetThreadId, queueId: cfg.queueId || undefined });
        return { ok: true, result: res };
      }
      case 'chat.interrupt': {
        if (!targetThreadId) throw new Error('chat.interrupt 缺少目标 threadId');
        const res = await interruptThread(targetThreadId);
        return { ok: true, result: res };
      }
      case 'chat.branch': {
        if (!targetThreadId) throw new Error('chat.branch 缺少目标 threadId');
        const res = await branchThread({
          threadId: targetThreadId,
          title: render(cfg.title || ''),
          text: render(cfg.text || ''),
        });
        return { ok: true, result: res };
      }
      case 'notify.capclip': {
        const res = await capclipSender({
          wsUrl: cfg.wsUrl || config.capclipWsUrl,
          groupId: cfg.groupId || config.capclipGroupId,
          clientId: config.capclipClientId || 'vibe-hub-bridge',
          userId: cfg.userId || config.capclipUserId || '',
          source: render(cfg.source || 'vibe-hub'),
          title: render(cfg.title || `VibeHub · ${rule.name}`),
          text: render(cfg.text || ctx.event.summary),
          category: render(cfg.category || 'automation'),
          score: cfg.score,
          url: render(cfg.url || ''),
          caprecord: cfg.caprecord === true,
        });
        return { ok: true, result: res };
      }
      case 'notify.vibehub_event': {
        const evt = eventBus?.emit?.(render(cfg.eventType || 'rule.notify'), {
          ruleId: rule.id,
          ruleName: rule.name,
          threadId: targetThreadId,
          title: render(cfg.title || rule.name),
          summary: render(cfg.summary || ctx.event.summary),
        }, { force: true });
        return { ok: true, result: { eventId: evt?.id || null } };
      }
      case 'notify.desktop_toast': {
        return showDesktopToast(render(cfg.title || rule.name), render(cfg.body || ctx.event.summary));
      }
      case 'notify.sound': {
        return playSystemSound(cfg.repeats || 1);
      }
      case 'notify.webhook': {
        const url = render(cfg.url || '').trim();
        if (!url) throw new Error('notify.webhook 缺少 url');
        let parsedUrl;
        try { parsedUrl = new URL(url); } catch { throw new Error('notify.webhook url 无效'); }
        if (parsedUrl.protocol !== 'http:' && parsedUrl.protocol !== 'https:') {
          throw new Error(`notify.webhook 不支持的协议: ${parsedUrl.protocol}`);
        }
        const method = String(cfg.method || 'POST').toUpperCase();
        const headers = { 'Content-Type': 'application/json; charset=utf-8' };
        if (cfg.secret) headers.Authorization = `Bearer ${cfg.secret}`;
        const body = cfg.bodyTemplate
          ? render(cfg.bodyTemplate)
          : JSON.stringify({ ruleId: rule.id, ruleName: rule.name, hostId, hostName, event: ctx.event, thread: ctx.thread, match: ctx.match, llm: ctx.llm, ts: nowFn() });
        const resp = await fetchImpl(parsedUrl.toString(), { method, headers, body, redirect: 'error', signal: AbortSignal.timeout(10_000) });
        if (!resp.ok) throw new Error(`Webhook HTTP ${resp.status}`);
        return { ok: true, status: resp.status };
      }
      case 'llm.summarize_and_notify': {
        const prompt = `${cfg.prompt || '请用 2 句话中文总结以下内容：'}\n\n${ctx.event.text || ctx.event.summary}`;
        const llmRes = await llmCaller({ codexHome, overrideConfig: effectiveLlmOverride(), prompt, fetchImpl });
        const title = render(cfg.title || `进展总结 · ${rule.name}`);
        if (cfg.channel === 'eventbus') {
          eventBus?.emit?.('rule.summary', { ruleId: rule.id, threadId: targetThreadId, title, summary: llmRes.content }, { force: true });
        } else {
          await capclipSender({
            wsUrl: config.capclipWsUrl,
            groupId: config.capclipGroupId,
            clientId: config.capclipClientId || 'vibe-hub-bridge',
            userId: config.capclipUserId || '',
            source: 'vibe-hub',
            title,
            text: llmRes.content,
            category: 'llm-summary',
            score: 7,
          });
        }
        return { ok: true, summary: llmRes.content };
      }
      case 'llm.draft_followup': {
        const prompt = `${cfg.instruction || '根据以下回复生成下一步简短执行指令，仅输出指令正文。'}\n\n${ctx.event.text || ctx.event.summary}`;
        const llmRes = await llmCaller({ codexHome, overrideConfig: effectiveLlmOverride(), prompt, fetchImpl });
        if (cfg.autoSend && targetThreadId) {
          await sendMessage({ threadId: targetThreadId, text: llmRes.content });
        } else {
          jarvisJournal?.append?.([{
            id: `rfollow-${randomUUID()}`,
            kind: 'result',
            at: nowFn(),
            request: rule.name,
            response: llmRes.content,
            target: targetThreadId || '',
          }]);
        }
        return { ok: true, followup: llmRes.content, sent: Boolean(cfg.autoSend && targetThreadId) };
      }
      case 'llm.extract_json': {
        const prompt = `Extract JSON matching ${cfg.schemaHint || '{}'} from the text below. Reply with JSON only.\n\n${ctx.event.text || ctx.event.summary}`;
        const llmRes = await llmCaller({ codexHome, overrideConfig: effectiveLlmOverride(), prompt, fetchImpl });
        const obj = parseJsonObject(llmRes.content) || {};
        ctx.extracted = { ...(ctx.extracted || {}), ...obj };
        return { ok: true, extracted: obj };
      }
      case 'thread.release_writer': {
        if (!targetThreadId) throw new Error('thread.release_writer 缺少 threadId');
        return { ok: true, result: await releaseWriter(targetThreadId) };
      }
      case 'thread.compact_guard': {
        if (!autoCompactGuard?.setEnabled) throw new Error('autoCompactGuard 未启用');
        return { ok: true, result: autoCompactGuard.setEnabled(cfg.blockAutoCompact !== false) };
      }
      case 'thread.set_note': {
        const text = render(cfg.text || `[${rule.name}] ${ctx.event.summary}`);
        jarvisJournal?.append?.([{
          id: `rnote-${randomUUID()}`,
          kind: 'result',
          at: nowFn(),
          request: rule.name,
          response: text,
          target: targetThreadId || '',
        }]);
        return { ok: true, text };
      }
      case 'meta.set_tag': {
        eventBus?.emit?.('rule.tag', {
          ruleId: rule.id,
          threadId: targetThreadId,
          tag: render(cfg.tag || '待跟进'),
          op: cfg.op === 'remove' ? 'remove' : 'add',
        }, { force: true });
        return { ok: true, tag: render(cfg.tag || '待跟进') };
      }
      case 'provider.handoff': {
        const toProvider = cfg.toProvider === 'antigravity' ? 'antigravity' : 'codex';
        if (targetThreadId) setThreadProvider(targetThreadId, toProvider);
        eventBus?.emit?.('rule.handoff', { ruleId: rule.id, threadId: targetThreadId, toProvider }, { force: true });
        if (cfg.text && targetThreadId) {
          await sendMessage({ threadId: targetThreadId, text: render(cfg.text), provider: toProvider });
        }
        return { ok: true, toProvider };
      }
      case 'rule.enable': {
        const rid = render(cfg.ruleId || '');
        if (!rid) throw new Error('rule.enable 缺少 ruleId');
        return { ok: true, rule: toggleRule(rid, true) };
      }
      case 'rule.disable': {
        const rid = render(cfg.ruleId || '') || rule.id;
        return { ok: true, rule: toggleRule(rid, false) };
      }
      case 'rule.trigger': {
        const rid = render(cfg.ruleId || '');
        if (!rid) throw new Error('rule.trigger 缺少 ruleId');
        if (depth >= MAX_CHAIN_DEPTH) throw new Error(`规则链式调用超过最大深度 (${MAX_CHAIN_DEPTH})`);
        const res = await executeRule(rid, { reason: `chain:${rule.id}`, event: { type: 'rule.chain', summary: ctx.event.summary }, depth: depth + 1 });
        if (!res.ok) {
          throw new Error(res.log?.error || res.reason || `链式规则执行失败: ${rid}`);
        }
        return { ok: true, chainedRuleId: rid };
      }
      case 'file.append_log': {
        const safeName = sanitizeFileName(render(cfg.fileName || 'automation.log'), 'automation.log');
        const fullPath = resolve(outputsRoot, safeName);
        if (!fullPath.startsWith(resolve(outputsRoot))) throw new Error('非法输出文件路径');
        mkdirSync(outputsRoot, { recursive: true });
        const line = render(cfg.line || '{{now.iso}} | {{rule.name}} | {{event.summary}}');
        appendFileSync(fullPath, `${line}\n`, 'utf8');
        return { ok: true, file: safeName };
      }
      case 'backup.create': {
        if (!backupMgr?.createBackup) throw new Error('backupMgr 未启用');
        const res = backupMgr.createBackup({ note: render(cfg.note || `自动规则备份 · ${rule.name}`) });
        return { ok: true, backupId: res?.id || null };
      }
      case 'system.webhook_relay': {
        const targetUrl = render(cfg.targetUrl || '').trim();
        if (!targetUrl) throw new Error('system.webhook_relay 缺少 targetUrl');
        let parsedUrl;
        try { parsedUrl = new URL(targetUrl); } catch { throw new Error('system.webhook_relay targetUrl 无效'); }
        if (parsedUrl.protocol !== 'http:' && parsedUrl.protocol !== 'https:') {
          throw new Error(`system.webhook_relay 不支持的协议: ${parsedUrl.protocol}`);
        }
        const headers = { 'Content-Type': 'application/json; charset=utf-8' };
        if (cfg.token) headers.Authorization = `Bearer ${cfg.token}`;
        const body = cfg.payloadTemplate
          ? render(cfg.payloadTemplate)
          : JSON.stringify({ fromHostId: hostId, fromRuleId: rule.id, event: ctx.event, ts: nowFn() });
        const resp = await fetchImpl(parsedUrl.toString(), { method: 'POST', headers, body, redirect: 'error', signal: AbortSignal.timeout(10_000) });
        if (!resp.ok) throw new Error(`Relay HTTP ${resp.status}`);
        return { ok: true, status: resp.status };
      }
      case 'system.sleep':
      case 'system.hibernate':
      case 'system.shutdown':
      case 'system.restart':
      case 'system.cancel_shutdown':
      case 'system.lock':
      case 'system.display_off':
      case 'system.mute_toggle':
      case 'system.volume_up':
      case 'system.volume_down':
      case 'system.media_play_pause':
      case 'system.beep':
      case 'system.open_url':
      case 'system.open_path':
      case 'system.clipboard_set':
      case 'system.screenshot':
      case 'system.flush_dns':
      case 'system.empty_temp':
      case 'dev.git_status':
      case 'dev.git_pull':
      case 'dev.npm_run':
      case 'dev.open_terminal': {
        if (!enableSystemCommands) {
          throw new Error('系统命令执行已禁用（需开启 enableSystemCommands）');
        }
        const runPs = (script, extraEnv = null) => new Promise((resolvePs, rejectPs) => {
          execFile(
            'powershell.exe',
            ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script],
            { timeout: 20000, env: extraEnv ? { ...process.env, ...extraEnv } : process.env },
            (err, stdout, stderr) => {
              if (err) rejectPs(new Error(stderr?.trim() || err.message));
              else resolvePs(String(stdout || '').trim());
            },
          );
        });
        const runExec = (bin, args, opts = {}) => new Promise((resolveEx, rejectEx) => {
          execFile(bin, args, { timeout: 20000, windowsHide: true, ...opts }, (err, stdout, stderr) => {
            if (err) rejectEx(new Error(stderr?.trim() || err.message));
            else resolveEx(String(stdout || '').trim());
          });
        });
        const delay = Math.max(0, Math.min(86400, Number(cfg.delaySeconds) || 0));
        const cwd = render(cfg.cwd || rule.cwd || process.cwd());
        const t = action.type;
        if (t === 'system.sleep') {
          const triggerSleep = () => runPs(`Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)`);
          if (delay > 0) {
            setTimeout(() => { triggerSleep().catch(() => {}); }, delay * 1000).unref?.();
            return { ok: true, action: 'sleep', delay, scheduled: true };
          }
          await triggerSleep();
          return { ok: true, action: 'sleep', delay: 0 };
        }
        if (t === 'system.hibernate') {
          const triggerHibernate = () => runPs(`Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Application]::SetSuspendState('Hibernate', $false, $false)`);
          if (delay > 0) {
            setTimeout(() => { triggerHibernate().catch(() => {}); }, delay * 1000).unref?.();
            return { ok: true, action: 'hibernate', delay, scheduled: true };
          }
          await triggerHibernate();
          return { ok: true, action: 'hibernate', delay: 0 };
        }
        if (t === 'system.shutdown') {
          await runExec('shutdown', ['/s', '/t', String(Math.floor(delay || 60))]);
          return { ok: true, action: 'shutdown', delay: delay || 60 };
        }
        if (t === 'system.restart') {
          await runExec('shutdown', ['/r', '/t', String(Math.floor(delay || 60))]);
          return { ok: true, action: 'restart', delay: delay || 60 };
        }
        if (t === 'system.cancel_shutdown') {
          await runExec('shutdown', ['/a']);
          return { ok: true, action: 'cancel_shutdown' };
        }
        if (t === 'system.lock') {
          await runExec('rundll32.exe', ['user32.dll,LockWorkStation']);
          return { ok: true, action: 'lock' };
        }
        if (t === 'system.display_off') {
          await runPs(`Add-Type '[DllImport("user32.dll")]public static extern int SendMessage(int h,int m,int w,int l);' -Name W -PassThru | Out-Null; [W]::SendMessage(-1,0x0112,0xF170,2)`);
          return { ok: true, action: 'display_off' };
        }
        if (t === 'system.mute_toggle') {
          await runPs(`(New-Object -ComObject WScript.Shell).SendKeys([char]173)`);
          return { ok: true };
        }
        if (t === 'system.volume_up' || t === 'system.volume_down') {
          const code = t === 'system.volume_up' ? 175 : 174;
          const steps = Math.max(1, Math.min(20, Number(cfg.steps) || 3));
          await runPs(`$ws = New-Object -ComObject WScript.Shell; 1..${steps} | ForEach-Object { $ws.SendKeys([char]${code}) }`);
          return { ok: true, steps };
        }
        if (t === 'system.media_play_pause') {
          await runPs(`(New-Object -ComObject WScript.Shell).SendKeys([char]179)`);
          return { ok: true };
        }
        if (t === 'system.beep') {
          const f = Math.max(200, Math.min(4000, Number(cfg.frequency) || 880));
          const ms = Math.max(100, Math.min(2000, Number(cfg.durationMs) || 350));
          await runPs(`[console]::Beep(${f},${ms})`);
          return { ok: true };
        }
        if (t === 'system.open_url') {
          const rawUrl = render(cfg.url || '').trim();
          if (!rawUrl) throw new Error('缺少 url');
          let parsed;
          try { parsed = new URL(rawUrl); } catch { throw new Error('无效的 URL'); }
          if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
            throw new Error(`不允许的 URL 协议: ${parsed.protocol}`);
          }
          await runPs('Start-Process -FilePath $env:VH_ARG_URL', { VH_ARG_URL: parsed.toString() });
          return { ok: true, url: parsed.toString() };
        }
        if (t === 'system.open_path') {
          const p = render(cfg.path || '').trim();
          if (!p) throw new Error('缺少 path');
          await runPs('Start-Process -FilePath $env:VH_ARG_PATH', { VH_ARG_PATH: p });
          return { ok: true, path: p };
        }
        if (t === 'system.clipboard_set') {
          const txt = render(cfg.text || '{{event.summary}}');
          await runPs('Set-Clipboard -Value $env:VH_ARG_TEXT', { VH_ARG_TEXT: txt });
          return { ok: true };
        }
        if (t === 'system.screenshot') {
          const out = await runPs(`Add-Type -AssemblyName System.Windows.Forms,System.Drawing; $b=[System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height; $g=[System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location,[System.Drawing.Point]::Empty,$b.Size); $f=Join-Path $env:TEMP ("vibehub_shot_"+[DateTimeOffset]::Now.ToUnixTimeSeconds()+".png"); $bmp.Save($f,[System.Drawing.Imaging.ImageFormat]::Png); $f`);
          return { ok: true, path: out };
        }
        if (t === 'system.flush_dns') {
          const out = await runExec('ipconfig', ['/flushdns']);
          return { ok: true, output: out.slice(0, 300) };
        }
        if (t === 'system.empty_temp') {
          await runPs(`Get-ChildItem $env:TEMP -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue`);
          return { ok: true };
        }
        if (t === 'dev.git_status') {
          const out = await runExec('git', ['status', '-s'], { cwd });
          return { ok: true, output: out.slice(0, 600) };
        }
        if (t === 'dev.git_pull') {
          const out = await runExec('git', ['pull', '--ff-only'], { cwd });
          return { ok: true, output: out.slice(0, 600) };
        }
        if (t === 'dev.npm_run') {
          const script = String(cfg.script || 'build').replace(/[^a-zA-Z0-9:_-]/g, '');
          if (!script) throw new Error('无效的 npm script');
          const npmBin = process.platform === 'win32' ? 'npm.cmd' : 'npm';
          const out = await runExec(npmBin, ['run', script], { cwd });
          return { ok: true, output: out.slice(0, 600) };
        }
        if (t === 'dev.open_terminal') {
          const child = spawn('pwsh', ['-NoExit', '-WorkingDirectory', cwd], {
            detached: true,
            stdio: 'ignore',
          });
          child.unref?.();
          return { ok: true, cwd };
        }
        return { ok: true };
      }
      default:
        throw new Error(`未知动作类型: ${action.type}`);
    }
  }

  async function executeRule(ruleId, { reason = 'trigger', event = {}, extras = {}, dryRun = null, depth = 0 } = {}) {
    const rule = rules.find((r) => r.id === ruleId);
    if (!rule) throw new Error('规则不存在');
    const acquireLock = depth === 0;
    if (acquireLock && executingRuleIds.has(ruleId)) {
      return { ok: false, skipped: true, reason: '规则正在执行中', rule: publicRule(rule) };
    }
    if (acquireLock) executingRuleIds.add(ruleId);
    try {
      const now = nowFn();
      const effectiveDryRun = dryRun !== null ? Boolean(dryRun) : Boolean(rule.dryRun);
      const ctx = buildTemplateContext(rule, event, extras);
      const results = [];
      let allOk = true;
      let firstErr = '';

      for (const action of rule.actions) {
        try {
          const res = await executeSingleAction(rule, action, ctx, { depth, dryRun: effectiveDryRun });
          results.push({ actionId: action.id, type: action.type, ok: true, ...res });
        } catch (err) {
          allOk = false;
          const msg = String(err?.message || err);
          if (!firstErr) firstErr = msg;
          results.push({ actionId: action.id, type: action.type, ok: false, error: msg });
          if (!action.continueOnError) break;
        }
      }

      if (!effectiveDryRun) {
        rule.lastTriggeredAtMs = now;
        rule.updatedAtMs = now;
        rule.runCount = (rule.runCount || 0) + 1;
        rule.lastStatus = allOk ? 'ok' : 'error';
        rule.lastError = firstErr;
        if (rule.oneShot || (rule.maxRuns > 0 && rule.runCount >= rule.maxRuns)) {
          rule.enabled = false;
        }
        saveRulesFile();
      }

      const logEntry = appendLog({
        ruleId: rule.id,
        ruleName: rule.name,
        scope: rule.scope,
        threadId: rule.threadId || event.threadId || '',
        reason,
        dryRun: effectiveDryRun,
        ok: allOk,
        error: firstErr,
        actions: results,
      });

      eventBus?.emit?.(allOk ? 'rule.triggered' : 'rule.action_failed', {
        ruleId: rule.id,
        ruleName: rule.name,
        threadId: rule.threadId || event.threadId || '',
        reason,
        ok: allOk,
        error: firstErr,
        summary: `${rule.name}: ${allOk ? '执行成功' : `执行失败 (${firstErr})`}`,
      }, { force: false });

      notifyChanged('triggered', rule.id);
      return { ok: allOk, log: logEntry, results, rule: publicRule(rule) };
    } finally {
      if (acquireLock) executingRuleIds.delete(ruleId);
    }
  }

  function canRuleFireNow(rule, now) {
    if (!rule.enabled) return false;
    if (rule.expiresAtMs && now >= rule.expiresAtMs) {
      rule.enabled = false;
      rule.lastStatus = 'expired';
      saveRulesFile();
      return false;
    }
    if (rule.maxRuns > 0 && (rule.runCount || 0) >= rule.maxRuns) return false;
    if (rule.cooldownSeconds > 0 && rule.lastTriggeredAtMs) {
      if (now - rule.lastTriggeredAtMs < rule.cooldownSeconds * 1000) return false;
    }
    if (rule.quietHours?.enabled && isInTimeWindow(now, rule.quietHours.start, rule.quietHours.end)) {
      return false;
    }
    return true;
  }

  async function evaluateRuleWithContext(rule, ctxArgs) {
    const conds = [rule.trigger, ...(Array.isArray(rule.conditions) ? rule.conditions : [])];
    const mode = rule.conditionMode === 'any' ? 'any' : 'all';
    const mergedExtras = { match: {}, llm: {} };
    let matchedCount = 0;

    for (const cond of conds) {
      try {
        const res = await evaluateSingleCondition(rule, cond, ctxArgs);
        if (res.matched) {
          matchedCount++;
          if (res.extras?.match) Object.assign(mergedExtras.match, res.extras.match);
          if (res.extras?.llm) Object.assign(mergedExtras.llm, res.extras.llm);
          if (mode === 'any') return { matched: true, extras: mergedExtras };
        } else if (mode === 'all') {
          return { matched: false };
        }
      } catch (err) {
        rule.lastError = String(err?.message || err);
        appendLog({
          ruleId: rule.id,
          ruleName: rule.name,
          reason: 'condition_error',
          ok: false,
          error: rule.lastError,
        });
        if (mode === 'all') return { matched: false };
      }
    }
    return { matched: mode === 'all' ? matchedCount === conds.length : matchedCount > 0, extras: mergedExtras };
  }

  async function onEvent(event) {
    if (!event || config.paused) return [];
    const type = String(event.type || '');
    // Prevent feedback loop from rule engine's own emitted events
    if (type.startsWith('rule.')) return [];
    const now = nowFn();
    if (event.threadId) {
      if (lastEventCache.has(event.threadId)) lastEventCache.delete(event.threadId);
      lastEventCache.set(event.threadId, { ...event, ts: now });
      if (lastEventCache.size > MAX_EVENT_CACHE) {
        lastEventCache.delete(lastEventCache.keys().next().value);
      }
    }
    const fired = [];
    for (const rule of [...rules]) {
      if (!canRuleFireNow(rule, now)) continue;
      const allConds = [rule.trigger, ...(rule.conditions || [])];
      if (!allConds.some((c) => TRIGGER_MAP.get(c.type)?.mode === 'event')) continue;
      const evResult = await evaluateRuleWithContext(rule, { event, now, quota: lastQuota, mode: 'event' });
      if (evResult.matched) {
        fired.push(await executeRule(rule.id, { reason: `event:${type}`, event, extras: evResult.extras }));
      }
    }
    return fired;
  }

  async function refreshQuotaIfNeeded(now, force = false) {
    const needsQuota = rules.some((r) =>
      r.enabled && [r.trigger, ...(r.conditions || [])].some((c) => c.type.startsWith('quota.')),
    );
    if (!force && !needsQuota) return lastQuota;
    if (!force && lastQuota && now - lastQuotaAt < config.quotaPollIntervalMs) return lastQuota;
    try {
      const res = await resolveQuotaPreset({
        codexHome,
        quotaSources: config.quotaSources,
        chatgpt,
        antigravity,
        force,
        now,
        fetchImpl,
      });
      lastQuota = { codex: res.codex || {}, antigravity: res.antigravity || {} };
      lastQuotaAt = now;
    } catch {}
    return lastQuota;
  }

  async function tick(overrideNow = null) {
    if (ticking || config.paused) return [];
    ticking = true;
    const fired = [];
    try {
      const now = overrideNow ?? nowFn();
      const quota = await refreshQuotaIfNeeded(now);
      let runtimeDirty = false;
      for (const rule of [...rules]) {
        if (!canRuleFireNow(rule, now)) continue;
        const allConds = [rule.trigger, ...(rule.conditions || [])];
        if (!allConds.some((c) => TRIGGER_MAP.get(c.type)?.mode === 'poll')) continue;
        const rtBefore = JSON.stringify(rule.runtime || {});
        const evResult = await evaluateRuleWithContext(rule, { event: null, now, quota, mode: 'poll' });
        if (evResult.matched) {
          fired.push(await executeRule(rule.id, {
            reason: `poll:${rule.trigger.type}`,
            event: { type: rule.trigger.type, summary: `定时/状态条件触发（${rule.trigger.type}）` },
            extras: evResult.extras,
          }));
        } else if (JSON.stringify(rule.runtime || {}) !== rtBefore) {
          runtimeDirty = true;
        }
      }
      if (runtimeDirty) saveRulesFile();
    } finally {
      ticking = false;
    }
    return fired;
  }

  async function triggerWebhook(ruleId, payload = {}) {
    const rule = rules.find((r) => r.id === ruleId);
    if (!rule) throw new Error('规则不存在');
    if (rule.trigger.type !== 'webhook.received') {
      throw new Error('该规则未配置为 webhook.received 触发器');
    }
    if (!canRuleFireNow(rule, nowFn())) {
      return { ok: false, skipped: true, reason: '规则当前未启用或处于冷却/免打扰窗口' };
    }
    const expectedSource = rule.trigger.config?.expectedSource;
    if (expectedSource && payload?.source !== expectedSource) {
      return { ok: false, skipped: true, reason: 'Webhook source 不匹配' };
    }
    return executeRule(ruleId, {
      reason: 'webhook',
      event: {
        ...payload,
        type: 'webhook.received',
        source: String(payload?.source || ''),
        text: String(payload?.text || payload?.message || ''),
        summary: String(payload?.summary || payload?.text || payload?.message || '收到外部 Webhook 信号'),
      },
    });
  }

  async function getQuotaPreset(force = true, overrideQuotaSources = null) {
    const res = await resolveQuotaPreset({
      codexHome,
      quotaSources: overrideQuotaSources && typeof overrideQuotaSources === 'object'
        ? overrideQuotaSources
        : config.quotaSources,
      chatgpt,
      antigravity,
      force,
      now: nowFn(),
      fetchImpl,
    });
    if (!overrideQuotaSources) {
      lastQuota = { codex: res.codex, antigravity: res.antigravity };
      lastQuotaAt = res.fetchedAtMs;
    }
    return res;
  }

  async function testLlm(prompt = '请回复 {"ok":true,"message":"连接正常"}') {
    const res = await llmCaller({
      codexHome,
      overrideConfig: effectiveLlmOverride(),
      prompt,
      maxTokens: 120,
      fetchImpl,
    });
    return { ok: true, model: res.model, content: res.content, usage: res.usage };
  }

  async function testCapclip(params = {}) {
    return capclipSender({
      wsUrl: params.wsUrl || config.capclipWsUrl,
      groupId: params.groupId || config.capclipGroupId,
      clientId: config.capclipClientId || 'vibe-hub-bridge',
      userId: params.userId || config.capclipUserId || '',
      source: params.source || 'vibe-hub',
      title: params.title || '🔔 VibeHub 规则引擎测试通知',
      text: params.text || '这是一条来自 VibeHub 自动化规则引擎的 Capclip 内部通知测试消息。',
      category: 'test',
      score: 8,
      caprecord: Boolean(params.caprecord),
    });
  }

  let timer = null;
  function start() {
    if (timer) return;
    timer = setInterval(() => {
      tick().catch(() => {});
    }, config.pollIntervalMs || 10_000);
    timer.unref?.();
  }

  function stop() {
    if (timer) {
      clearInterval(timer);
      timer = null;
    }
  }

  return {
    getMeta,
    getConfig,
    saveConfig,
    listRules,
    getRule,
    createRule,
    updateRule,
    deleteRule,
    toggleRule,
    cloneRule,
    listLogs,
    clearLogs,
    runNow: (id, opts = {}) => executeRule(id, { reason: 'manual', ...opts }),
    triggerWebhook,
    onEvent,
    tick,
    getQuotaPreset,
    testLlm,
    testCapclip,
    start,
    stop,
    getLastQuota: () => lastQuota,
  };
}
