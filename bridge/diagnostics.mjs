import { appendFileSync, existsSync, mkdirSync, renameSync, rmSync, statSync } from 'node:fs';
import { join } from 'node:path';

const identifier = value => typeof value === 'string' && /^[a-zA-Z0-9_:.-]{1,160}$/.test(value) ? value : undefined;

export function createDiagnostics(dir, { maxBytes = 2 * 1024 * 1024, backups = 3 } = {}) {
  const path = join(dir, 'vibe-hub-diagnostics.jsonl');
  function record(event, info = {}) {
    // Allow-list fields explicitly; never write user text, attachments, URLs
    // or raw error messages into the operational log.
    const row = {
      at: new Date().toISOString(),
      event: identifier(event),
      threadId: identifier(info.threadId),
      messageId: identifier(info.messageId),
      queueId: identifier(info.queueId),
      method: identifier(info.method),
      result: identifier(info.result),
      transport: identifier(info.transport),
      errorCode: Number.isInteger(info.errorCode) ? info.errorCode : undefined,
      elapsedMs: Number.isFinite(info.elapsedMs) ? Math.max(0, Math.round(info.elapsedMs)) : undefined,
      attachments: Number.isInteger(info.attachments) ? info.attachments : undefined,
    };
    try {
      mkdirSync(dir, {recursive: true});
      if (existsSync(path) && statSync(path).size >= maxBytes) {
        if (existsSync(path + '.' + backups)) rmSync(path + '.' + backups);
        for (let index = backups - 1; index >= 1; index--) {
          if (existsSync(path + '.' + index)) renameSync(path + '.' + index, path + '.' + (index + 1));
        }
        renameSync(path, path + '.1');
      }
      appendFileSync(path, JSON.stringify(row) + '\n', 'utf8');
    } catch {
      // A logging failure must not affect delivery of a user message.
    }
  }
  return { record, path };
}
