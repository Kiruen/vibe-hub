import { basename, extname } from 'node:path';
import { existsSync } from 'node:fs';
import { sanitizeAssistantText, stripContextHandoff } from './providers/handoff.mjs';

const MAX_MESSAGE_CHARS = 16_000;
const IMAGE_EXTS = new Set(['.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp']);

function safeSlice(text, max) {
  if (text.length <= max) return text;
  let end = max;
  const code = text.charCodeAt(end - 1);
  if (code >= 0xd800 && code <= 0xdbff) end--;
  return text.slice(0, end);
}

function clampText(text) {
  if (typeof text !== 'string') return '';
  return text.length <= MAX_MESSAGE_CHARS
    ? text
    : safeSlice(text, MAX_MESSAGE_CHARS) + '\n…（内容已截短）';
}

function statusFor(item, hint) {
  if (['failed', 'declined', 'interrupted', 'error'].includes(item.status)) return 'failed';
  return hint || (item.status === 'inProgress' ? 'streaming' : 'completed');
}

export function guessMime(filePath) {
  const ext = extname(filePath || '').toLowerCase();
  switch (ext) {
    // Images
    case '.png':
      return 'image/png';
    case '.jpg':
    case '.jpeg':
      return 'image/jpeg';
    case '.webp':
      return 'image/webp';
    case '.gif':
      return 'image/gif';
    case '.bmp':
      return 'image/bmp';
    case '.svg':
      return 'image/svg+xml';
    case '.ico':
      return 'image/x-icon';
    case '.heic':
      return 'image/heic';
    case '.heif':
      return 'image/heif';
    case '.avif':
      return 'image/avif';
    case '.tif':
    case '.tiff':
      return 'image/tiff';
    // Video
    case '.mp4':
    case '.m4v':
      return 'video/mp4';
    case '.mov':
      return 'video/quicktime';
    case '.webm':
      return 'video/webm';
    case '.mkv':
      return 'video/x-matroska';
    case '.avi':
      return 'video/x-msvideo';
    case '.3gp':
      return 'video/3gpp';
    case '.flv':
      return 'video/x-flv';
    case '.wmv':
      return 'video/x-ms-wmv';
    case '.ogv':
      return 'video/ogg';
    case '.mts':
    case '.m2ts':
      return 'video/mp2t';
    // Audio
    case '.mp3':
      return 'audio/mpeg';
    case '.wav':
      return 'audio/wav';
    case '.m4a':
      return 'audio/mp4';
    case '.aac':
      return 'audio/aac';
    case '.ogg':
    case '.oga':
      return 'audio/ogg';
    case '.opus':
      return 'audio/opus';
    case '.flac':
      return 'audio/flac';
    case '.wma':
      return 'audio/x-ms-wma';
    case '.amr':
      return 'audio/amr';
    case '.aiff':
    case '.aif':
      return 'audio/aiff';
    // Documents & text
    case '.pdf':
      return 'application/pdf';
    case '.html':
    case '.htm':
      return 'text/html; charset=utf-8';
    case '.css':
      return 'text/css; charset=utf-8';
    case '.js':
    case '.mjs':
    case '.cjs':
      return 'text/javascript; charset=utf-8';
    case '.json':
    case '.jsonl':
      return 'application/json; charset=utf-8';
    case '.xml':
      return 'application/xml; charset=utf-8';
    case '.csv':
      return 'text/csv; charset=utf-8';
    case '.md':
    case '.markdown':
      return 'text/markdown; charset=utf-8';
    case '.txt':
    case '.log':
    case '.yaml':
    case '.yml':
    case '.toml':
    case '.ini':
    case '.env':
      return 'text/plain; charset=utf-8';
    // Archives & binaries
    case '.zip':
      return 'application/zip';
    case '.gz':
    case '.tgz':
      return 'application/gzip';
    case '.7z':
      return 'application/x-7z-compressed';
    case '.apk':
      return 'application/vnd.android.package-archive';
    default:
      return 'application/octet-stream';
  }
}

function normalizePathKey(p) {
  return typeof p === 'string' ? p.replace(/[\\/]+/g, '/').toLowerCase() : '';
}

/**
 * Parses Codex Desktop's "# Files mentioned by the user:" and "<response-annotations>"
 * wrappers into clean user text + structured file/image attachments + quoted annotations.
 */
function parseUserTextBlock(rawText) {
  if (typeof rawText !== 'string') {
    return { cleanText: '', parsedAttachments: [], annotations: [] };
  }
  rawText = stripContextHandoff(rawText);
  const hasFilesHeader = rawText.includes('# Files mentioned by the user:');
  const hasAnnotations = rawText.includes('<response-annotations>');
  const hasSelectedText = rawText.includes('# Selected text:');
  const hasRefChats = rawText.includes('## Referenced chats with Codex:');
  const hasCrossRef =
    rawText.includes('## Referenced ChatGPT Conversation') ||
    rawText.includes('## Cross-Host Referenced Conversation') ||
    rawText.includes('## Referenced Project');
  const reqMarker = '## My request:';
  const reqIdx = rawText.indexOf(reqMarker);

  if (!hasFilesHeader && !hasAnnotations && !hasSelectedText && !hasRefChats && !hasCrossRef) {
    return { cleanText: rawText, parsedAttachments: [], annotations: [] };
  }

  const headerPart = reqIdx >= 0 ? rawText.slice(0, reqIdx) : rawText;
  const cleanText = reqIdx >= 0 ? rawText.slice(reqIdx + reqMarker.length).trim() : '';

  const parsedAttachments = [];
  if (hasFilesHeader) {
    const filesStart = headerPart.indexOf('# Files mentioned by the user:');
    const filesTail = filesStart >= 0 ? headerPart.slice(filesStart) : '';
    const nextSectionMatch = filesTail.slice(1).search(/\r?\n(?:# [^#]|<response-annotations>)/);
    const filesSection = nextSectionMatch >= 0 ? filesTail.slice(0, nextSectionMatch + 1) : filesTail;
    const regex = /^##\s+(.+?):\s+(.+?)\s*$/gm;
    let match;
    while ((match = regex.exec(filesSection)) !== null) {
      const name = match[1].trim();
      const filePath = match[2].trim();
      const afterSection = filesSection.slice(regex.lastIndex);
      const isImage =
        /^\s*Image attachment:\s*true\b/i.test(afterSection) ||
        IMAGE_EXTS.has(extname(filePath || name).toLowerCase());
      parsedAttachments.push({
        kind: isImage ? 'image' : 'file',
        name,
        path: filePath,
        mime: guessMime(filePath || name),
      });
    }
  }

  const annotations = [];
  if (hasAnnotations) {
    const annMatch = headerPart.match(/<response-annotations>\s*([\s\S]*?)\s*<\/response-annotations>/i);
    if (annMatch) {
      try {
        const list = JSON.parse(annMatch[1]);
        if (Array.isArray(list)) {
          for (const entry of list) {
            const t = typeof entry === 'string' ? entry : entry?.text || entry?.quote || '';
            if (typeof t === 'string' && t.trim()) annotations.push(t.trim());
          }
        }
      } catch {}
    }
  }

  if (hasSelectedText) {
    const selRegex = /##\s+Selection\s+\d+\s*\r?\n([\s\S]*?)(?=\r?\n##\s+|$)/g;
    let sm;
    while ((sm = selRegex.exec(headerPart)) !== null) {
      const s = sm[1].trim();
      if (s) annotations.push(s);
    }
  }

  if (hasCrossRef) {
    const refRegex = /##\s+(?:Referenced ChatGPT Conversation|Cross-Host Referenced Conversation|Referenced Project)[^\n]*\r?\n([\s\S]*?)(?=\r?\n##\s+|$)/g;
    let rm;
    while ((rm = refRegex.exec(headerPart)) !== null) {
      const fullBlock = rm[0].replace(/^##\s+/, '').trim();
      if (fullBlock) annotations.push(fullBlock);
    }
  }

  return { cleanText, parsedAttachments, annotations };
}

export function toMobileItem(item, hint, onMediaPath) {
  if (!item || typeof item.id !== 'string') return null;
  let kind;
  let text = '';
  let title = '';
  let detail = '';
  let attachments = [];
  let annotations = [];
  let parsedChanges = null;
  let totalAdditions = 0;
  let totalDeletions = 0;
  let subagentMeta = null;

  switch (item.type) {
    case 'userMessage': {
      kind = 'user';
      const textParts = [];
      const seenPaths = new Set();
      const mobileImages = [];
      let mobileImageIndex = 0;
      const isMobileImage = att => att.kind === 'image' &&
        /\/attachments\/mobile\/\d{13}-[a-f0-9]{8}-[^/]+$/i.test(normalizePathKey(att.path));
      const addAttachment = (att) => {
        const key = att.path ? normalizePathKey(att.path) : att.url || att.name;
        if (key && seenPaths.has(key)) return;
        if (key) seenPaths.add(key);
        if (att.path && typeof onMediaPath === 'function') onMediaPath(att.path);
        attachments.push(att);
      };

      for (const part of item.content || []) {
        if (part.type === 'text' && typeof part.text === 'string') {
          const { cleanText, parsedAttachments, annotations: parsedAnn } = parseUserTextBlock(part.text);
          if (cleanText.trim()) textParts.push(cleanText.trim());
          for (const att of parsedAttachments) {
            addAttachment(att);
            if (isMobileImage(att)) mobileImages.push(att);
          }
          for (const a of parsedAnn) annotations.push(a);
        } else if (part.type === 'localImage' && part.path) {
          if (mobileImages[mobileImageIndex] &&
              normalizePathKey(mobileImages[mobileImageIndex].path) === normalizePathKey(part.path)) {
            mobileImageIndex++;
          }
          addAttachment({
            kind: 'image',
            name: basename(part.path),
            path: part.path,
            mime: guessMime(part.path),
          });
        } else if (part.type === 'image') {
          const url = part.url || part.image_url || '';
          if (url) {
            // Codex can convert uploaded localImage inputs into resized data URLs.
            // Mobile's attachment header lists those images in input order.
            const uploaded = mobileImages[mobileImageIndex];
            if (uploaded && /^data:image\//i.test(url)) {
              mobileImageIndex++;
              if (!existsSync(uploaded.path)) {
                uploaded.url = url;
                const semi = url.indexOf(';');
                uploaded.mime = semi > 5 ? url.slice(5, semi) : 'image/png';
              }
              continue;
            }
            addAttachment({
              kind: 'image',
              name: 'image.png',
              url,
              mime: 'image/png',
            });
          }
        }
      }
      text = textParts.join('\n');
      break;
    }
    case 'agentMessage': {
      kind = 'assistant';
      const cleaned = sanitizeAssistantText(item.text || '');
      text = cleaned.text;
      if (!text && cleaned.systemSummaries.length) {
        kind = 'system';
        text = cleaned.systemSummaries.join(' · ');
      }
      const browserCompletion = /^::browser-complete\{title=(".+")\}$/.exec(text.trim());
      if (browserCompletion) {
        try {
          text = JSON.parse(browserCompletion[1]);
          kind = 'system';
        } catch {
          // Preserve malformed or quoted directive examples as assistant text.
        }
      }
      break;
    }
    case 'plan':
      kind = 'plan';
      title = '执行计划';
      text = item.text || '';
      break;
    case 'reasoning': {
      kind = 'reasoning';
      title = '思考过程';
      const summary = Array.isArray(item.summary)
        ? item.summary
            .map((s) => (typeof s === 'string' ? s : s?.text || ''))
            .filter(Boolean)
            .join('\n')
        : typeof item.summary === 'string'
          ? item.summary
          : '';
      text = summary || item.text || '';
      break;
    }
    case 'commandExecution': {
      kind = 'tool';
      const rawCmd = String(item.command || '').trim();
      const shortCmd = rawCmd
        .replace(/^"?[^"\s]*?(?:pwsh|powershell|cmd|bash|sh)(?:\.exe)?"?\s+(?:-[a-zA-Z]+\s+)*(?:-Command|-c|\/c)\s+/i, '')
        .replace(/^['"]|['"]$/g, '')
        .trim();
      title = shortCmd ? `命令 · ${shortCmd}` : '执行命令';
      text = title;
      const parts = [];
      if (rawCmd) parts.push(`$ ${rawCmd}`);
      if (item.exitCode !== null && item.exitCode !== undefined) {
        parts.push(`退出码: ${item.exitCode}`);
      }
      const out = item.aggregatedOutput || item.output || [item.stdout, item.stderr].filter(Boolean).join('\n');
      if (typeof out === 'string' && out.trim()) {
        parts.push('--- 输出 ---\n' + out.trim().slice(0, 12_000));
      }
      detail = parts.join('\n\n');
      break;
    }
    case 'fileChange': {
      kind = 'tool';
      const rawChanges = Array.isArray(item.changes) ? item.changes.slice(0, 30) : [];
      const changes = rawChanges.map((c) => {
        const p = String(c.path || '');
        const diff = typeof c.diff === 'string' ? c.diff.slice(0, 12_000) : '';
        let additions = 0;
        let deletions = 0;
        if (diff) {
          for (const line of diff.split('\n')) {
            if (line.startsWith('+') && !line.startsWith('+++')) additions++;
            else if (line.startsWith('-') && !line.startsWith('---')) deletions++;
          }
        }
        return {
          path: p,
          name: basename(p) || p,
          additions,
          deletions,
          diff,
        };
      });
      const totalAdd = changes.reduce((s, c) => s + c.additions, 0);
      const totalDel = changes.reduce((s, c) => s + c.deletions, 0);
      title = `更新文件 (${changes.length || 1})`;
      text = title;
      detail = changes.map((c) => c.path).filter(Boolean).join('\n');
      if (changes.length) {
        parsedChanges = changes;
        totalAdditions = totalAdd;
        totalDeletions = totalDel;
      }
      break;
    }
    case 'mcpToolCall':
    case 'dynamicToolCall': {
      kind = 'tool';
      title = '工具 · ' + [item.server, item.tool].filter(Boolean).join('/');
      text = title;
      const parts = [];
      if (item.arguments !== undefined) {
        try {
          parts.push('--- 参数 ---\n' + (typeof item.arguments === 'string' ? item.arguments : JSON.stringify(item.arguments, null, 2)).slice(0, 6000));
        } catch {}
      }
      if (item.result !== undefined) {
        try {
          parts.push('--- 结果 ---\n' + (typeof item.result === 'string' ? item.result : JSON.stringify(item.result, null, 2)).slice(0, 8000));
        } catch {}
      }
      if (item.error) {
        const errText = typeof item.error === 'string'
          ? item.error
          : (() => { try { return JSON.stringify(item.error); } catch { return String(item.error); } })();
        parts.push('--- 错误 ---\n' + errText.slice(0, 2000));
      }
      detail = parts.join('\n\n');
      break;
    }
    case 'webSearch': {
      kind = 'tool';
      const q = String(item.query || item.url || '').trim();
      title = q ? `搜索 · ${q}` : '搜索网页';
      text = title;
      detail = q;
      break;
    }
    case 'subAgentActivity': {
      const rawKind = String(item.kind || '').trim().toLowerCase();
      const agentThreadId = String(item.agentThreadId || item.childThreadId || '').trim();
      const agentPath = String(item.agentPath || '').trim();
      const role = agentPath ? basename(agentPath) : (item.title || item.role || '子代理');
      kind = 'subagent';
      title = role;
      text = rawKind === 'completed' ? `${role} · 已完成` : rawKind === 'failed' ? `${role} · 失败` : `${role} · 已启动`;
      detail = agentPath ? `路径: ${agentPath}` : '';
      subagentMeta = {
        id: String(agentThreadId || item.id || ''),
        childThreadId: agentThreadId,
        driver: 'codex',
        role,
        prompt: String(item.prompt || '').slice(0, 1200),
        result: String(item.result || '').slice(0, 1200),
        startedAt: 0,
        completedAt: 0,
        durationSec: 0,
      };
      break;
    }
    case 'collabAgentToolCall': {
      const toolName = String(item.tool || '').trim().toLowerCase();
      const receivers = Array.isArray(item.receiverThreadIds) ? item.receiverThreadIds.filter(Boolean).map(String) : [];
      if (toolName === 'wait' && !receivers.length) return null;
      kind = 'subagent';
      const firstChild = receivers[0] || '';
      const role = String(item.title || item.agentName || (toolName === 'spawn_agent' ? '子代理任务' : `协作 · ${toolName || 'agent'}`));
      title = role;
      text = String(item.prompt || role).slice(0, 240);
      detail = String(item.prompt || '').slice(0, 1600);
      subagentMeta = {
        id: String(firstChild || item.id || ''),
        childThreadId: firstChild,
        driver: 'codex',
        role,
        prompt: String(item.prompt || '').slice(0, 1600),
        result: '',
        startedAt: 0,
        completedAt: 0,
        durationSec: 0,
      };
      break;
    }
    case 'contextCompaction':
      kind = 'system';
      text = '已整理上下文';
      break;
    default:
      return null;
  }

  const value = clampText(text);
  const status = statusFor(item, hint);
  if (!value && !attachments.length && !annotations.length && status !== 'streaming') return null;
  const result = { id: item.id, kind, text: value, status };
  if (kind === 'user' && typeof item.clientId === 'string' && item.clientId) {
    result.clientId = item.clientId;
  }
  const rawTs = item.completedAtMs ?? item.startedAtMs ?? item.createdAt ?? item.created_at ?? item.timestamp;
  if (rawTs !== undefined && rawTs !== null) {
    let sec = 0;
    if (typeof rawTs === 'number' && Number.isFinite(rawTs)) {
      sec = rawTs > 1e12 ? Math.floor(rawTs / 1000) : Math.floor(rawTs);
    } else if (typeof rawTs === 'string' && rawTs.trim()) {
      const n = Number(rawTs);
      if (Number.isFinite(n) && n > 0) sec = n > 1e12 ? Math.floor(n / 1000) : Math.floor(n);
      else {
        const parsed = Date.parse(rawTs);
        if (Number.isFinite(parsed)) sec = Math.floor(parsed / 1000);
      }
    }
    if (sec > 0) result.createdAt = sec;
  }
  if (title && kind !== 'user' && kind !== 'assistant') result.title = clampText(title);
  if (detail) result.detail = clampText(detail);
  if (attachments.length) result.attachments = attachments;
  if (annotations.length) result.annotations = annotations.map(clampText);
  if (parsedChanges) {
    result.changes = parsedChanges;
    result.additions = totalAdditions;
    result.deletions = totalDeletions;
  }
  if (subagentMeta) {
    result.subagent = subagentMeta;
  }
  return result;
}

export const visibleItemTypes = [
  'userMessage',
  'agentMessage',
  'plan',
  'reasoning',
  'commandExecution',
  'fileChange',
  'mcpToolCall',
  'dynamicToolCall',
  'webSearch',
  'subAgentActivity',
  'collabAgentToolCall',
  'contextCompaction',
];

export function boundDelta(existing, text) {
  if (typeof text !== 'string' || existing.length >= MAX_MESSAGE_CHARS) return '';
  const remaining = MAX_MESSAGE_CHARS - existing.length;
  return text.length <= remaining ? text : safeSlice(text, remaining) + '\n…（内容已截短）';
}
