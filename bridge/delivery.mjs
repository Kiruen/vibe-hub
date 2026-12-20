import { createHash } from 'node:crypto';
import { RpcError } from './rpc.mjs';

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

export async function steer(app, params, turnId, refresh) {
  try {
    await app.call('turn/steer', { ...params, expectedTurnId: turnId });
    return { threadId: params.threadId, delivery: 'steered' };
  } catch (err) {
    if (!(err instanceof RpcError)) throw err;
    if (/no active turn|turn.*(?:mismatch|not found|not active|completed)|expected.*turn/i.test(err.message)) {
      const current = refresh();
      if (!current) return null;
      if (current !== turnId) {
        await app.call('turn/steer', { ...params, expectedTurnId: current });
        return { threadId: params.threadId, delivery: 'steered' };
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
  const signature = createHash('sha256').update(JSON.stringify(params)).digest('hex');
  const old = messages.get(id);
  if (old && old.expires > Date.now()) {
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
