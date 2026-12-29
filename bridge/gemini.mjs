import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const GEMINI_BASE = 'https://gemini.google.com';
const GEMINI_APP_URL = `${GEMINI_BASE}/app`;
const GEMINI_BATCH_URL = `${GEMINI_BASE}/_/BardChatUi/data/batchexecute`;
const GEMINI_STREAM_URL = `${GEMINI_BASE}/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate`;
const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

export const GEMINI_WEB_MODELS = [
  {
    slug: 'gemini-web-default',
    name: 'Gemini 网页默认',
    efforts: ['standard'],
    description: '跟随 gemini.google.com 当前账户默认模型与网页额度',
  },
  {
    slug: 'gemini-web-flash',
    name: 'Gemini Flash（网页）',
    efforts: ['standard'],
    description: '快速响应 · 消耗 Gemini 网页额度',
  },
  {
    slug: 'gemini-web-thinking',
    name: 'Gemini 思考（网页）',
    efforts: ['standard', 'extended'],
    description: '深度推理 · 消耗 Gemini 网页额度',
  },
  {
    slug: 'gemini-web-pro',
    name: 'Gemini Pro（网页）',
    efforts: ['standard', 'extended'],
    description: '复杂分析与长文本 · 消耗 Gemini 网页额度',
  },
];

/**
 * Parse either explicit psid/psidts fields or a raw Cookie header string.
 * Never logs or echoes full cookie values.
 */
export function parseGeminiCookieInput({ cookieHeader = '', psid = '', psidts = '' } = {}) {
  let outPsid = String(psid || '').trim();
  let outPsidts = String(psidts || '').trim();
  const raw = String(cookieHeader || '').trim().replace(/^cookie:\s*/i, '');
  if (raw) {
    for (const part of raw.split(';')) {
      const idx = part.indexOf('=');
      if (idx <= 0) continue;
      const k = part.slice(0, idx).trim();
      const v = part.slice(idx + 1).trim();
      if (!v) continue;
      if (k === '__Secure-1PSID' && !outPsid) outPsid = v;
      if (k === '__Secure-1PSIDTS' && !outPsidts) outPsidts = v;
    }
  }
  return { psid: outPsid, psidts: outPsidts };
}

export function maskSecretValue(value) {
  const s = String(value || '').trim();
  if (!s) return '';
  if (s.length <= 10) return '••••';
  return `${s.slice(0, 4)}…${s.slice(-4)}`;
}

export function isChallengeOrLoginHtml(html = '', finalUrl = '') {
  const url = String(finalUrl || '').toLowerCase();
  if (url.includes('accounts.google.com') || url.includes('/sorry/')) {
    return url.includes('/sorry/') ? 'challenge' : 'login';
  }
  const text = String(html || '');
  if (
    /accounts\.google\.com\/ServiceLogin|Sign in - Google Accounts|登录 - Google 账号/i.test(text)
    && !text.includes('"SNlM0e"')
  ) {
    return 'login';
  }
  if (/recaptcha|g-recaptcha|unusual traffic|automated queries|异常流量/i.test(text)) {
    return 'challenge';
  }
  return null;
}

export function extractSessionTokens(html = '') {
  const s = String(html || '');
  const at = s.match(/"SNlM0e":"([^"]+)"/)?.[1] || '';
  const bl = s.match(/"cfb2h":"([^"]+)"/)?.[1] || '';
  const sid = s.match(/"FdrFJe":"([^"]+)"/)?.[1] || '';
  return { at, bl, sid };
}

/**
 * Parse Google's length-prefixed batchexecute / StreamGenerate wrb.fr frames.
 */
export function parseWrbFrames(raw = '') {
  const text = String(raw || '').replace(/^\)\]\}'\s*/, '');
  const frames = [];
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed.startsWith('[')) continue;
    try {
      const outer = JSON.parse(trimmed);
      if (!Array.isArray(outer)) continue;
      for (const entry of outer) {
        if (!Array.isArray(entry) || entry[0] !== 'wrb.fr') continue;
        const payload = entry[2];
        if (typeof payload !== 'string') continue;
        try {
          frames.push({ rpcId: entry[1] || null, data: JSON.parse(payload) });
        } catch {}
      }
    } catch {}
  }
  return frames;
}

export function extractStreamGenerateReply(raw = '') {
  const frames = parseWrbFrames(raw);
  let conversationId = '';
  let responseId = '';
  let choiceId = '';
  let reply = '';
  let thoughts = '';

  for (const frame of frames) {
    const d = frame.data;
    if (!Array.isArray(d)) continue;
    if (Array.isArray(d[1])) {
      if (typeof d[1][0] === 'string' && d[1][0]) conversationId = d[1][0];
      if (typeof d[1][1] === 'string' && d[1][1]) responseId = d[1][1];
    }
    const candidates = Array.isArray(d[4]) ? d[4] : [];
    const first = candidates[0];
    if (Array.isArray(first)) {
      if (typeof first[0] === 'string' && first[0]) choiceId = first[0];
      const parts = Array.isArray(first[1]) ? first[1] : [];
      const text = parts.filter((p) => typeof p === 'string').join('\n').trim();
      if (text && text.length >= reply.length) {
        reply = text;
      }
      if (typeof first[37]?.[0]?.[0] === 'string') {
        const th = first[37][0][0].trim();
        if (th && th.length >= thoughts.length) thoughts = th;
      }
    }
  }
  return { conversationId, responseId, choiceId, reply, thoughts };
}

export function extractConversationList(raw = '') {
  const frames = parseWrbFrames(raw);
  const out = [];
  const seen = new Set();
  for (const frame of frames) {
    if (frame.rpcId && frame.rpcId !== 'MaZiqc') continue;
    const rows = Array.isArray(frame.data?.[2]) ? frame.data[2] : [];
    for (const row of rows) {
      if (!Array.isArray(row)) continue;
      const id = typeof row[0] === 'string' ? row[0].trim() : '';
      if (!id || seen.has(id)) continue;
      seen.add(id);
      const title = String(row[1] || '未命名 Gemini 对话').replace(/\s+/g, ' ').trim();
      const tsSec = Array.isArray(row[5]) && typeof row[5][0] === 'number'
        ? Math.floor(row[5][0])
        : 0;
      out.push({ id, title, updatedAt: tsSec });
    }
  }
  return out;
}

export function extractConversationTurns(raw = '', convId = '') {
  const frames = parseWrbFrames(raw);
  const messages = [];
  let title = 'Gemini 对话';
  for (const frame of frames) {
    if (frame.rpcId && frame.rpcId !== 'hNvQHb') continue;
    const turns = Array.isArray(frame.data?.[0]) ? frame.data[0] : [];
    // Gemini returns newest turns first; iterate from oldest turn to newest
    // so each turn stays [user, assistant] in chronological order.
    for (let i = turns.length - 1; i >= 0; i--) {
      const turn = turns[i];
      if (!Array.isArray(turn)) continue;
      const ts = Array.isArray(turn[4]) && typeof turn[4][0] === 'number'
        ? Math.floor(turn[4][0])
        : 0;
      const userText = Array.isArray(turn[2]?.[0])
        ? turn[2][0].filter((x) => typeof x === 'string').join('\n').trim()
        : '';
      if (userText) {
        if (title === 'Gemini 对话') {
          title = userText.replace(/\s+/g, ' ').slice(0, 48);
        }
        messages.push({ role: 'user', text: userText, ts });
      }
      const cand = Array.isArray(turn[3]?.[0]?.[0]) ? turn[3][0][0] : null;
      const assistantText = Array.isArray(cand?.[1])
        ? cand[1].filter((x) => typeof x === 'string').join('\n').trim()
        : '';
      if (assistantText) {
        messages.push({ role: 'assistant', text: assistantText, ts });
      }
    }
  }
  return { id: convId, title, messages };
}

/**
 * Modular true Gemini Web Chat integration (gemini.google.com).
 * Consumes the user's own Gemini web/app chat quota (independent from Antigravity CLI).
 *
 * Credentials are strictly user-provided and stored locally in ~/.codex/gemini-auth.json
 * (or GEMINI_PSID / GEMINI_PSIDTS env vars). No browser cookie DB decryption or
 * anti-bot/CAPTCHA bypassing is performed.
 */
export function createGeminiWebModule(codexHome, { fetchImpl = fetch } = {}) {
  const authPath = join(codexHome, 'gemini-auth.json');
  let cachedSession = null;
  let cachedSessionAt = 0;
  let cachedConversations = [];
  let cachedConversationsAt = 0;
  let reqCounter = 100000;

  function readAuth() {
    const envPsid = String(process.env.GEMINI_PSID || '').trim();
    const envPsidts = String(process.env.GEMINI_PSIDTS || '').trim();
    try {
      if (existsSync(authPath)) {
        const raw = JSON.parse(readFileSync(authPath, 'utf8'));
        const psid = String(raw?.psid || envPsid || '').trim();
        const psidts = String(raw?.psidts || envPsidts || '').trim();
        const accountLabel = String(raw?.accountLabel || '').trim();
        const modelHeaders = raw?.modelHeaders && typeof raw.modelHeaders === 'object'
          ? raw.modelHeaders
          : {};
        if (psid) {
          return {
            psid,
            psidts,
            accountLabel,
            modelHeaders,
            updatedAt: Number(raw?.updatedAt || 0),
            source: raw?.psid ? 'file' : 'env',
          };
        }
      }
    } catch {}
    if (envPsid) {
      return {
        psid: envPsid,
        psidts: envPsidts,
        accountLabel: '',
        modelHeaders: {},
        updatedAt: 0,
        source: 'env',
      };
    }
    return null;
  }

  function saveAuth({ cookieHeader = '', psid = '', psidts = '', accountLabel = '', modelHeaders = null } = {}) {
    const parsed = parseGeminiCookieInput({ cookieHeader, psid, psidts });
    if (!parsed.psid) {
      throw new Error('缺少 __Secure-1PSID，请粘贴完整的 Gemini 网页 Cookie 或 __Secure-1PSID 值');
    }
    const existing = readAuth();
    const next = {
      psid: parsed.psid,
      psidts: parsed.psidts || (existing?.psid === parsed.psid ? existing.psidts : ''),
      accountLabel: String(accountLabel || existing?.accountLabel || '').trim().slice(0, 60),
      modelHeaders: modelHeaders && typeof modelHeaders === 'object'
        ? modelHeaders
        : (existing?.modelHeaders || {}),
      updatedAt: Date.now(),
    };
    mkdirSync(codexHome, { recursive: true });
    writeFileSync(authPath, JSON.stringify(next, null, 2), { encoding: 'utf8', mode: 0o600 });
    cachedSession = null;
    cachedSessionAt = 0;
    cachedConversations = [];
    cachedConversationsAt = 0;
    return getStatus();
  }

  function clearAuth() {
    try {
      if (existsSync(authPath)) rmSync(authPath, { force: true });
    } catch {}
    cachedSession = null;
    cachedSessionAt = 0;
    cachedConversations = [];
    cachedConversationsAt = 0;
    return getStatus();
  }

  function getStatus() {
    const auth = readAuth();
    return {
      configured: Boolean(auth?.psid),
      hasPsidts: Boolean(auth?.psidts),
      psidMasked: auth ? maskSecretValue(auth.psid) : '',
      accountLabel: auth?.accountLabel || '',
      source: auth?.source || 'none',
      updatedAt: auth?.updatedAt || 0,
      authPath: '~/.codex/gemini-auth.json',
      quotaKind: 'gemini-web',
    };
  }

  function ensureChatWorkspace() {
    const dir = join(codexHome, 'gemini-chats');
    if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
    return dir;
  }

  function buildCookieHeader(auth) {
    const parts = [`__Secure-1PSID=${auth.psid}`];
    if (auth.psidts) parts.push(`__Secure-1PSIDTS=${auth.psidts}`);
    return parts.join('; ');
  }

  async function fetchWithTimeout(url, init, timeoutMs = 15_000) {
    const ac = new AbortController();
    const timer = setTimeout(() => ac.abort(), timeoutMs);
    try {
      return await fetchImpl(url, { ...init, signal: ac.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  async function fetchSessionParams(force = false) {
    const auth = readAuth();
    if (!auth) {
      throw new Error('当前主机尚未配置 Gemini 网页凭证（~/.codex/gemini-auth.json），请在设置或 Gemini 聊天页粘贴 __Secure-1PSID');
    }
    if (!force && cachedSession && Date.now() - cachedSessionAt < 15 * 60_000) {
      return { auth, session: cachedSession };
    }
    const resp = await fetchWithTimeout(
      GEMINI_APP_URL,
      {
        headers: {
          Cookie: buildCookieHeader(auth),
          'User-Agent': DEFAULT_UA,
          Accept: 'text/html,application/xhtml+xml',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        },
        redirect: 'follow',
      },
      15_000,
    );
    const html = await resp.text();
    const gate = isChallengeOrLoginHtml(html, resp.url || GEMINI_APP_URL);
    if (gate === 'challenge') {
      throw new Error('Gemini 网页触发人机验证/异常流量检查，请在浏览器手动打开 gemini.google.com 完成后重试');
    }
    if (gate === 'login' || !resp.ok) {
      throw new Error(
        gate === 'login'
          ? 'Gemini 网页凭证已失效，请重新从 gemini.google.com 获取 __Secure-1PSID / __Secure-1PSIDTS'
          : `连接 Gemini 网页失败 (HTTP ${resp.status})`,
      );
    }
    const tokens = extractSessionTokens(html);
    if (!tokens.at) {
      throw new Error('无法从 Gemini 网页获取会话令牌（SNlM0e），请确认凭证有效且可访问 gemini.google.com');
    }
    cachedSession = tokens;
    cachedSessionAt = Date.now();
    return { auth, session: tokens };
  }

  async function callBatchExecute(rpcId, argsJson, timeoutMs = 15_000) {
    const { auth, session } = await fetchSessionParams(false);
    reqCounter += 100000;
    const qs = new URLSearchParams({
      rpcids: rpcId,
      'source-path': '/app',
      ...(session.bl ? { bl: session.bl } : {}),
      ...(session.sid ? { 'f.sid': session.sid } : {}),
      hl: 'zh-CN',
      _reqid: String(reqCounter),
      rt: 'c',
    });
    const body = new URLSearchParams({
      'f.req': JSON.stringify([[[rpcId, JSON.stringify(argsJson), null, 'generic']]]),
      at: session.at,
    });
    const resp = await fetchWithTimeout(
      `${GEMINI_BATCH_URL}?${qs.toString()}`,
      {
        method: 'POST',
        headers: {
          Cookie: buildCookieHeader(auth),
          'User-Agent': DEFAULT_UA,
          'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
          Origin: GEMINI_BASE,
          Referer: GEMINI_APP_URL,
          'X-Same-Domain': '1',
        },
        body: body.toString(),
      },
      timeoutMs,
    );
    const raw = await resp.text();
    const gate = isChallengeOrLoginHtml(raw, resp.url || '');
    if (gate === 'challenge') {
      throw new Error('Gemini 网页触发人机验证，请在浏览器完成验证后重试');
    }
    if (gate === 'login' || resp.status === 401 || resp.status === 403) {
      cachedSession = null;
      throw new Error('Gemini 网页登录已过期，请更新凭证');
    }
    if (!resp.ok) {
      throw new Error(`Gemini 网页接口异常 (HTTP ${resp.status})`);
    }
    return raw;
  }

  async function listConversations(force = false) {
    if (!readAuth()) return [];
    if (!force && Date.now() - cachedConversationsAt < 30_000 && cachedConversations.length) {
      return cachedConversations;
    }
    try {
      const raw = await callBatchExecute('MaZiqc', [30, null, [0, null, 1]]);
      cachedConversations = extractConversationList(raw);
      cachedConversationsAt = Date.now();
      return cachedConversations;
    } catch {
      return cachedConversations;
    }
  }

  async function readConversation(convId) {
    const id = String(convId || '').trim();
    if (!id) throw new Error('缺少 Gemini 对话 ID');
    const raw = await callBatchExecute('hNvQHb', [id, 20, null, 1, [1], [4], null, 1]);
    return extractConversationTurns(raw, id);
  }

  function listModels() {
    return GEMINI_WEB_MODELS.map((m) => ({ ...m }));
  }

  async function sendDirectMessage({
    conversationId = '',
    responseId = '',
    choiceId = '',
    model = '',
    text = '',
  } = {}) {
    const prompt = String(text || '').trim();
    if (!prompt) throw new Error('消息内容不能为空');
    const { auth, session } = await fetchSessionParams(false);
    reqCounter += 100000;
    const qs = new URLSearchParams({
      ...(session.bl ? { bl: session.bl } : {}),
      ...(session.sid ? { 'f.sid': session.sid } : {}),
      hl: 'zh-CN',
      _reqid: String(reqCounter),
      rt: 'c',
    });
    const inner = [
      [prompt, 0, null, null, null, null, 0],
      ['zh-CN'],
      [conversationId || '', responseId || '', choiceId || ''],
    ];
    const body = new URLSearchParams({
      'f.req': JSON.stringify([null, JSON.stringify(inner)]),
      at: session.at,
    });
    const headers = {
      Cookie: buildCookieHeader(auth),
      'User-Agent': DEFAULT_UA,
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      Origin: GEMINI_BASE,
      Referer: GEMINI_APP_URL,
      'X-Same-Domain': '1',
    };
    const customModelHeader = model && auth.modelHeaders?.[model]
      ? String(auth.modelHeaders[model]).trim()
      : '';
    if (customModelHeader) {
      headers['x-goog-ext-525001261-jspb'] = customModelHeader;
    }

    const resp = await fetchWithTimeout(
      `${GEMINI_STREAM_URL}?${qs.toString()}`,
      {
        method: 'POST',
        headers,
        body: body.toString(),
      },
      90_000,
    );
    const raw = await resp.text();
    const gate = isChallengeOrLoginHtml(raw, resp.url || '');
    if (gate === 'challenge') {
      throw new Error('Gemini 网页触发人机验证/异常流量检查，请在浏览器手动打开 gemini.google.com 完成后重试');
    }
    if (gate === 'login' || resp.status === 401 || resp.status === 403) {
      cachedSession = null;
      throw new Error('Gemini 网页凭证已失效，请重新更新 __Secure-1PSID / __Secure-1PSIDTS');
    }
    if (!resp.ok) {
      throw new Error(`Gemini 网页接口返回 HTTP ${resp.status}`);
    }
    const parsed = extractStreamGenerateReply(raw);
    if (!parsed.reply) {
      throw new Error('Gemini 网页未返回有效文本（可能凭证已过期或模型受限），请检查登录状态');
    }
    cachedConversationsAt = 0;
    return {
      conversationId: parsed.conversationId || conversationId,
      responseId: parsed.responseId || responseId,
      choiceId: parsed.choiceId || choiceId,
      reply: parsed.reply,
      thoughts: parsed.thoughts,
      quotaKind: 'gemini-web',
    };
  }

  return {
    readAuth,
    saveAuth,
    clearAuth,
    getStatus,
    ensureChatWorkspace,
    fetchSessionParams,
    listConversations,
    readConversation,
    listModels,
    sendDirectMessage,
  };
}
