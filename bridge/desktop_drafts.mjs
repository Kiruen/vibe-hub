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
