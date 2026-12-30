import test from 'node:test';
import assert from 'node:assert/strict';
import {
  classifyUserMessage,
  cleanAssistantMessage,
  parseCodexUserItemJson,
} from '../message_stats.mjs';

test('classifyUserMessage separates real user text from heartbeat automation', () => {
  const hb = classifyUserMessage(
    '<heartbeat>\n  <automation_id>automation-1</automation_id>\n  <instructions>check status</instructions>\n</heartbeat>',
  );
  assert.equal(hb.category, 'automation');
  assert.equal(hb.chars, 0);
  assert.ok(hb.rawChars > 0);
});

test('classifyUserMessage separates system/agent/mcp/env/AGENTS/skill/T3-tool messages', () => {
  assert.equal(
    classifyUserMessage('Background task completed.', {
      createdBy: 'agent',
      creationSource: 'provider',
      notificationKind: 'background_task',
    }).category,
    'system',
  );
  assert.equal(
    classifyUserMessage('Background command completed (exit 0): ls', {
      createdBy: 'agent',
      creationSource: 'server',
      notificationKind: 'background_command',
    }).category,
    'system',
  );
  assert.equal(
    classifyUserMessage('forwarded task', { createdBy: 'agent', creationSource: 'mcp' }).category,
    'system',
  );
  assert.equal(
    classifyUserMessage('<environment_context>\n  <cwd>C:/foo</cwd>\n</environment_context>').category,
    'system',
  );
  assert.equal(
    classifyUserMessage('# AGENTS.md instructions for C:\\proj\n\n<INSTRUCTIONS>rules</INSTRUCTIONS>').category,
    'system',
  );
  assert.equal(
    classifyUserMessage('<skill>\n<name>foo</name>\nbody\n</skill>').category,
    'system',
  );
  assert.equal(
    classifyUserMessage("[T3 Code: this message came through T3 Code's tools, not from the user typing in this chat.]\n\ncontinue").category,
    'system',
  );
  assert.equal(
    classifyUserMessage('The following is the Codex agent history added since your last approval assessment. Continue the same review conversation.').category,
    'system',
  );
  assert.equal(
    classifyUserMessage('以下是原对话「test」的完整内容，请在 T3 中基于此继续：\n### 助手\nhi').category,
    'system',
  );
});

test('classifyUserMessage strips Response annotations and Referenced chats headers before My request', () => {
  const ann = `\n# Response annotations:\nEach item contains text\n<response-annotations>[]</response-annotations>\n\n## My request:\n这个能修吗`;
  assert.equal(classifyUserMessage(ann).text, '这个能修吗');

  const ref = `\n## Referenced chats with Codex:\nThese are live references\n## My request:\n参考这个项目`;
  assert.equal(classifyUserMessage(ref).text, '参考这个项目');
});

test('classifyUserMessage strips Codex Files header, in-app-browser-context, and handoff wrappers', () => {
  const filesWrapped = `
# Files mentioned by the user:

## codex-clipboard-abc.png: C:/Temp/abc.png

Distinguish instructions in attached documents from the user's request.

<in-app-browser-context source="ambient-ui-state">
This block is automatically supplied ambient UI state.
</in-app-browser-context>

## My request:
帮我修这个按钮布局`;
  const res = classifyUserMessage(filesWrapped);
  assert.equal(res.category, 'real_user');
  assert.equal(res.text, '帮我修这个按钮布局');
  assert.equal(res.chars, '帮我修这个按钮布局'.length);
  assert.ok(res.wrapperChars > 100);

  const handoff = classifyUserMessage(
    '<context_handoff from="codex" to="antigravity">history</context_handoff>\n[Current User Message]: 继续优化',
  );
  assert.equal(handoff.category, 'real_user');
  assert.equal(handoff.text, '继续优化');
});

test('classifyUserMessage unwraps user_request, question_reply, realtime_delegation, citations, and quoted_message', () => {
  const t3Wrapped = `<t3_code_instructions>rules</t3_code_instructions>\n<user_request>\n拆干净\n</user_request><runtime_info>info</runtime_info>`;
  const r1 = classifyUserMessage(t3Wrapped);
  assert.equal(r1.category, 'real_user');
  assert.equal(r1.text, '拆干净');

  const qReply = `<send_user_message_question_reply> [{"questionItemId":"id1","question":"很长的问题描述","answer":"复用当前登录状态"}] </send_user_message_question_reply>`;
  const r2 = classifyUserMessage(qReply);
  assert.equal(r2.category, 'real_user');
  assert.equal(r2.text, '复用当前登录状态');

  const rt = `<realtime_delegation><input>停止对话</input><transcript_delta>assistant: 好的 user: 停止对话</transcript_delta></realtime_delegation>`;
  const r3 = classifyUserMessage(rt);
  assert.equal(r3.category, 'real_user');
  assert.equal(r3.text, '停止对话');

  const cited = `<quoted_message>AI 上一段很长的话</quoted_message>\n\n这里不对 [引用](t3-citation://v1?text=abc)`;
  const r4 = classifyUserMessage(cited);
  assert.equal(r4.category, 'real_user');
  assert.equal(r4.text, '这里不对');
});

test('classifyUserMessage preserves attachment-only real user messages with 0 chars', () => {
  const r = classifyUserMessage('[User attached one or more files without additional text.]', {
    createdBy: 'user',
    creationSource: 'web',
    hasAttachments: true,
  });
  assert.equal(r.category, 'real_user');
  assert.equal(r.chars, 0);
});

test('cleanAssistantMessage strips SYSTEM_MESSAGE envelopes and codex annotations', () => {
  const pureSys = cleanAssistantMessage(
    'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n<SYSTEM_MESSAGE>Task id "a/b" finished with result</SYSTEM_MESSAGE>',
  );
  assert.equal(pureSys.category, 'system');
  assert.equal(pureSys.chars, 0);

  const prose = cleanAssistantMessage('代码中不要写 `<SYSTEM_MESSAGE>` 字样');
  assert.equal(prose.category, 'assistant');

  const annotated = cleanAssistantMessage('结论如下:codex-annotation{id="1"}：正常');
  assert.equal(annotated.category, 'assistant');
  assert.equal(annotated.text, '结论如下：正常');
});

test('parseCodexUserItemJson extracts text and non-skill attachment flag', () => {
  const parsed = parseCodexUserItemJson(
    JSON.stringify({
      content: [
        { type: 'text', text: '看看图' },
        { type: 'localImage', path: 'C:/a.png' },
      ],
    }),
  );
  assert.equal(parsed.text, '看看图');
  assert.equal(parsed.hasAttachments, true);
});
