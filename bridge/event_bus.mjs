import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';

export const ALL_EVENT_TYPES = [
  'user.message',
  'assistant.reply',
  'turn.completed',
  'turn.failed',
  'file.changed',
  'thread.created',
  'prompt.waiting',
];

const DEFAULT_CONFIG = {
  enabled: true,
  jsonlEnabled: true,
  webhookEnabled: false,
  webhookUrl: '',
  webhookSecret: '',
  minReplyChars: 10,
  eventTypes: {
    'user.message': true,
    'assistant.reply': true,
    'turn.completed': true,
    'turn.failed': true,
    'file.changed': true,
    'thread.created': true,
    'prompt.waiting': true,
  },
};

export function createEventBus({ codexHome, hostId, hostName, directPort = 17880 }) {
  const configPath = join(codexHome, 'hub-events-config.json');
  const jsonlPath = join(codexHome, 'hub-events.jsonl');
  const sseClients = new Set();
  const recent = [];
  let seq = 0;
  let jsonlDirReady = false;
  let jsonlBytes = -1;
  const heartbeatTimer = setInterval(() => {
    for (const res of sseClients) {
      try {
        if (res.destroyed || res.writableEnded) {
          sseClients.delete(res);
          continue;
        }
        res.write(': ping\n\n');
      } catch {
        sseClients.delete(res);
      }
    }
  }, 30_000);
  heartbeatTimer.unref?.();

  let config = loadConfig();
  const stats = {
    totalEmitted: 0,
    jsonlWritten: 0,
    webhookSent: 0,
    webhookFailed: 0,
    lastWebhookStatus: null,
    lastWebhookError: '',
    lastEventAt: 0,
  };

  function loadConfig() {
    try {
      if (!existsSync(configPath)) return structuredClone(DEFAULT_CONFIG);
      const parsed = JSON.parse(readFileSync(configPath, 'utf8'));
      return {
        ...DEFAULT_CONFIG,
        ...parsed,
        eventTypes: {
          ...DEFAULT_CONFIG.eventTypes,
          ...(parsed?.eventTypes && typeof parsed.eventTypes === 'object' ? parsed.eventTypes : {}),
        },
      };
    } catch {
      return structuredClone(DEFAULT_CONFIG);
    }
  }

  function saveConfig(patch = {}) {
    config = {
      ...config,
      ...(typeof patch.enabled === 'boolean' ? { enabled: patch.enabled } : {}),
      ...(typeof patch.jsonlEnabled === 'boolean' ? { jsonlEnabled: patch.jsonlEnabled } : {}),
      ...(typeof patch.webhookEnabled === 'boolean' ? { webhookEnabled: patch.webhookEnabled } : {}),
      ...(typeof patch.webhookUrl === 'string' ? { webhookUrl: patch.webhookUrl.trim() } : {}),
      ...(typeof patch.webhookSecret === 'string' ? { webhookSecret: patch.webhookSecret.trim() } : {}),
      ...(Number.isFinite(Number(patch.minReplyChars))
        ? { minReplyChars: Math.max(0, Math.min(500, Math.floor(Number(patch.minReplyChars)))) }
        : {}),
      eventTypes: {
        ...config.eventTypes,
        ...(patch.eventTypes && typeof patch.eventTypes === 'object'
          ? Object.fromEntries(
              Object.entries(patch.eventTypes).filter(
                ([k, v]) => Object.hasOwn(DEFAULT_CONFIG.eventTypes, k) && typeof v === 'boolean',
              ),
            )
          : {}),
      },
    };
    try {
      mkdirSync(dirname(configPath), { recursive: true });
      writeFileSync(configPath, JSON.stringify(config, null, 2), 'utf8');
    } catch {}
    return getState();
  }

  function rotateIfNeeded(addBytes = 0) {
    try {
      if (jsonlBytes < 0) {
        jsonlBytes = existsSync(jsonlPath) ? statSync(jsonlPath).size : 0;
      }
      if (jsonlBytes + addBytes > 20 * 1024 * 1024 && existsSync(jsonlPath)) {
        try { if (existsSync(`${jsonlPath}.2`)) renameSync(`${jsonlPath}.2`, `${jsonlPath}.3`); } catch {}
        try { if (existsSync(`${jsonlPath}.1`)) renameSync(`${jsonlPath}.1`, `${jsonlPath}.2`); } catch {}
        renameSync(jsonlPath, `${jsonlPath}.1`);
        jsonlBytes = 0;
      }
    } catch {}
  }

  async function deliverWebhook(event) {
    if (!config.webhookEnabled || !config.webhookUrl) return { skipped: true };
    try {
      const targetUrl = new URL(config.webhookUrl);
      if (targetUrl.protocol !== 'http:' && targetUrl.protocol !== 'https:') {
        throw new Error('Unsupported webhook protocol');
      }
      const ac = new AbortController();
      const timer = setTimeout(() => ac.abort(), 8000);
      try {
        const headers = {
          'Content-Type': 'application/json; charset=utf-8',
          'User-Agent': 'CodexHub-EventBus/1.0',
          'X-Hub-Event': event.type,
          'X-Hub-Host': hostId,
        };
        if (config.webhookSecret) {
          headers.Authorization = `Bearer ${config.webhookSecret}`;
          headers['X-Hub-Secret'] = config.webhookSecret;
        }
        const resp = await fetch(targetUrl, {
          method: 'POST',
          headers,
          body: JSON.stringify(event),
          redirect: 'error',
          signal: ac.signal,
        });
        stats.lastWebhookStatus = resp.status;
        if (resp.ok) {
          stats.webhookSent++;
          stats.lastWebhookError = '';
          return { ok: true, status: resp.status };
        } else {
          stats.webhookFailed++;
          stats.lastWebhookError = `HTTP ${resp.status}`;
          return { ok: false, status: resp.status, error: `HTTP ${resp.status}` };
        }
      } finally {
        clearTimeout(timer);
      }
    } catch (err) {
      stats.webhookFailed++;
      stats.lastWebhookStatus = 0;
      stats.lastWebhookError = String(err?.message || err).slice(0, 180);
      return { ok: false, status: 0, error: stats.lastWebhookError };
    }
  }

  function emit(type, payload = {}, { force = false, skipWebhook = false } = {}) {
    if (!force) {
      if (!config.enabled) return null;
      if (type !== 'system.test' && config.eventTypes[type] === false) return null;
      if (type === 'assistant.reply') {
        const len = String(payload.text || '').trim().length;
        if (len < (config.minReplyChars || 0)) return null;
      }
    }

    const event = {
      ...payload,
      schema: 'vibe-hub.event.v1',
      seq: ++seq,
      id: `evt-${Date.now()}-${seq}`,
      type,
      ts: Date.now(),
      isoTime: new Date().toISOString(),
      source: 'vibe-hub',
      hostId,
      hostName,
    };

    stats.totalEmitted++;
    stats.lastEventAt = event.ts;
    recent.push(event);
    if (recent.length > 80) recent.shift();

    // 1. Append to JSONL file (CapClip file sniffer / tailer)
    if (config.jsonlEnabled || force) {
      try {
        if (!jsonlDirReady) {
          mkdirSync(dirname(jsonlPath), { recursive: true });
          jsonlDirReady = true;
        }
        const line = `${JSON.stringify(event)}\n`;
        const lineBytes = Buffer.byteLength(line, 'utf8');
        rotateIfNeeded(lineBytes);
        appendFileSync(jsonlPath, line, 'utf8');
        jsonlBytes = Math.max(0, jsonlBytes) + lineBytes;
        stats.jsonlWritten++;
      } catch {
        jsonlDirReady = false;
        jsonlBytes = -1;
      }
    }

    // 2. Broadcast to live SSE subscribers
    if (sseClients.size > 0) {
      const frame = `id: ${event.seq}\nevent: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`;
      for (const res of sseClients) {
        try {
          res.write(frame);
        } catch {
          sseClients.delete(res);
        }
      }
    }

    // 3. Push to configured Webhook asynchronously
    if (!skipWebhook && config.webhookEnabled && config.webhookUrl) {
      deliverWebhook(event).catch(() => {});
    }

    return event;
  }

  async function emitTest() {
    const event = emit(
      'system.test',
      {
        threadId: 'test-event',
        threadTitle: 'VibeHub 事件总线测试',
        provider: 'system',
        summary: '这是一条来自 VibeHub 的测试事件，用于验证 CapClip / CapRecord 嗅探与 Webhook 联动。',
      },
      { force: true, skipWebhook: true },
    );
    const webhookResult =
      config.webhookEnabled && config.webhookUrl
        ? await deliverWebhook(event)
        : { skipped: true };
    return { ok: true, event, webhookResult, stats: { ...stats } };
  }

  function addSseClient(res) {
    if (sseClients.size >= 32) {
      res.writeHead(503, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('Too many SSE clients');
      return;
    }
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-cache, no-transform',
      Connection: 'keep-alive',
    });
    res.write(`: connected to vibe-hub event stream (${hostId})\n\n`);
    sseClients.add(res);
    const cleanup = () => sseClients.delete(res);
    res.on('close', cleanup);
    res.on('error', cleanup);
  }

  function listRecent(sinceSeq = 0, limit = 50) {
    const filtered = sinceSeq > 0 ? recent.filter((e) => e.seq > sinceSeq) : recent;
    return filtered.slice(-Math.min(100, Math.max(1, limit)));
  }

  function getState() {
    return {
      config: structuredClone(config),
      stats: { ...stats, sseClients: sseClients.size },
      jsonlPath,
      pollUrl: `http://127.0.0.1:${directPort}/api/events`,
      sseUrl: `http://127.0.0.1:${directPort}/api/events/stream`,
      recent: recent.slice(-25).reverse(),
    };
  }

  return {
    emit,
    emitTest,
    saveConfig,
    getState,
    listRecent,
    addSseClient,
  };
}
