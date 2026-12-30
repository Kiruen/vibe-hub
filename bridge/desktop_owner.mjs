import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { WebSocket } from 'ws';
import { RpcError } from './rpc.mjs';

export function ownerManifest(home) {
  return join(home, 'vibe-hub-desktop-owner.json');
}

// Read only the local owner's endpoint. A stale manifest cannot cause a
// message to be sent to an external server.
export function readDesktopOwner(home) {
  try {
    const value = JSON.parse(readFileSync(ownerManifest(home), 'utf8'));
    const url = new URL(value.url);
    if (url.protocol !== 'ws:' || url.hostname !== '127.0.0.1' ||
        !url.port || url.pathname !== '/' || url.username || url.password || url.search || url.hash ||
        !Number.isSafeInteger(value.pid) || value.pid <= 0 ||
        typeof value.token !== 'string' || !/^[a-f0-9]{64}$/.test(value.token)) return null;
    try {
      process.kill(value.pid, 0);
    } catch (err) {
      if (err?.code !== 'EPERM') return null;
    }
    return { url: url.href, token: value.token, activeTurns: value.activeTurns ?? {} };
  } catch {
    return null;
  }
}

export async function connectDesktopOwner(endpoint) {
  const socket = new WebSocket(endpoint.url, {
    headers: { Authorization: 'Bearer ' + endpoint.token },
    handshakeTimeout: 2000,
    perMessageDeflate: false,
  });
  const pending = new Map();
  let sequence = 0;
  function disconnected() {
    for (const request of pending.values()) {
      clearTimeout(request.timer);
      request.reject(Object.assign(new Error('桌面连接中断，请核对插话状态'), { uncertain: true }));
    }
    pending.clear();
  }
  socket.on('close', disconnected);
  socket.on('error', disconnected);
  socket.on('message', raw => {
    let record;
    try { record = JSON.parse(raw.toString()); } catch { return; }
    if (record.method) return; // The desktop client owns approval requests.
    const request = pending.get(record.id);
    if (!request) return;
    pending.delete(record.id);
    clearTimeout(request.timer);
    if (record.error) request.reject(new RpcError(request.method, record.error));
    else request.resolve(record.result);
  });
  function call(method, params, timeout = 5000) {
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(Object.assign(new Error('桌面插话请求超时，请核对送达状态'), { uncertain: true }));
      }, timeout);
      pending.set(id, { method, resolve, reject, timer });
      const failed = error => {
        if (!error) return;
        clearTimeout(timer);
        pending.delete(id);
        reject(Object.assign(error, { uncertain: true }));
      };
      try { socket.send(JSON.stringify({ id, method, params }), failed); }
      catch (error) { failed(error); }
    });
  }
  try {
    await new Promise((resolve, reject) => {
      const onErr = (err) => { socket.off('close', onClose); reject(err); };
      const onClose = () => { socket.off('error', onErr); reject(new Error('桌面连接在握手期间关闭')); };
      socket.once('open', () => { socket.off('error', onErr); socket.off('close', onClose); resolve(); });
      socket.once('error', onErr);
      socket.once('close', onClose);
    });
    await call('initialize', {
      clientInfo: { name: 'vibe_hub_desktop_steer', title: 'VibeHub', version: '2.4.5' },
      capabilities: { experimentalApi: true },
    });
    try { socket.send(JSON.stringify({ method: 'initialized' })); } catch {}
    return { call, close: () => socket.terminate() };
  } catch (error) {
    socket.terminate();
    throw error;
  }
}

function gone(error) {
  return error instanceof RpcError &&
    /no active turn|not (?:loaded|active|found)|thread not found|turn.*(?:mismatch|completed)|expected.*turn/i.test(error.message);
}

// Only the writer can start its existing submission. Never reconstruct its input
// or replay a start whose acknowledgement may have been lost.
export async function startDesktopQueue(home, params, connect = connectDesktopOwner) {
  const endpoint = readDesktopOwner(home);
  if (!endpoint) return null;
  if (endpoint.activeTurns[params.threadId]) return { delivery: 'waiting' };
  let client;
  try {
    client = await connect(endpoint);
  } catch {
    return null;
  }
  try {
    const {thread} = await client.call('thread/read', { threadId: params.threadId, includeTurns: false });
    if (thread?.status?.type === 'active') return { delivery: 'waiting' };
    if (thread?.status?.type !== 'idle') return null;
    const {turn} = await client.call('thread/queue/start', params, 10000);
    return { turn, transport: 'desktop-owner' };
  } finally {
    client.close();
  }
}

export async function interruptDesktopTurn(home, threadId, turnHint, connect = connectDesktopOwner) {
  const endpoint = readDesktopOwner(home);
  if (!endpoint) return null;
  let client;
  try {
    client = await connect(endpoint);
  } catch {
    return null;
  }
  try {
    let turnId = endpoint.activeTurns[threadId];
    if (!turnId) {
      const { thread } = await client.call('thread/read', { threadId, includeTurns: true });
      if (thread?.status?.type !== 'active') return null;
      turnId = thread.turns?.findLast(turn => turn.status === 'inProgress')?.id;
    }
    if (!turnId || (turnHint && turnHint !== turnId)) return null;
    await client.call('turn/interrupt', { threadId, turnId }, 10000);
    return turnId;
  } catch (error) {
    if (gone(error)) return null;
    throw error;
  } finally {
    client.close();
  }
}

export async function steerDesktop(home, submission, turnHint, connect = connectDesktopOwner) {
  const endpoint = readDesktopOwner(home);
  if (!endpoint) return null;
  let client;
  try {
    client = await connect(endpoint);
  } catch {
    return null; // No mutation was sent to the desktop.
  }
  try {
    const ownerTurn = () => {
      const turn = readDesktopOwner(home)?.activeTurns?.[submission.threadId];
      return typeof turn === 'string' ? turn : null;
    };
    let turnId = ownerTurn() || turnHint;
    const refresh = async (previous) => {
      const latest = ownerTurn();
      if (latest && latest !== previous) return latest;
      const { thread: metadata } = await client.call('thread/read', { threadId: submission.threadId, includeTurns: false });
      if (metadata?.status?.type !== 'active') return null;
      const { thread } = await client.call('thread/read', { threadId: submission.threadId, includeTurns: true });
      if (thread?.status?.type !== 'active') return null;
      return thread.turns?.findLast(turn => turn.status === 'inProgress')?.id ?? null;
    };
    for (let attempt = 0; attempt < 2; attempt++) {
      if (!turnId) {
        try { turnId = await refresh(); } catch { return null; }
      }
      if (!turnId) return null;
      try {
        await client.call('turn/steer', { ...submission, expectedTurnId: turnId }, 10000);
        return { threadId: submission.threadId, delivery: 'steered', transport: 'desktop-owner' };
      } catch (error) {
        if (!gone(error)) throw error;
        const previous = turnId;
        try { turnId = await refresh(previous); } catch { return null; }
        if (!turnId || turnId === previous) return null;
      }
    }
    return null;
  } finally {
    client.close();
  }
}
