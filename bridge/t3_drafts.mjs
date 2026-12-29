import { copyFile, mkdtemp, readdir, rm, stat } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';

const draftStorageKey = 't3code:composer-drafts:v1';
const appConfig = process.env.APPDATA || process.env.XDG_CONFIG_HOME || join(
  homedir(), process.platform === 'darwin' ? 'Library/Application Support' : '.config',
);
const defaultProfile = join(appConfig, 't3code-v2', 'Local Storage', 'leveldb');

export function t3DraftText(data, threadId) {
  const entries = Object.entries(data?.state?.draftsByThreadKey ?? {});
  const matches = entries.filter(([key]) => key.slice(key.indexOf(':') + 1) === threadId);
  if (matches.length !== 1) return null;
  const prompt = matches[0][1]?.prompt;
  return typeof prompt === 'string' && prompt.trim() ? prompt : null;
}

async function filesWithVersions(source) {
  const files = (await readdir(source)).filter(name => /^(CURRENT|MANIFEST-\d+|\d+\.(?:ldb|sst|log))$/.test(name)).sort();
  return Promise.all(files.map(async name => {
    const { size, mtimeMs } = await stat(join(source, name));
    return { name, size, mtimeMs };
  }));
}

export async function readT3DesktopDraft(threadId, source = process.env.VIBEHUB_T3_LOCAL_STORAGE || defaultProfile) {
  const snapshot = await mkdtemp(join(tmpdir(), 'vibehub-t3-drafts-'));
  try {
    // Read a private snapshot. Opening the live database would compete with Chromium's lock.
    const before = await filesWithVersions(source);
    const totalBytes = before.reduce((sum, f) => sum + (f.size || 0), 0);
    if (totalBytes > 256 * 1024 * 1024) throw new Error('T3 本地存储超出快照上限');
    await Promise.all(before.map(({ name }) => copyFile(join(source, name), join(snapshot, name))));
    if (JSON.stringify(before) !== JSON.stringify(await filesWithVersions(source))) {
      throw new Error('T3 正在保存草稿，请重试');
    }
    const { ClassicLevel } = await import('classic-level');
    const db = new ClassicLevel(snapshot, { createIfMissing: false, keyEncoding: 'buffer', valueEncoding: 'buffer' });
    try {
      for await (const key of db.keys()) {
        const storageKey = key.toString('utf8');
        if (!storageKey.startsWith('_t3code://') || !storageKey.endsWith(`\0\x01${draftStorageKey}`)) continue;
        const raw = await db.get(key);
        if (raw?.[0] !== 0 && raw?.[0] !== 1) throw new Error('不支持的 T3 草稿编码');
        const payload = raw.subarray(1);
        if (raw[0] === 0 && payload.length % 2 !== 0) throw new Error('T3 草稿 UTF-16LE 数据长度异常');
        const json = payload.toString(raw[0] === 0 ? 'utf16le' : 'latin1');
        return t3DraftText(JSON.parse(json), threadId);
      }
      return null;
    } finally {
      await db.close();
    }
  } finally {
    try {
      await rm(snapshot, { recursive: true, force: true });
    } catch {}
  }
}
