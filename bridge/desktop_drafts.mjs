import { statSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

const draftKey = 'composer-prompt-drafts-v2';

export function desktopDraftStore(settings) {
  const owner = settings['electron-renderer-content-owner'];
  const scoped = typeof owner === 'string' && owner
    ? settings[`electron-owner-atoms:${owner}`]?.[draftKey]
    : undefined;
  return scoped ?? settings['electron-persisted-atom-state']?.[draftKey];
}

export function desktopDraftText(store, threadId) {
  const doc = store?.[`local:${threadId}`]?.prompt?.document;
  if (doc?.type !== 'doc' || !Array.isArray(doc.content)) return null;

  const text = doc.content.map(block => {
    if (!Array.isArray(block?.content)) return '';
    return block.content.map(node => {
      if (node?.type === 'text' && typeof node.text === 'string') return node.text;
      if (node?.type === 'hardBreak') return '\n';
      if (node?.type !== 'atMention' && node?.type !== 'agentMention') return '';
      const label = node.attrs?.label ?? node.attrs?.displayName ?? node.attrs?.name;
      if (typeof label !== 'string' || !label) return '';
      return label.startsWith('@') ? label : `@${label}`;
    }).join('');
  }).join('\n');
  return text.trim() ? text : null;
}

// Undefined means this installation still uses JSON. A migrated store with
// no matching draft is authoritative, even if the old JSON has a copy.
export function readDesktopDraftFromDatabase(path, threadId) {
  try {
    statSync(path);
  } catch (error) {
    if (error.code === 'ENOENT') return undefined;
    throw error;
  }

  const db = new DatabaseSync(path, { readOnly: true, timeout: 1500 });
  try {
    const get = db.prepare('SELECT value FROM settings WHERE scope = ? AND key = ?');
    const ownerValue = get.get('global', 'electron-renderer-content-owner')?.value;
    let owner = null;
    if (ownerValue != null) {
      try { owner = JSON.parse(ownerValue); } catch {}
    }
    const scoped = typeof owner === 'string' && owner
      ? get.get(`electron-owner-atoms:${owner}`, draftKey)
      : undefined;
    const entry = scoped ?? get.get('atom', draftKey);
    if (!entry) return null;
    try {
      return desktopDraftText(JSON.parse(entry.value), threadId);
    } catch {
      return null;
    }
  } finally {
    db.close();
  }
}
