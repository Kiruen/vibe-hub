import { WebSocket } from 'ws';
import { randomUUID } from 'node:crypto';

const transportError = () => new Error('T3 附件连接中断');

function rpc(socket, tag, payload, { timeoutMs = 12_000 } = {}) {
  const id = randomUUID();
  return new Promise((resolve, reject) => {
    const finish = (error, result) => {
      clearTimeout(timer);
      socket.off('message', receive);
      socket.off('close', lost);
      if (error) reject(error);
      else resolve(result);
    };
    const lost = () => finish(transportError());
    const receive = data => {
      let reply;
      try { reply = JSON.parse(data.toString()); }
      catch { return; }
      if (!reply || reply._tag !== 'Exit' || reply.requestId !== id) return;
      if (reply.exit?._tag === 'Success') finish(null, reply.exit.value);
      else {
        const detail = reply.exit?.cause?.failure?.message || reply.exit?.cause?.error?.message || '';
        const base = tag === 'orchestration.dispatchCommand'
          ? 'T3 拒绝了带附件的消息'
          : tag === 'attachments.createUploadUrl'
            ? 'T3 拒绝了附件上传请求'
            : `T3 拒绝了请求（${tag}）`;
        finish(new Error(detail ? `${base}: ${detail}` : base));
      }
    };
    const timer = setTimeout(lost, timeoutMs);
    socket.on('message', receive);
    socket.once('close', lost);
    socket.send(JSON.stringify({ _tag: 'Request', id, tag, payload, headers: [] }),
      error => { if (error) lost(); });
  });
}

async function withT3Socket(cli, fn) {
  const getJson = async args => JSON.parse((await cli.run(args, { timeout: 5000 })).stdout);
  const { url } = await getJson(['mcp', 'url', '--json']);
  const origin = new URL(url);
  if (!['http:', 'https:'].includes(origin.protocol) ||
      !['127.0.0.1', 'localhost', '[::1]'].includes(origin.hostname)) {
    throw new Error('T3 连接需要本机服务地址');
  }
  const session = await getJson(['auth', 'session', 'issue',
    '--scope', 'orchestration:read', '--scope', 'orchestration:operate',
    '--ttl', '5m', '--label', 'VibeHub bridge', '--json']);
  let socket;
  try {
    const response = await fetch(new URL('/api/auth/websocket-ticket/rpc', origin), {
      method: 'POST', headers: { Authorization: `Bearer ${session.token}` },
      redirect: 'error', signal: AbortSignal.timeout(5000),
    });
    if (!response.ok) throw new Error('T3 拒绝了会话认证');
    const { ticket } = await response.json();
    const wsUrl = new URL('/ws', origin);
    wsUrl.protocol = origin.protocol === 'https:' ? 'wss:' : 'ws:';
    wsUrl.searchParams.set('wsTicket', ticket);
    wsUrl.searchParams.set('orchestrationProtocol', '2');
    socket = new WebSocket(wsUrl, { handshakeTimeout: 5000 });
    await new Promise((resolve, reject) => {
      const onErr = () => {
        socket.off('close', onClose);
        reject(transportError());
      };
      const onClose = () => {
        socket.off('error', onErr);
        reject(transportError());
      };
      socket.once('open', () => {
        socket.off('error', onErr);
        socket.off('close', onClose);
        resolve();
      });
      socket.once('error', onErr);
      socket.once('close', onClose);
    });
    socket.on('error', () => {});
    return await fn(socket, origin);
  } finally {
    socket?.close();
    // A short TTL still bounds the session if the revoke command cannot run.
    if (session?.sessionId) {
      void cli.run(['auth', 'session', 'revoke', session.sessionId], { timeout: 5000 }).catch(() => {});
    }
  }
}

export async function callT3Rpc(cli, tag, payload, { timeoutMs = 45_000 } = {}) {
  return withT3Socket(cli, async (socket) => {
    try {
      return await rpc(socket, tag, payload, { timeoutMs });
    } catch (error) {
      if (error.message === 'T3 附件连接中断') error.uncertain = true;
      throw error;
    }
  });
}

export async function dispatchT3Command(cli, command) {
  return withT3Socket(cli, async (socket) => {
    try {
      return await rpc(socket, 'orchestration.dispatchCommand', command);
    } catch (error) {
      if (error.message === 'T3 附件连接中断') error.uncertain = true;
      throw error;
    }
  });
}

export async function sendT3Attachments(cli, { threadId, messageId, text, attachments, newThread, dispatchMode }) {
  return withT3Socket(cli, async (socket, origin) => {
    // Each upload is independent. Dispatch only after every upload has succeeded.
    const refs = await Promise.all(attachments.map(async ({ kind, name, mime, bytes }) => {
      const meta = { type: kind === 'image' ? 'image' : 'file',
        name: name.trim().slice(0, 255) || 'attachment', mimeType: mime, sizeBytes: bytes.length };
      const { attachmentId, relativeUrl } = await rpc(socket, 'attachments.createUploadUrl', meta);
      const upload = new URL(relativeUrl, origin);
      if (upload.origin !== origin.origin) throw new Error('T3 返回了非本机附件地址');
      const result = await fetch(upload, {
        method: 'POST',
        headers: mime ? { 'Content-Type': mime } : undefined,
        body: bytes,
        redirect: 'error',
        signal: AbortSignal.timeout(12000),
      });
      if (!result.ok) throw new Error(`T3 附件上传失败（${result.status}）`);
      return { id: attachmentId, ...meta };
    }));
    try {
      if (newThread) {
        await rpc(socket, 'orchestration.dispatchCommand', {
          type: 'thread.create', commandId: `create-${messageId}`, threadId,
          projectId: newThread.id, title: newThread.title,
          modelSelection: newThread.modelSelection, runtimeMode: 'full-access',
          interactionMode: 'default', branch: null, worktreePath: null,
          createdBy: 'user', creationSource: 'mobile',
        });
      }
      return await rpc(socket, 'orchestration.dispatchCommand', {
        type: 'message.dispatch', commandId: messageId, messageId, threadId, text,
        attachments: refs, dispatchMode: dispatchMode || { type: 'queue_after_active' },
        createdBy: 'user', creationSource: 'mobile',
      });
    } catch (error) {
      if (error.message === 'T3 附件连接中断') error.uncertain = true;
      throw error;
    }
  });
}
