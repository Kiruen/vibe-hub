import { createHash } from 'node:crypto';
import { RpcError } from './rpc.mjs';
import { toMobileItem } from './presentation.mjs';

export function answersFor(questions, answers) {
  if (!questions?.length) throw new Error('问题已失效');
  return { answers: Object.fromEntries(questions.map(({ id }) => {
    const value = answers?.[id];
    const list = typeof value === 'string' ? [value] : value?.answers;
    if (!Array.isArray(list) || !list.length || list.some(x => typeof x !== 'string' || !x.trim())) {
      throw new Error('请回答全部问题');
    }
    return [id, { answers: list }];
  })) };
}

function writerBusy(err) {
  return err instanceof RpcError &&
    /active writer|already (?:running|active|loaded)|another (?:writer|process)|write lease|thread .*locked/i.test(err.message);
}

async function queue(app, {threadId, input, clientUserMessageId}) {
  const result = await app.call('thread/queue/add', {threadId, input, clientUserMessageId});
  return {threadId, delivery: 'queued', queueId: result?.queuedSubmission?.id};
}

export async function listQueuedItems(app, threadId, allowMediaPath) {
  const items = [];
  let cursor = null;
  // Bound the number of RPCs and avoid looping on a repeated cursor.
  const seen = new Set();
  do {
    const result = await app.call('thread/queue/list', {threadId, cursor, limit: 100}, 5000);
    for (const submission of result.data ?? []) {
      if (!submission.id || !Array.isArray(submission.input)) continue;
      const item = toMobileItem({
        type: 'userMessage', id: 'queue-' + submission.id,
        clientId: submission.clientUserMessageId, content: submission.input,
      }, 'queued', allowMediaPath);
      if (item) items.push(item);
    }
    cursor = result.nextCursor;
    if (!cursor || seen.has(cursor)) break;
    seen.add(cursor);
  } while (seen.size < 10);
  return items;
}

export async function startQueuedItem(app, threadId, queuedSubmissionId, onWriterBusy) {
  if (typeof queuedSubmissionId !== 'string' || !queuedSubmissionId.trim() || queuedSubmissionId.length > 128) {
    throw new Error('缺少要继续的排队消息');
  }
  const params = { threadId, queuedSubmissionId };
  const busy = () => {
    if (onWriterBusy) return onWriterBusy(params);
    throw new Error('桌面 Codex 正占用此会话。可在桌面查看当前回复，空闲后继续这条队列。');
  };
  try {
    return await app.call('thread/queue/start', params);
  } catch (error) {
    if (writerBusy(error)) return busy();
    if (!(error instanceof RpcError) ||
        !/resume the thread before starting|thread not (?:found|loaded)/i.test(error.message)) throw error;
  }
  try {
    await app.call('thread/resume', {threadId, excludeTurns: true});
  } catch (error) {
    if (writerBusy(error)) return busy();
    throw error;
  }
  try {
    return await app.call('thread/queue/start', params);
  } catch (error) {
    if (writerBusy(error)) return busy();
    throw error;
  }
}

export async function resumeOrQueue(app, params) {
  try {
    await app.call('thread/resume', {threadId: params.threadId, excludeTurns: true});
    return null;
  } catch (err) {
    if (!writerBusy(err)) throw err;
    return queue(app, params);
  }
}

export async function startOrQueue(app, params, newThread) {
  try {
    return await app.call('turn/start', params);
  } catch (err) {
    if (newThread || !writerBusy(err)) throw err;
    return queue(app, params);
  }
}

export async function steer(app, params, turnId, refresh) {
  try {
    await app.call('turn/steer', { ...params, expectedTurnId: turnId });
    return { threadId: params.threadId, delivery: 'steered' };
  } catch (err) {
    if (!(err instanceof RpcError)) throw err;
    if (writerBusy(err)) return queue(app, params);
    // An unloaded thread and a desktop-owned thread both report "thread not found".
    // Try resume first; only a confirmed conflicting writer should force a queue.
    if (/thread not found|thread .*not loaded/i.test(err.message)) return null;
    if (/no active turn|turn.*(?:mismatch|not found|not active|completed)|expected.*turn/i.test(err.message)) {
      const current = refresh();
      if (!current) return null;
      if (current !== turnId) {
        return steer(app, params, current, () => current);
      }
    }
    throw new Error('未插入，未排队。请检查桌面端待回答的问题或会话占用：' + err.message);
  }
}

export function validateUploads(files = []) {
  if (!Array.isArray(files) || files.length > 10) throw new Error('最多发送 10 个附件');
  for (const file of files) {
    const data = file?.dataBase64;
    if (typeof data !== 'string' || !data || data.length % 4 || /[^A-Za-z0-9+/=]/.test(data) ||
        /=/.test(data.slice(0, -2)) || /=.$/.test(data) && !data.endsWith('==')) {
      throw new Error('附件内容为空或损坏');
    }
    if (Buffer.byteLength(data, 'base64') > 15 * 1024 * 1024) throw new Error('附件超过 15MB');
  }
  return files;
}

export function once(messages, id, params, send) {
  const now = Date.now();
  if (messages.size > 500) {
    for (const [k, v] of messages) {
      if (v.expires < now) messages.delete(k);
    }
    while (messages.size > 1000) {
      messages.delete(messages.keys().next().value);
    }
  }
  const signature = createHash('sha256').update(JSON.stringify(params)).digest('hex');
  const old = messages.get(id);
  if (old && old.expires > now) {
    if (old.signature !== signature) throw new Error('消息标识重复');
    return old.result;
  }
  const entry = { signature, expires: Infinity };
  entry.result = Promise.resolve().then(send).catch(error => {
    if (!error.uncertain) messages.delete(id);
    throw error;
  }).finally(() => { entry.expires = Date.now() + 600000; });
  messages.set(id, entry);
  return entry.result;
}
