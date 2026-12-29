/**
 * Unified Harness Adapter Registry for VibeHub Bridge.
 *
 * Centralizes capability declarations, UI metadata, send validation,
 * and normalized event/thread envelopes across coding agents, desktop bridges,
 * and consumer web chats. Adding a new harness (e.g. Claude Code, DeepSeek,
 * WorkBuddy) only requires registering one descriptor object here.
 */

const BASE_CAPABILITIES = Object.freeze({
  streaming: false,
  multiTurn: true,
  resume: false,
  attachments: false,
  projectScoped: false,
  handoffIn: false,
  handoffOut: false,
  queue: false,
  rollback: false,
  fork: false,
  modelPicker: true,
  reasoningEffort: false,
  autoApprove: false,
  webAuth: false,
  localCwd: false,
});

const BUILTIN_HARNESSES = [
  {
    id: 'codex',
    label: 'Codex',
    kind: 'coding-agent',
    accentColor: '#2563EB',
    composerHint: '回复 Codex',
    quotaGroup: 'codex',
    capabilities: {
      ...BASE_CAPABILITIES,
      streaming: true,
      resume: true,
      attachments: true,
      projectScoped: true,
      handoffIn: true,
      handoffOut: true,
      queue: true,
      rollback: true,
      fork: true,
      reasoningEffort: true,
      autoApprove: true,
      localCwd: true,
    },
  },
  {
    id: 'antigravity',
    label: 'Antigravity',
    kind: 'coding-agent',
    accentColor: '#0EA5E9',
    composerHint: '回复 Antigravity',
    quotaGroup: 'antigravity',
    capabilities: {
      ...BASE_CAPABILITIES,
      streaming: true,
      resume: true,
      attachments: false,
      projectScoped: true,
      handoffIn: true,
      handoffOut: true,
      queue: true,
      rollback: true,
      fork: true,
      reasoningEffort: true,
      localCwd: true,
    },
  },
  {
    id: 't3',
    label: 'T3',
    kind: 'desktop-bridge',
    accentColor: '#8B5CF6',
    composerHint: '回复 T3',
    quotaGroup: 'antigravity',
    capabilities: {
      ...BASE_CAPABILITIES,
      streaming: true,
      resume: true,
      attachments: true,
      projectScoped: true,
      handoffOut: true,
      queue: true,
      fork: true,
      localCwd: true,
    },
  },
  {
    id: 'chatgpt',
    label: 'ChatGPT',
    kind: 'web-chat',
    accentColor: '#10A37F',
    composerHint: '回复 ChatGPT',
    quotaGroup: 'codex',
    capabilities: {
      ...BASE_CAPABILITIES,
      multiTurn: true,
      reasoningEffort: true,
      webAuth: true,
    },
  },
  {
    id: 'gemini-cli',
    label: 'Gemini CLI',
    kind: 'coding-agent',
    accentColor: '#34A853',
    composerHint: '回复 Gemini CLI',
    quotaGroup: 'gemini-cli',
    capabilities: {
      ...BASE_CAPABILITIES,
      streaming: true,
      resume: true,
      attachments: false,
      projectScoped: true,
      handoffIn: true,
      handoffOut: true,
      queue: true,
      rollback: true,
      fork: true,
      autoApprove: true,
      localCwd: true,
    },
  },
  {
    id: 'gemini',
    label: 'Gemini',
    kind: 'web-chat',
    accentColor: '#4285F4',
    composerHint: '回复 Gemini',
    quotaGroup: 'gemini-web',
    capabilities: {
      ...BASE_CAPABILITIES,
      multiTurn: true,
      webAuth: true,
    },
  },
];

// Extension template descriptor list so UI/docs know reserved future IDs without enabling stubs.
export const PLANNED_HARNESS_IDS = Object.freeze(['claude', 'deepseek', 'workbuddy']);

export function createHarnessRegistry(extraAdapters = []) {
  const map = new Map();

  function register(spec) {
    const id = String(spec?.id || '').trim().toLowerCase();
    if (!id) throw new Error('Harness adapter requires a non-empty id');
    const normalized = {
      id,
      label: String(spec.label || id),
      kind: String(spec.kind || 'coding-agent'),
      accentColor: String(spec.accentColor || '#64748B'),
      composerHint: String(spec.composerHint || `回复 ${spec.label || id}`),
      quotaGroup: String(spec.quotaGroup || id),
      capabilities: { ...BASE_CAPABILITIES, ...(spec.capabilities || {}) },
      configured: typeof spec.configured === 'function' ? spec.configured : () => true,
      available: typeof spec.available === 'function' ? spec.available : () => true,
      send: typeof spec.send === 'function' ? spec.send : null,
      list: typeof spec.list === 'function' ? spec.list : null,
      read: typeof spec.read === 'function' ? spec.read : null,
      listModels: typeof spec.listModels === 'function' ? spec.listModels : null,
    };
    map.set(id, normalized);
    return normalized;
  }

  for (const h of BUILTIN_HARNESSES) register(h);
  for (const h of extraAdapters) register(h);

  function get(id) {
    return map.get(String(id || '').trim().toLowerCase()) || null;
  }

  function listDescriptors() {
    return [...map.values()].map((h) => ({
      id: h.id,
      label: h.label,
      kind: h.kind,
      accentColor: h.accentColor,
      composerHint: h.composerHint,
      quotaGroup: h.quotaGroup,
      capabilities: h.capabilities,
      available: Boolean(h.available()),
      configured: Boolean(h.configured()),
    }));
  }

  function classifyThread(thread) {
    const id = String(thread?.id || '');
    if (id.startsWith('t3:')) return 't3';
    if (id.startsWith('gemini:')) return 'gemini';
    if (id.startsWith('chatgpt:')) return 'chatgpt';
    const prov = String(thread?.provider || '').trim().toLowerCase();
    if (prov && map.has(prov)) return prov;
    const cwd = String(thread?.cwd || '').replace(/\\/g, '/').toLowerCase();
    if (cwd.endsWith('/gemini-chats') || cwd.includes('/.codex/gemini-chats')) return 'gemini';
    if (cwd.endsWith('/chatgpt-chats') || cwd.includes('/.codex/chatgpt-chats')) return 'chatgpt';
    return 'codex';
  }

  function validateSend(harnessId, params = {}) {
    const h = get(harnessId);
    if (!h) {
      throw new Error(`不支持的引擎: ${harnessId}`);
    }
    const atts = Array.isArray(params.attachments) ? params.attachments : [];
    const imgs = Array.isArray(params.localImagePaths) ? params.localImagePaths : [];
    if ((atts.length > 0 || imgs.length > 0) && !h.capabilities.attachments) {
      throw new Error(`${h.label} 当前暂不支持直接发送附件，请移除附件后重试`);
    }
    return h;
  }

  function normalizeEvent(eventType, { threadId, harnessId, turnId = '', itemId = '', role = '', text = '', summary = '', model = '', reasoningEffort = '', error = '' } = {}) {
    const h = get(harnessId || 'codex');
    return {
      type: eventType,
      threadId: String(threadId || ''),
      provider: h?.id || String(harnessId || 'codex'),
      providerLabel: h?.label || String(harnessId || 'codex'),
      turnId: String(turnId || ''),
      itemId: String(itemId || ''),
      ...(role ? { role } : {}),
      ...(model ? { model: String(model) } : {}),
      ...(reasoningEffort ? { reasoningEffort: String(reasoningEffort) } : {}),
      ...(text ? { text: String(text) } : {}),
      ...(error ? { error: String(error) } : {}),
      summary: String(summary || error || text || '').slice(0, 240),
    };
  }

  return {
    register,
    get,
    listDescriptors,
    classifyThread,
    validateSend,
    normalizeEvent,
    plannedIds: PLANNED_HARNESS_IDS,
  };
}
