import { sanitizeAssistantText, stripContextHandoff } from './providers/handoff.mjs';

const HEARTBEAT_RE = /^\s*<heartbeat\b/i;
const SYSTEM_ONLY_START_RE =
  /^\s*(?:<environment_context\b|<INSTRUCTIONS\b|<user_instructions\b|<permissions instructions\b|<turn_aborted\b|<SYSTEM_MESSAGE\b|The following is a <SYSTEM_MESSAGE>|The following is the Codex agent history added since your last approval assessment\b|#\s*AGENTS\.md instructions\b|以下是原对话「[^」]*」的完整内容，请在\s*T3\s*中基于此继续)/i;
const T3_TOOL_FORWARD_RE =
  /^\s*\[T3 Code:\s*this message came through T3 Code's tools, not from the user typing in this chat\.\]/i;
const BG_STATUS_RE =
  /^\s*(?:Background command completed\b|Background task (?:completed|failed|updated)\b)/i;
const CONTINUE_AUTO_RE = /^\s*Continue where you left off\b/i;

const LEADING_SKILL_RE = /^\s*<skill\b[^>]*>[\s\S]*?<\/skill>\s*/i;
const WHOLE_SKILL_RE = /^\s*<skill\b[^>]*>[\s\S]*?<\/skill>\s*$/i;
const USER_REQUEST_TAG_RE = /<user_request>\s*([\s\S]*?)\s*<\/user_request>/i;
const IN_APP_BROWSER_RE = /<in-app-browser-context\b[^>]*>[\s\S]*?<\/in-app-browser-context>/gi;
const T3_CONTEXT_TAG_RE = /<t3_context\b[^>]*>[\s\S]*?<\/t3_context>/gi;
const ASSISTANT_CITATIONS_TAG_RE = /<assistant_citations\b[^>]*>[\s\S]*?<\/assistant_citations>/gi;
const QUOTED_MESSAGE_TAG_RE = /<quoted_message\b[^>]*>[\s\S]*?<\/quoted_message>/gi;
const ENV_CONTEXT_TAG_RE = /<environment_context\b[^>]*>[\s\S]*?<\/environment_context>/gi;
const INLINE_T3_CITATION_RE = /\[[^\]]*\]\(t3-citation:\/\/[^)\s]+\)/g;
const INLINE_T3_CONTEXT_IMG_RE = /!\[[^\]]*\]\(t3-context:\/\/[^)\s]+\)/g;
const TRAILING_ATTACHMENTS_RE = /(?:^|\n\n)(?:\[Attachments\]|请查看以下附件：)\n(?:-\s+.+(?:\n|$))+\s*$/;
const EMPTY_ATTACH_NOTICE_RE = /\[User attached one or more files without additional text\.[^\]]*\]/gi;
const FILES_HEADER_RE =
  /(?:^|\n)\s*(?:#\s*Files\s+(?:mentioned|pasted)\s+by\s+the\s+user\s*:|#\s*Response\s+annotations\s*:|##\s*Referenced\s+chats\s+with\s+Codex\s*:)/i;
const MY_REQUEST_RE = /##\s*My request(?:\s+for\s+Codex)?\s*:/i;
const QUESTION_REPLY_RE = /<send_user_message_question_reply>\s*([\s\S]*?)\s*<\/send_user_message_question_reply>/i;
const REALTIME_DELEGATION_RE = /<realtime_delegation\b[^>]*>[\s\S]*?<\/realtime_delegation>/i;
const REALTIME_INPUT_RE = /<input>\s*([\s\S]*?)\s*<\/input>/i;

function extractQuestionReplyAnswers(jsonText) {
  try {
    const parsed = JSON.parse(jsonText);
    const items = Array.isArray(parsed) ? parsed : [parsed];
    const answers = [];
    for (const item of items) {
      if (!item || typeof item !== 'object') continue;
      const ans = item.answer ?? item.answers ?? item.response ?? item.freeText ?? item.value ?? '';
      if (Array.isArray(ans)) {
        for (const a of ans) {
          const s = String(a ?? '').trim();
          if (s) answers.push(s);
        }
      } else {
        const s = String(ans ?? '').trim();
        if (s) answers.push(s);
      }
    }
    return answers.join('\n').trim();
  } catch {
    return '';
  }
}

/**
 * Classifies a raw user-role message across Codex, T3, Antigravity, Gemini, and ChatGPT
 * into real user input vs. automation/heartbeat vs. system/agent injections, and strips
 * harness-injected wrapper blocks so character counts reflect actual user input.
 *
 * @param {string} rawText
 * @param {object} [meta]
 * @param {string} [meta.createdBy]
 * @param {string} [meta.creationSource]
 * @param {string} [meta.notificationKind]
 * @param {boolean} [meta.hasAttachments]
 * @returns {{ category: 'real_user'|'automation'|'system'|'empty', text: string, chars: number, rawChars: number, wrapperChars: number }}
 */
export function classifyUserMessage(rawText, meta = {}) {
  const original = typeof rawText === 'string' ? rawText : '';
  const rawChars = original.length;
  const createdBy = String(meta.createdBy || '').trim().toLowerCase();
  const creationSource = String(meta.creationSource || '').trim().toLowerCase();
  const notifKind = String(meta.notificationKind || '').trim().toLowerCase();
  const hasAttachments = Boolean(meta.hasAttachments);

  // 1. Metadata-level system/agent injections (T3 orchestration_v2_projection_messages)
  if (
    notifKind === 'background_task' ||
    notifKind === 'background_command' ||
    (notifKind === 'system' && createdBy !== 'user') ||
    createdBy === 'agent' ||
    creationSource === 'mcp'
  ) {
    return { category: 'system', text: '', chars: 0, rawChars, wrapperChars: 0 };
  }

  const trimmed = original.trim();
  if (!trimmed) {
    if (hasAttachments) {
      return { category: 'real_user', text: '', chars: 0, rawChars, wrapperChars: 0 };
    }
    return { category: 'empty', text: '', chars: 0, rawChars, wrapperChars: 0 };
  }

  // 2. Scheduled automation / heartbeat prompts (e.g. Codex automations)
  if (HEARTBEAT_RE.test(trimmed)) {
    return { category: 'automation', text: '', chars: 0, rawChars, wrapperChars: 0 };
  }

  // 3. Whole-message system/instruction/skill envelopes
  if (
    SYSTEM_ONLY_START_RE.test(trimmed) ||
    T3_TOOL_FORWARD_RE.test(trimmed) ||
    BG_STATUS_RE.test(trimmed) ||
    WHOLE_SKILL_RE.test(trimmed) ||
    (CONTINUE_AUTO_RE.test(trimmed) && (creationSource === 'server' || createdBy !== 'user'))
  ) {
    return { category: 'system', text: '', chars: 0, rawChars, wrapperChars: 0 };
  }

  // 4. Strip harness wrappers while preserving real user text
  let text = stripContextHandoff(original);

  // Unwrap <user_request>...</user_request> when present
  const urMatch = text.match(USER_REQUEST_TAG_RE);
  if (urMatch) {
    text = urMatch[1];
  }

  // Strip leading <skill>...</skill> blocks if followed by real user text
  while (LEADING_SKILL_RE.test(text)) {
    text = text.replace(LEADING_SKILL_RE, '');
  }

  // Structured question reply: keep only user's answer text
  const qrMatch = text.match(QUESTION_REPLY_RE);
  if (qrMatch) {
    const extracted = extractQuestionReplyAnswers(qrMatch[1]);
    text = text.replace(QUESTION_REPLY_RE, extracted);
  }

  // Realtime voice delegation: keep only <input>...</input>
  const rtMatch = text.match(REALTIME_DELEGATION_RE);
  if (rtMatch) {
    const inputMatch = rtMatch[0].match(REALTIME_INPUT_RE);
    text = text.replace(REALTIME_DELEGATION_RE, inputMatch ? inputMatch[1] : '');
  }

  // Strip Codex "# Files mentioned/pasted by the user:" header up through "## My request:"
  if (FILES_HEADER_RE.test(text)) {
    const mrMatch = text.match(MY_REQUEST_RE);
    if (mrMatch && mrMatch.index !== undefined) {
      text = text.slice(mrMatch.index + mrMatch[0].length);
    }
  } else if (MY_REQUEST_RE.test(text) && IN_APP_BROWSER_RE.test(text)) {
    IN_APP_BROWSER_RE.lastIndex = 0;
    const mrMatch = text.match(MY_REQUEST_RE);
    if (mrMatch && mrMatch.index !== undefined) {
      text = text.slice(mrMatch.index + mrMatch[0].length);
    }
  }
  IN_APP_BROWSER_RE.lastIndex = 0;

  // Strip ambient metadata tags and inline T3 URIs
  text = text
    .replace(IN_APP_BROWSER_RE, '')
    .replace(ENV_CONTEXT_TAG_RE, '')
    .replace(T3_CONTEXT_TAG_RE, '')
    .replace(ASSISTANT_CITATIONS_TAG_RE, '')
    .replace(QUOTED_MESSAGE_TAG_RE, '')
    .replace(INLINE_T3_CITATION_RE, '')
    .replace(INLINE_T3_CONTEXT_IMG_RE, '')
    .replace(EMPTY_ATTACH_NOTICE_RE, '')
    .replace(TRAILING_ATTACHMENTS_RE, '')
    .trim();

  if (!text) {
    if (hasAttachments) {
      return { category: 'real_user', text: '', chars: 0, rawChars, wrapperChars: rawChars };
    }
    return { category: 'empty', text: '', chars: 0, rawChars, wrapperChars: rawChars };
  }

  const chars = text.length;
  const wrapperChars = Math.max(0, rawChars - chars);
  return { category: 'real_user', text, chars, rawChars, wrapperChars };
}

/**
 * Cleans an assistant-role message by stripping inline citation tokens and
 * injected <SYSTEM_MESSAGE> envelopes.
 *
 * @param {string} rawText
 * @param {{ hasAttachments?: boolean }} [meta]
 * @returns {{ category: 'assistant'|'system'|'empty', text: string, chars: number, rawChars: number }}
 */
export function cleanAssistantMessage(rawText, meta = {}) {
  const original = typeof rawText === 'string' ? rawText : '';
  const rawChars = original.length;
  const hasAttachments = Boolean(meta.hasAttachments);
  if (!original.trim()) {
    return hasAttachments
      ? { category: 'assistant', text: '', chars: 0, rawChars }
      : { category: 'empty', text: '', chars: 0, rawChars };
  }
  // Fast path when no harness tokens are present
  if (!original.includes('<SYSTEM_MESSAGE>') && !original.includes(':codex-annotation{')) {
    return { category: 'assistant', text: original, chars: rawChars, rawChars };
  }
  const { text, systemSummaries } = sanitizeAssistantText(original);
  if (!text) {
    if (systemSummaries.length > 0 && !hasAttachments) {
      return { category: 'system', text: '', chars: 0, rawChars };
    }
    return hasAttachments
      ? { category: 'assistant', text: '', chars: 0, rawChars }
      : { category: 'empty', text: '', chars: 0, rawChars };
  }
  return { category: 'assistant', text, chars: text.length, rawChars };
}

/**
 * Extracts raw text and attachment presence from a Codex thread_items userMessage JSON string.
 */
export function parseCodexUserItemJson(itemJson) {
  let obj = {};
  try {
    obj = JSON.parse(itemJson || '{}');
  } catch {
    return { text: '', hasAttachments: false };
  }
  const parts = Array.isArray(obj.content) ? obj.content : [];
  const textParts = [];
  let hasAttachments = false;
  for (const c of parts) {
    if (!c || typeof c !== 'object') continue;
    if (c.type === 'text') {
      if (typeof c.text === 'string' && c.text) textParts.push(c.text);
    } else if (c.type !== 'skill') {
      hasAttachments = true;
    }
  }
  return { text: textParts.join('\n'), hasAttachments };
}

export function createEmptyMessageBreakdown() {
  return {
    messages: 0,
    userMessages: 0,
    assistantMessages: 0,
    chars: 0,
    userChars: 0,
    assistantChars: 0,
    automationMessages: 0,
    automationChars: 0,
    systemMessages: 0,
    systemChars: 0,
    rawUserChars: 0,
    wrapperChars: 0,
  };
}
