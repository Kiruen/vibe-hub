/**
 * Structured Context Handoff builder for cross-provider turns
 * (e.g. Codex <-> Antigravity within the same conversation thread).
 */
const escAttr = (v) => String(v ?? '').replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const escHandoffBody = (v) => String(v ?? '').replace(/<\/context_handoff\b/gi, '&lt;/context_handoff');

export function buildContextHandoff({
  fromProvider,
  toProvider,
  threadTitle,
  cwd,
  items = [],
  maxChars = 12000,
}) {
  const filesTouched = new Set();
  const turns = [];

  for (const item of items) {
    if (!item || typeof item !== 'object') continue;
    if (item.kind === 'fileChange' && Array.isArray(item.changes)) {
      for (const ch of item.changes) {
        if (ch?.path) filesTouched.add(String(ch.path));
      }
    } else if (item.kind === 'user' && item.text) {
      turns.push(`[User]: ${String(item.text).trim()}`);
    } else if (item.kind === 'assistant' && item.text) {
      const txt = String(item.text).trim();
      if (txt) turns.push(`[${item.provider || fromProvider}]: ${txt}`);
    }
  }

  // Keep the most recent turns within budget
  const recent = [];
  let used = 0;
  for (let i = turns.length - 1; i >= 0; i--) {
    const entry = turns[i].length > 2200 ? `${turns[i].slice(0, 2200)}…` : turns[i];
    if (used + entry.length > maxChars && recent.length >= 2) break;
    recent.unshift(entry);
    used += entry.length;
  }

  const lines = [
    `<context_handoff from="${escAttr(fromProvider)}" to="${escAttr(toProvider)}">`,
    `Thread: ${escHandoffBody(threadTitle || 'Untitled')}`,
    cwd ? `Workspace: ${escHandoffBody(cwd)}` : '',
    filesTouched.size
      ? `Modified Files: ${escHandoffBody([...filesTouched].slice(0, 25).join(', '))}`
      : '',
    '',
    'Recent conversation summary (take over seamlessly without asking the user to repeat context):',
    ...recent.map(escHandoffBody),
    '</context_handoff>',
  ].filter((l) => l !== undefined && l !== null);

  return lines.join('\n').trim();
}

const HANDOFF_BLOCK_RE = /^\s*<context_handoff\b[^>]*>[\s\S]*?<\/context_handoff>\s*(?:\[Current User Message\]:\s*)?/i;

/**
 * Strip an internal <context_handoff> prompt wrapper from user-facing text
 * across all harnesses (Codex, T3, Antigravity, Gemini, ChatGPT).
 */
export function stripContextHandoff(rawText) {
  if (typeof rawText !== 'string' || !rawText.includes('<context_handoff')) {
    return typeof rawText === 'string' ? rawText : '';
  }
  return rawText.replace(HANDOFF_BLOCK_RE, '').trim();
}

/**
 * Build a concise single-line timeline divider for cross-provider switches
 * instead of dumping the full prompt packet as a fake "thinking" card.
 */
export function buildHandoffSummaryLine({
  fromProvider = '',
  toProvider = '',
  model = '',
  handoffText = '',
  items = [],
} = {}) {
  const from = String(fromProvider || 'codex').trim();
  const to = String(toProvider || 'antigravity').trim();
  const route = model ? `${from} → ${to} (${model})` : `${from} → ${to}`;

  let turnCount = 0;
  let fileCount = 0;
  if (Array.isArray(items) && items.length > 0) {
    const files = new Set();
    for (const item of items) {
      if (!item || typeof item !== 'object') continue;
      if (item.kind === 'user' || item.kind === 'assistant') turnCount += 1;
      if (item.kind === 'fileChange' && Array.isArray(item.changes)) {
        for (const ch of item.changes) {
          if (ch?.path) files.add(String(ch.path));
        }
      }
    }
    fileCount = files.size;
  } else if (typeof handoffText === 'string' && handoffText) {
    const turnMatches = handoffText.match(/^\[[^\]]+\]:/gm);
    turnCount = turnMatches ? turnMatches.length : 0;
    const filesLine = handoffText.match(/^Modified Files:\s*(.+)$/m);
    if (filesLine?.[1]) {
      fileCount = filesLine[1].split(',').map((s) => s.trim()).filter(Boolean).length;
    }
  }

  const extras = [];
  if (turnCount > 0) extras.push(`${turnCount} 条上下文`);
  if (fileCount > 0) extras.push(`${fileCount} 个改动文件`);
  return extras.length
    ? `↻ 已切换 · ${route} · 附带 ${extras.join(' / ')}`
    : `↻ 已切换 · ${route}`;
}

/**
 * Normalize legacy persisted handoff items (previously stored as kind: 'reasoning'
 * with the full <context_handoff> XML copy) into compact system dividers.
 */
export function normalizeHandoffItem(item) {
  if (!item || typeof item !== 'object') return item;
  const id = String(item.id || '');
  const text = typeof item.text === 'string' ? item.text : '';
  const isLegacyHandoff =
    item.kind === 'reasoning' &&
    (id.startsWith('handoff-') || text.trimStart().startsWith('<context_handoff'));
  if (!isLegacyHandoff) return item;

  const headerMatch = text.match(/<context_handoff\s+from="([^"]+)"\s+to="([^"]+)"/i);
  const fromProvider = headerMatch?.[1] || '';
  const toProvider = headerMatch?.[2] || '';
  const titleText = String(item.title || '').replace(/^Context Handoff\s*·\s*/i, '').trim();
  const summary =
    fromProvider && toProvider
      ? buildHandoffSummaryLine({ fromProvider, toProvider, handoffText: text })
      : `↻ 已切换 · ${titleText || '跨引擎上下文交接'}`;

  return {
    id: item.id,
    kind: 'system',
    status: 'completed',
    text: summary,
  };
}
