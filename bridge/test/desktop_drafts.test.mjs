import assert from 'node:assert/strict';
import test from 'node:test';
import { desktopDraftStore, desktopDraftText } from '../desktop_drafts.mjs';

const paragraph = (...content) => ({ type: 'paragraph', content });
const text = value => ({ type: 'text', text: value });
const draft = (...content) => ({ prompt: { document: { type: 'doc', content } } });
const key = 'composer-prompt-drafts-v2';

test('reads only the requested local thread and keeps multiline text and mention labels', () => {
  const store = {
    'local:thread-a': draft(
      paragraph(text('  第一行'), { type: 'hardBreak' }, text('第二行')),
      paragraph(),
      paragraph({ type: 'atMention', attrs: { label: '示例.md', fsPath: '/private/example.md' } }),
    ),
    'local:thread-b': draft(paragraph(text('另一个对话'))),
    'client-new-thread:thread-c': draft(paragraph(text('未关联的对话'))),
    'remote:thread-c': draft(paragraph(text('其他主机的对话'))),
  };
  assert.equal(desktopDraftText(store, 'thread-a'), '  第一行\n第二行\n\n@示例.md');
  assert.equal(desktopDraftText(store, 'thread-b'), '另一个对话');
  assert.equal(desktopDraftText(store, 'thread-c'), null);
});

test('uses the active owner draft store and falls back only when the owner store is absent', () => {
  const settings = {
    'electron-renderer-content-owner': 'active',
    'electron-owner-atoms:inactive': { [key]: { 'local:a': draft(paragraph(text('inactive'))) } },
    'electron-persisted-atom-state': { [key]: { 'local:a': draft(paragraph(text('legacy'))) } },
  };
  assert.equal(desktopDraftText(desktopDraftStore(settings), 'a'), 'legacy');
  settings['electron-owner-atoms:active'] = { [key]: { 'local:a': draft(paragraph(text('active'))) } };
  assert.equal(desktopDraftText(desktopDraftStore(settings), 'a'), 'active');
  settings['electron-owner-atoms:active'][key] = {};
  assert.equal(desktopDraftText(desktopDraftStore(settings), 'a'), null);
  assert.equal(desktopDraftText({ 'local:a': draft(paragraph(text('   '))) }, 'a'), null);
});
