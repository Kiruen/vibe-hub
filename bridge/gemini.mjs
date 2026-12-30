import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import https from 'node:https';
import { join } from 'node:path';
import { StringDecoder } from 'node:string_decoder';
import { randomUUID } from 'node:crypto';

const GEMINI_BASE = 'https://gemini.google.com';
const GEMINI_APP_URL = `${GEMINI_BASE}/app`;
const GEMINI_BATCH_URL = `${GEMINI_BASE}/_/BardChatUi/data/batchexecute`;
const GEMINI_STREAM_URL = `${GEMINI_BASE}/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate`;
const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const DEFAULT_MODEL = { slug: 'gemini-web-default', name: 'Gemini 自动', efforts: [] };
const KNOWN_MODELS = [
  { slug: 'gemini-web-helium', name: 'Gemini Helium' },
  { slug: 'gemini-web-neon', name: 'Gemini Neon' },
  { slug: 'gemini-web-carbon', name: 'Gemini Carbon' },
];
export const GEMINI_WEB_MODELS = [DEFAULT_MODEL, ...KNOWN_MODELS.map((model) => ({
  ...model, efforts: [], available: false, description: '等待确认账号权限',
}))];
const LEGACY_MODELS = {
  'gemini-web-flash': 'gemini-web-helium',
  'gemini-web-thinking': 'gemini-web-neon',
  'gemini-web-pro': 'gemini-web-neon',
};

export function parseGeminiWebModels(raw) {
  const account = parseWrbFrames(raw).find((frame) => frame.rpcId === 'otAQ7b')?.data;
  if (!Array.isArray(account?.[15]) || !account[15].length) {
    throw new Error('Google 暂未返回此账号的 Gemini 网页模型');
  }
  const tiers = Array.isArray(account[16]) ? account[16] : [];
  const capabilities = Array.isArray(account[17]) ? account[17] : [];
  const capacity = tiers.includes(21) ? [null, 1] : tiers.includes(22) ? [null, 2]
    : [capabilities.includes(115) ? 4 : tiers.includes(16) || capabilities.includes(106) ? 3
      : tiers.includes(8) || capabilities.includes(19) ? 2 : 1, null];
  const catalog = new Map();
  for (const model of account[15]) {
    if (!Array.isArray(model)) continue;
    const [id, category] = model;
    if (!/^[a-z0-9_-]{1,64}$/i.test(String(id || ''))) continue;
    if (typeof category !== 'string' || !category.trim()) continue;
    const label = String(model[19] || category).trim();
    if (/^auto$/i.test(category) || /^auto$/i.test(label)) continue;
    const known = KNOWN_MODELS.find((entry) =>
      new RegExp(`\\b${entry.name.split(' ').at(-1)}\\b`, 'i').test(`${category} ${label}`));
    const number = Number.isInteger(model[17]) ? model[17] : model[9];
    if (!Number.isInteger(number)) continue;
    const slug = known?.slug || `gemini-web-model-${id}`;
    catalog.set(slug, {
      slug, name: known?.name || label, efforts: [], available: true,
      number, id, capacity,
    });
  }
  return catalog;
}

/**
 * Parse either explicit psid/psidts fields or a raw Cookie header string.
 * Never logs or echoes full cookie values.
 */
export function parseGeminiCookieInput({ cookieHeader = '', psid = '', psidts = '' } = {}) {
  let outPsid = String(psid || '').trim();
  let outPsidts = String(psidts || '').trim();
  const raw = String(cookieHeader || '')
    .replace(/[\r\n]+/g, ' ')
    .trim()
    .replace(/^cookie:\s*/i, '');
  const keptPairs = [];
  const seenKeys = new Set();
  if (raw) {
    for (const part of raw.split(';')) {
      const idx = part.indexOf('=');
      if (idx <= 0) continue;
      const k = part.slice(0, idx).trim();
      const v = part.slice(idx + 1).trim();
      if (!k || !v) continue;
      if (k === '__Secure-1PSID' && !outPsid) outPsid = v;
      if (k === '__Secure-1PSIDTS' && !outPsidts) outPsidts = v;
      if (!seenKeys.has(k)) {
        seenKeys.add(k);
        keptPairs.push(`${k}=${v}`);
      }
    }
  }
  return {
    psid: outPsid,
    psidts: outPsidts,
    cookieHeader: keptPairs.length >= 2 ? keptPairs.join('; ') : '',
  };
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
export function createGeminiWebModule(codexHome, { fetchImpl = fetch, browser = null } = {}) {
  const authPath = join(codexHome, 'gemini-auth.json');
  let cachedSession = null;
  let cachedSessionAt = 0;
  let cachedConversations = [];
  let cachedConversationsAt = 0;
  let modelCatalog = null;
  let modelCatalogAt = 0;
  let loginRequired = false;
  let sessionSource = null;
  let reqCounter = 100000 + Math.floor(Math.random() * 800000);

  function resetSession() {
    cachedSession = null;
    cachedSessionAt = 0;
    cachedConversations = [];
    cachedConversationsAt = 0;
    modelCatalog = null;
    modelCatalogAt = 0;
    loginRequired = false;
  }

  function activeAuth() {
    const browserGeneration = browser?.generation();
    const source = browserGeneration != null ? browserGeneration : 'cookie';
    if (sessionSource !== source) {
      sessionSource = source;
      resetSession();
    }
    return browserGeneration != null ? { source: 'browser', browserGeneration } : readAuth();
  }

  function readAuth() {
    const envPsid = String(process.env.GEMINI_PSID || '').trim();
    const envPsidts = String(process.env.GEMINI_PSIDTS || '').trim();
    try {
      if (existsSync(authPath)) {
        const raw = JSON.parse(readFileSync(authPath, 'utf8'));
        const psid = String(raw?.psid || envPsid || '').trim();
        const psidts = String(raw?.psidts || envPsidts || '').trim();
        const cookieHeader = String(raw?.cookieHeader || '').trim();
        const accountLabel = String(raw?.accountLabel || '').trim();
        const modelHeaders = raw?.modelHeaders && typeof raw.modelHeaders === 'object'
          ? raw.modelHeaders
          : {};
        if (psid) {
          return {
            psid,
            psidts,
            cookieHeader,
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
      cookieHeader: parsed.cookieHeader || (existing?.psid === parsed.psid ? (existing.cookieHeader || '') : ''),
      accountLabel: String(accountLabel || existing?.accountLabel || '').trim().slice(0, 60),
      modelHeaders: modelHeaders && typeof modelHeaders === 'object'
        ? modelHeaders
        : (existing?.modelHeaders || {}),
      updatedAt: Date.now(),
    };
    mkdirSync(codexHome, { recursive: true });
    writeFileSync(authPath, JSON.stringify(next, null, 2), { encoding: 'utf8', mode: 0o600 });
    resetSession();
    return getStatus();
  }

  function clearAuth() {
    try {
      if (existsSync(authPath)) rmSync(authPath, { force: true });
    } catch {}
    resetSession();
    return getStatus();
  }

  function getStatus() {
    const auth = readAuth();
    const browserStatus = browser?.status() || {};
    return {
      ...browserStatus,
      configured: Boolean(auth?.psid || browserStatus.browserConnected),
      loginRequired,
      hasPsidts: Boolean(auth?.psidts),
      hasFullCookie: Boolean(auth?.cookieHeader),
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
    if (auth?.source === 'browser') return '';
    if (auth?.cookieHeader) return auth.cookieHeader;
    const parts = [`__Secure-1PSID=${auth.psid}`];
    if (auth.psidts) parts.push(`__Secure-1PSIDTS=${auth.psidts}`);
    return parts.join('; ');
  }

  function mergeSetCookies(auth, setCookieHeaders) {
    if (!auth || !Array.isArray(setCookieHeaders) || setCookieHeaders.length === 0) return false;
    const jar = new Map();
    if (auth.cookieHeader) {
      for (const part of auth.cookieHeader.split(';')) {
        const idx = part.indexOf('=');
        if (idx <= 0) continue;
        const k = part.slice(0, idx).trim();
        const v = part.slice(idx + 1).trim();
        if (k && v) jar.set(k, v);
      }
    } else if (auth.psid) {
      jar.set('__Secure-1PSID', auth.psid);
      if (auth.psidts) jar.set('__Secure-1PSIDTS', auth.psidts);
    }

    let changed = false;
    for (const rawCookie of setCookieHeaders) {
      const firstPart = String(rawCookie || '').split(';')[0] || '';
      const eq = firstPart.indexOf('=');
      if (eq <= 0) continue;
      const name = firstPart.slice(0, eq).trim();
      const value = firstPart.slice(eq + 1).trim();
      if (!name || !value || value.toLowerCase() === 'deleted' || value === 'EXPIRED') continue;
      if (/max-age\s*=\s*0\b/i.test(String(rawCookie || ''))) continue;
      if (jar.get(name) !== value) {
        jar.set(name, value);
        changed = true;
      }
    }
    if (!changed) return false;

    const nextCookieHeader = [...jar.entries()].map(([k, v]) => `${k}=${v}`).join('; ');
    const nextPsid = jar.get('__Secure-1PSID') || auth.psid;
    const nextPsidts = jar.get('__Secure-1PSIDTS') || auth.psidts;
    auth.cookieHeader = nextCookieHeader;
    auth.psid = nextPsid;
    auth.psidts = nextPsidts;
    try {
      if (auth.source === 'file' || existsSync(authPath)) {
        const next = {
          psid: nextPsid,
          psidts: nextPsidts,
          cookieHeader: nextCookieHeader,
          accountLabel: auth.accountLabel || '',
          modelHeaders: auth.modelHeaders || {},
          updatedAt: Date.now(),
        };
        mkdirSync(codexHome, { recursive: true });
        writeFileSync(authPath, JSON.stringify(next, null, 2), { encoding: 'utf8', mode: 0o600 });
      }
    } catch {}
    return true;
  }

  function nodeHttpsFetch(url, init = {}, timeoutMs = 15_000, hops = 0) {
    return new Promise((resolve, reject) => {
      const target = new URL(url);
      const method = init.method || 'GET';
      const bodyBuf = init.body != null
        ? (Buffer.isBuffer(init.body) ? init.body : Buffer.from(String(init.body), 'utf8'))
        : null;
      const headers = { ...(init.headers || {}) };
      if (bodyBuf && !headers['Content-Length'] && !headers['content-length']) {
        headers['Content-Length'] = bodyBuf.length;
      }
      const req = https.request(target, {
        method,
        maxHeaderSize: 131072,
        headers,
        timeout: timeoutMs,
        signal: init.signal,
      }, (res) => {
        const status = res.statusCode || 0;
        const setCookies = Array.isArray(res.headers['set-cookie']) ? res.headers['set-cookie'] : [];
        if (status >= 200 && status < 300 &&
            typeof init.onSetCookies === 'function' && setCookies.length > 0) {
          try { init.onSetCookies(setCookies); } catch {}
        }
        const loc = res.headers.location;
        if (init.redirect !== 'manual' && status >= 300 && status < 400 && loc && hops < 5) {
          res.resume();
          const nextUrl = new URL(loc, target);
          if (nextUrl.origin !== target.origin) {
            resolve({ ok: false, status, url: nextUrl.href, text: async () => '' });
            return;
          }
          resolve(nodeHttpsFetch(nextUrl.href, { ...init, method: 'GET', body: undefined }, timeoutMs, hops + 1));
          return;
        }
        const chunks = [];
        const decoder = typeof init.onChunk === 'function' ? new StringDecoder('utf8') : null;
        let streamedText = '';
        let lastChunkEmitAt = 0;
        res.on('data', (chunk) => {
          chunks.push(chunk);
          if (decoder) {
            streamedText += decoder.write(chunk);
            const now = Date.now();
            if (now - lastChunkEmitAt >= 100) {
              lastChunkEmitAt = now;
              try { init.onChunk(streamedText); } catch {}
            }
          }
        });
        res.on('end', () => {
          const textBody = Buffer.concat(chunks).toString('utf8');
          if (decoder) {
            streamedText += decoder.end();
            try { init.onChunk(textBody); } catch {}
          }
          resolve({
            ok: status >= 200 && status < 300,
            status,
            url: target.toString(),
            setCookies,
            text: async () => textBody,
          });
        });
      });
      req.on('timeout', () => {
        req.destroy(new Error(`请求 Gemini 网页超时 (${timeoutMs}ms)`));
      });
      req.on('error', reject);
      if (bodyBuf) req.write(bodyBuf);
      req.end();
    });
  }

  async function fetchWithTimeout(url, init, timeoutMs = 15_000) {
    if (init.browserGeneration != null) return browser.fetchInBrowser(url, init, timeoutMs);
    if (fetchImpl !== fetch) {
      const ac = new AbortController();
      const timer = setTimeout(() => ac.abort(), timeoutMs);
      try {
        const signal = init.signal ? AbortSignal.any([ac.signal, init.signal]) : ac.signal;
        const resp = await fetchImpl(url, { ...init, signal });
        if (typeof init?.onSetCookies === 'function') {
          const sc = resp.headers?.getSetCookie?.() || [];
          if (sc.length > 0) {
            try { init.onSetCookies(sc); } catch {}
          }
        }
        return resp;
      } finally {
        clearTimeout(timer);
      }
    }
    return nodeHttpsFetch(url, init, timeoutMs);
  }

  async function fetchSessionParams(force = false) {
    const auth = activeAuth();
    if (!auth) {
      throw new Error('Gemini 网页尚未连接，请在聊天页打开主机上的专用浏览器登录');
    }
    if (!force && cachedSession && Date.now() - cachedSessionAt < 15 * 60_000) {
      return { auth, session: cachedSession };
    }
    const resp = await fetchWithTimeout(
      GEMINI_APP_URL,
      {
        browserGeneration: auth.browserGeneration,
        headers: {
          Cookie: buildCookieHeader(auth),
          'User-Agent': DEFAULT_UA,
          Accept: 'text/html,application/xhtml+xml',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        },
        redirect: 'follow',
        onSetCookies: (sc) => mergeSetCookies(auth, sc),
      },
      15_000,
    );
    const html = await resp.text();
    const gate = isChallengeOrLoginHtml(html, resp.url || GEMINI_APP_URL);
    if (gate === 'challenge') {
      throw new Error('Gemini 网页触发人机验证/异常流量检查，请在浏览器手动打开 gemini.google.com 完成后重试');
    }
    if (gate === 'login' || resp.status === 401 || resp.status === 403) {
      loginRequired = true;
      throw new Error('Gemini 网页登录已过期，请在主机的专用浏览器中重新登录 Google');
    }
    if (!resp.ok) {
      throw new Error(
        `连接 Gemini 网页失败 (HTTP ${resp.status})`,
      );
    }
    const tokens = extractSessionTokens(html);
    if (!tokens.at) {
      throw new Error('无法从 Gemini 网页获取会话令牌（SNlM0e），请确认凭证有效且可访问 gemini.google.com');
    }
    cachedSession = tokens;
    cachedSessionAt = Date.now();
    loginRequired = false;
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
      hl: rpcId === 'otAQ7b' ? 'en' : 'zh-CN',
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
        browserGeneration: auth.browserGeneration,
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
        onSetCookies: (sc) => mergeSetCookies(auth, sc),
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
      loginRequired = true;
      throw new Error('Gemini 网页登录已过期，请在主机的专用浏览器中重新登录 Google');
    }
    if (!resp.ok) {
      throw new Error(`Gemini 网页接口异常 (HTTP ${resp.status})`);
    }
    return raw;
  }

  async function listConversations(force = false) {
    if (!activeAuth()) return [];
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

  async function loadModelCatalog(force = false) {
    if (!activeAuth()) return null;
    if (!force && modelCatalog && Date.now() - modelCatalogAt < 60_000) return modelCatalog;
    const raw = await callBatchExecute('otAQ7b', []);
    modelCatalog = parseGeminiWebModels(raw);
    modelCatalogAt = Date.now();
    return modelCatalog;
  }

  async function listModels(force = false) {
    let catalog;
    try { catalog = await loadModelCatalog(force); } catch { return GEMINI_WEB_MODELS; }
    if (!catalog) return GEMINI_WEB_MODELS;
    return [
      DEFAULT_MODEL,
      ...KNOWN_MODELS.map((model) => catalog.has(model.slug)
        ? { ...model, efforts: [], available: true }
        : { ...model, efforts: [], available: false, description: '当前网页账号未开放' }),
      ...[...catalog.values()].filter((model) => !KNOWN_MODELS.some((known) => known.slug === model.slug))
        .map(({ slug, name, efforts, available }) => ({ slug, name, efforts, available })),
    ];
  }

  async function sendDirectMessage({
    conversationId = '',
    responseId = '',
    choiceId = '',
    model = '',
    text = '',
    onDelta = null,
    signal,
  } = {}) {
    const prompt = String(text || '').trim();
    if (!prompt) throw new Error('消息内容不能为空');
    const { auth, session } = await fetchSessionParams(false);
    signal?.throwIfAborted();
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
    } else if (model && model !== DEFAULT_MODEL.slug) {
      const catalog = await loadModelCatalog();
      signal?.throwIfAborted();
      const selected = catalog?.get(LEGACY_MODELS[model] || model);
      if (!selected) throw new Error('当前 Gemini 网页账号没有这个模型，请刷新模型列表或选择 Gemini 自动');
      const sessionId = randomUUID().toUpperCase();
      inner[6] = [1];
      inner[7] = 1;
      inner[10] = 1;
      inner[11] = 0;
      inner[17] = [[0]];
      inner[18] = 0;
      inner[27] = 1;
      inner[30] = [4];
      inner[41] = [1];
      inner[79] = selected.number;
      inner[80] = 0;
      headers['x-goog-ext-525001261-jspb'] = JSON.stringify([
        1, null, null, null, selected.id, null, null, 0, [4, 5, 6, 8],
        null, null, ...selected.capacity, null, selected.number, 1, sessionId,
      ]);
      headers['x-goog-ext-73010989-jspb'] = '[0]';
      headers['x-goog-ext-73010990-jspb'] = '[0,0,0]';
    }
    const body = new URLSearchParams({
      'f.req': JSON.stringify([null, JSON.stringify(inner)]),
      at: session.at,
    });

    let lastEmittedReply = '';
    let lastEmittedThoughts = '';
    const emitProgress = (buf) => {
      if (typeof onDelta !== 'function') return;
      const p = extractStreamGenerateReply(buf);
      const replyAdvanced = p.reply && p.reply.length > lastEmittedReply.length;
      const thoughtsAdvanced = p.thoughts && p.thoughts.length > lastEmittedThoughts.length;
      if (!replyAdvanced && !thoughtsAdvanced && !p.conversationId) return;
      const delta = replyAdvanced && p.reply.startsWith(lastEmittedReply)
        ? p.reply.slice(lastEmittedReply.length)
        : (replyAdvanced ? p.reply : '');
      const thoughtDelta = thoughtsAdvanced && p.thoughts.startsWith(lastEmittedThoughts)
        ? p.thoughts.slice(lastEmittedThoughts.length)
        : (thoughtsAdvanced ? p.thoughts : '');
      if (replyAdvanced) lastEmittedReply = p.reply;
      if (thoughtsAdvanced) lastEmittedThoughts = p.thoughts;
      try {
        onDelta({
          conversationId: p.conversationId || conversationId,
          responseId: p.responseId || responseId,
          choiceId: p.choiceId || choiceId,
          reply: lastEmittedReply,
          delta,
          thoughts: lastEmittedThoughts,
          thoughtDelta,
        });
      } catch {}
    };

    const resp = await fetchWithTimeout(
      `${GEMINI_STREAM_URL}?${qs.toString()}`,
      {
        browserGeneration: auth.browserGeneration,
        method: 'POST',
        headers,
        body: body.toString(),
        onSetCookies: (sc) => mergeSetCookies(auth, sc),
        onChunk: emitProgress,
        signal,
      },
      90_000,
    );
    const raw = await resp.text();
    signal?.throwIfAborted();
    const gate = isChallengeOrLoginHtml(raw, resp.url || '');
    if (gate === 'challenge') {
      throw new Error('Gemini 网页触发人机验证/异常流量检查，请在浏览器手动打开 gemini.google.com 完成后重试');
    }
    if (gate === 'login' || resp.status === 401 || resp.status === 403) {
      cachedSession = null;
      loginRequired = true;
      throw new Error('Gemini 网页登录已过期，请在主机的专用浏览器中重新登录 Google');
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
