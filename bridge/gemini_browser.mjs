import { spawn } from 'node:child_process';
import { randomUUID, randomBytes, timingSafeEqual } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { WebSocketServer } from 'ws';

const extensionOrigin = /^chrome-extension:\/\/[a-p]{32}$/;
const blockedHeaders = new Set(['cookie', 'user-agent', 'origin', 'referer']);

export function createGeminiBrowser({ home, port, isLoopback }) {
  const pairingFile = join(home, 'gemini-browser-pairing');
  let activeSocket;
  let generation = 0;
  let lastLaunch = 0;
  const requests = new Map();
  const server = new WebSocketServer({ noServer: true, maxPayload: 24 * 1024 * 1024 });

  function pairingKey() {
    if (!existsSync(pairingFile)) {
      mkdirSync(home, { recursive: true });
      try {
        writeFileSync(pairingFile, randomBytes(32).toString('hex'), { mode: 0o600, flag: 'wx' });
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
      }
    }
    return readFileSync(pairingFile, 'utf8').trim();
  }

  function handleUpgrade(req, socket, head) {
    if (!isLoopback(req) || !extensionOrigin.test(String(req.headers.origin || ''))) {
      socket.destroy();
      return;
    }
    server.handleUpgrade(req, socket, head, (connection) => {
      const cutoff = setTimeout(() => connection.close(1008), 5000);
      connection.on('error', () => connection.terminate());
      connection.on('close', () => {
        clearTimeout(cutoff);
        if (activeSocket === connection) activeSocket = null;
        for (const pending of requests.values()) {
          if (pending.connection === connection) {
            pending.finish(new Error('Gemini 浏览器已断开，请在主机重新打开 Gemini'));
          }
        }
      });
      connection.on('message', (raw) => {
        let message;
        try { message = JSON.parse(raw.toString()); } catch { return; }
        if (!message || typeof message !== 'object') return;
        if (activeSocket !== connection) {
          let valid = false;
          if (/^[a-f0-9]{64}$/.test(String(message.key || '')) && existsSync(pairingFile)) {
            const stored = Buffer.from(pairingKey());
            const supplied = Buffer.from(message.key);
            valid = stored.length === supplied.length && timingSafeEqual(stored, supplied);
          }
          if (!valid) {
            connection.close(1008);
            return;
          }
          clearTimeout(cutoff);
          activeSocket?.close(1000, 'Replaced');
          activeSocket = connection;
          generation += 1;
          connection.send(JSON.stringify({ type: 'paired' }));
          return;
        }
        const pending = requests.get(message.id);
        if (!pending || pending.connection !== connection) return;
        if (message.error) {
          pending.finish(new Error(String(message.error).slice(0, 300)));
        } else if (typeof message.chunk === 'string') {
          pending.append(message.chunk);
        } else if (typeof message.status === 'number') {
          const body = pending.body();
          pending.finish(null, {
            ok: message.status >= 200 && message.status < 300,
            status: message.status,
            url: message.url,
            text: async () => body,
          });
        }
      });
    });
  }

  function status() {
    return { browserPaired: existsSync(pairingFile), browserConnected: activeSocket?.readyState === 1 };
  }

  function fetchInBrowser(url, init, timeoutMs) {
    init.signal?.throwIfAborted();
    const connection = activeSocket;
    if (connection?.readyState !== 1 || init.browserGeneration !== generation) {
      throw new Error('请在主机打开 Gemini 专用浏览器，并刷新 Gemini 聊天页');
    }
    const id = randomUUID();
    const headers = Object.fromEntries(Object.entries(init.headers || {})
      .filter(([name]) => !blockedHeaders.has(name.toLowerCase())));
    return new Promise((resolve, reject) => {
      let body = '';
      let lastProgressAt = 0;
      const finish = (error, result) => {
        clearTimeout(timer);
        requests.delete(id);
        init.signal?.removeEventListener('abort', abort);
        if (error) reject(error);
        else resolve(result);
      };
      const abort = () => {
        if (connection.readyState === 1) {
          connection.send(JSON.stringify({ id, type: 'cancel' }));
        }
        finish(init.signal.reason);
      };
      const timer = setTimeout(() => finish(new Error('Gemini 浏览器请求超时')), timeoutMs + 1000);
      init.signal?.addEventListener('abort', abort, { once: true });
      requests.set(id, {
        connection, finish, body: () => body,
        append(chunk) {
          if (body.length + chunk.length > 24 * 1024 * 1024) {
            finish(new Error('Gemini 网页响应过大'));
            return;
          }
          body += chunk;
          const now = Date.now();
          if (init.onChunk && now - lastProgressAt >= 100) {
            lastProgressAt = now;
            init.onChunk(body);
          }
        },
      });
      connection.send(JSON.stringify({
        id, url, method: init.method || 'GET', headers, body: init.body, timeoutMs,
      }), (error) => { if (error) finish(error); });
    });
  }

  async function launch() {
    if (Date.now() - lastLaunch < 5000) return;
    const candidates = [
      [process.env['ProgramFiles(x86)'], 'Microsoft', 'Edge'],
      [process.env.ProgramFiles, 'Microsoft', 'Edge'],
      [process.env.ProgramFiles, 'Google', 'Chrome'],
      [process.env.LOCALAPPDATA, 'Google', 'Chrome'],
    ].filter(([root]) => root).map(([root, vendor, browser]) =>
      join(root, vendor, browser, 'Application', browser === 'Edge' ? 'msedge.exe' : 'chrome.exe'));
    const binary = candidates.find(existsSync);
    if (!binary) throw new Error('主机需要安装 Edge 或 Chrome');
    lastLaunch = Date.now();
    await new Promise((resolve, reject) => {
      const child = spawn(binary, [
        `--user-data-dir=${join(home, 'gemini-browser-profile')}`,
        '--no-first-run', 'https://gemini.google.com/app',
      ], { detached: true, stdio: 'ignore' });
      child.once('error', () => reject(new Error('无法打开主机上的 Gemini 浏览器')));
      child.once('spawn', () => {
        child.unref();
        resolve();
      });
    });
  }

  return {
    handleUpgrade, status, fetchInBrowser, launch,
    generation: () => activeSocket?.readyState === 1 ? generation : null,
    pairingCode: () => `${port}.${pairingKey()}`,
  };
}
