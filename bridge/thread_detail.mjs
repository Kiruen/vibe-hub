import { execFile } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { basename, join } from 'node:path';
import { classifyUserMessage, cleanAssistantMessage } from './message_stats.mjs';

const gitCache = new Map(); // cwd -> { ts, repos }
const GIT_CACHE_TTL_MS = 15_000;
const GIT_CMD_TIMEOUT_MS = 2_000;
const MAX_REPOS = 40;

function cleanPath(raw) {
  return String(raw || '')
    .replace(/^\\\\\?\\UNC\\/i, '\\\\')
    .replace(/^\\\\\?\\/, '')
    .trim();
}

function runGit(cwd, args) {
  return new Promise((resolve) => {
    execFile(
      'git',
      ['-C', cwd, ...args],
      { timeout: GIT_CMD_TIMEOUT_MS, windowsHide: true, maxBuffer: 512 * 1024 },
      (err, stdout) => {
        if (err) resolve(null);
        else resolve(String(stdout || ''));
      },
    );
  });
}

async function inspectOneRepo(repoPath) {
  const [branchOut, numstatOut, statusOut] = await Promise.all([
    runGit(repoPath, ['rev-parse', '--abbrev-ref', 'HEAD']),
    runGit(repoPath, ['diff', '--numstat', 'HEAD']),
    runGit(repoPath, ['status', '--porcelain', '--untracked-files=normal']),
  ]);
  if (branchOut === null && statusOut === null) return null;
  let branch = String(branchOut || '').trim();
  if (branch === 'HEAD') {
    const shortSha = await runGit(repoPath, ['rev-parse', '--short', 'HEAD']);
    branch = shortSha ? shortSha.trim() : 'detached';
  }
  let additions = 0;
  let deletions = 0;
  let diffFiles = 0;
  if (numstatOut) {
    for (const line of numstatOut.split(/\r?\n/)) {
      if (!line.trim()) continue;
      const parts = line.split('\t');
      if (parts.length < 3) continue;
      diffFiles++;
      const a = Number.parseInt(parts[0], 10);
      const d = Number.parseInt(parts[1], 10);
      if (Number.isFinite(a)) additions += a;
      if (Number.isFinite(d)) deletions += d;
    }
  }
  const statusLines = statusOut
    ? statusOut.split(/\r?\n/).filter((l) => l.trim().length > 0)
    : [];
  const changedFiles = Math.max(diffFiles, statusLines.length);
  return {
    name: basename(repoPath.replace(/[\\/]+$/, '')) || repoPath,
    path: repoPath,
    branch: branch || '',
    dirty: changedFiles > 0,
    changedFiles,
    additions,
    deletions,
  };
}

export async function inspectGitRepos(rawCwd, { force = false, focusHints = [] } = {}) {
  const cwd = cleanPath(rawCwd);
  if (!cwd) return [];
  const norm = cwd.replace(/\\/g, '/').toLowerCase();
  if (norm.includes('/.codex/gemini-chats') || norm.includes('/.codex/chatgpt-chats')) {
    return [];
  }
  const now = Date.now();
  let repos;
  const cached = gitCache.get(norm);
  if (!force && cached && now - cached.ts < GIT_CACHE_TTL_MS) {
    repos = cached.repos;
  } else {
    if (!existsSync(cwd)) return [];
    const candidates = [];
    if (existsSync(join(cwd, '.git'))) {
      candidates.push(cwd);
    } else {
      try {
        const entries = readdirSync(cwd, { withFileTypes: true });
        for (const ent of entries) {
          if (!ent.isDirectory()) continue;
          if (ent.name.startsWith('.') || ent.name === 'node_modules') continue;
          const child = join(cwd, ent.name);
          if (existsSync(join(child, '.git'))) {
            candidates.push(child);
            if (candidates.length >= MAX_REPOS) break;
          }
        }
      } catch {}
    }
    if (!candidates.length) {
      gitCache.set(norm, { ts: now, repos: [] });
      return [];
    }
    repos = (await Promise.all(candidates.map((dir) => inspectOneRepo(dir)))).filter(Boolean);
    if (gitCache.size > 60) {
      gitCache.delete(gitCache.keys().next().value);
    }
    gitCache.set(norm, { ts: now, repos });
  }
  const hintBlob = focusHints.filter(Boolean).join('\n').toLowerCase();
  const decorated = repos.map((r) => {
    const nm = String(r.name || '').toLowerCase();
    const mentioned = Boolean(hintBlob && nm.length >= 3 && hintBlob.includes(nm));
    return mentioned ? { ...r, mentioned: true } : { ...r, mentioned: false };
  });
  decorated.sort((a, b) => {
    if (a.mentioned !== b.mentioned) return a.mentioned ? -1 : 1;
    const da = a.additions + a.deletions + a.changedFiles;
    const db = b.additions + b.deletions + b.changedFiles;
    if (da > 0 !== db > 0) return db > 0 ? 1 : -1;
    if (da !== db) return db - da;
    return a.name.localeCompare(b.name);
  });
  return decorated;
}

export function normalizeSubagentStatus(raw) {
  const s = String(raw || '').trim().toLowerCase();
  if (['running', 'in_progress', 'inprogress', 'starting', 'waiting', 'queued', 'pending', 'streaming', 'started'].includes(s)) {
    return 'inProgress';
  }
  if (['failed', 'error', 'cancelled', 'canceled', 'interrupted'].includes(s)) {
    return 'failed';
  }
  return 'completed';
}

export function aggregateItemStats(items = []) {
  let messages = 0;
  let userMessages = 0;
  let assistantMessages = 0;
  let chars = 0;
  let userChars = 0;
  let assistantChars = 0;
  let automationMessages = 0;
  let automationChars = 0;
  let systemMessages = 0;
  let systemChars = 0;
  let tools = 0;
  let runningTools = 0;
  let subagents = 0;
  let activeSubagents = 0;
  const itemText = (it) => {
    if (typeof it.text === 'string') return it.text;
    if (Array.isArray(it.content)) {
      return it.content
        .filter((b) => typeof b?.text === 'string')
        .map((b) => b.text)
        .join('\n');
    }
    return '';
  };
  const files = new Map();
  for (const it of items) {
    if (!it) continue;
    if (it.kind === 'user') {
      const hasAttachments = Array.isArray(it.attachments) && it.attachments.length > 0;
      const cls = classifyUserMessage(itemText(it), { hasAttachments });
      if (cls.category === 'real_user') {
        messages++;
        userMessages++;
        chars += cls.chars;
        userChars += cls.chars;
      } else if (cls.category === 'automation') {
        automationMessages++;
        automationChars += cls.rawChars;
      } else if (cls.category === 'system') {
        systemMessages++;
        systemChars += cls.rawChars;
      }
    } else if (it.kind === 'assistant') {
      const hasAttachments = Array.isArray(it.attachments) && it.attachments.length > 0;
      const cls = cleanAssistantMessage(itemText(it), { hasAttachments });
      if (cls.category === 'assistant') {
        messages++;
        assistantMessages++;
        chars += cls.chars;
        assistantChars += cls.chars;
      } else if (cls.category === 'system') {
        systemMessages++;
        systemChars += cls.rawChars;
      }
    } else if (it.kind === 'system') {
      systemMessages++;
      systemChars += itemText(it).length;
    } else if (it.kind === 'tool') {
      tools++;
      if (it.status === 'streaming' || it.status === 'inProgress') runningTools++;
    } else if (it.kind === 'subagent') {
      subagents++;
      if (it.status === 'streaming' || it.status === 'inProgress') activeSubagents++;
    }
    if (Array.isArray(it.changes)) {
      for (const ch of it.changes) {
        if (!ch?.path) continue;
        const prev = files.get(ch.path);
        const add = Number(ch.additions) || 0;
        const del = Number(ch.deletions) || 0;
        if (!prev) {
          files.set(ch.path, { path: ch.path, additions: add, deletions: del });
        } else {
          prev.additions += add;
          prev.deletions += del;
        }
      }
    }
  }
  let additions = 0;
  let deletions = 0;
  for (const f of files.values()) {
    additions += f.additions;
    deletions += f.deletions;
  }
  return {
    messages,
    userMessages,
    assistantMessages,
    chars,
    userChars,
    assistantChars,
    automationMessages,
    automationChars,
    systemMessages,
    systemChars,
    tools,
    runningTools,
    subagents,
    activeSubagents,
    filesChanged: files.size,
    additions,
    deletions,
  };
}

export function mergeSubagents(primary = [], secondary = []) {
  const byKey = new Map();
  const keyOf = (s) => String(s?.childThreadId || s?.id || s?.title || '').trim();
  const add = (entry) => {
    if (!entry) return;
    const k = keyOf(entry);
    if (!k) return;
    const prev = byKey.get(k);
    if (!prev) {
      byKey.set(k, { ...entry });
      return;
    }
    byKey.set(k, {
      ...prev,
      title: prev.title || entry.title,
      driver: prev.driver || entry.driver,
      status: entry.status === 'inProgress' ? 'inProgress' : prev.status || entry.status,
      childThreadId: prev.childThreadId || entry.childThreadId,
      prompt: prev.prompt || entry.prompt,
      result: prev.result || entry.result,
      startedAt: prev.startedAt || entry.startedAt,
      completedAt: prev.completedAt || entry.completedAt,
      durationSec: prev.durationSec || entry.durationSec,
      messageCount: Math.max(Number(prev.messageCount) || 0, Number(entry.messageCount) || 0),
      itemCount: Math.max(Number(prev.itemCount) || 0, Number(entry.itemCount) || 0),
    });
  };
  for (const s of primary) add(s);
  for (const s of secondary) add(s);
  return [...byKey.values()].sort((a, b) => {
    const aRun = a.status === 'inProgress' ? 1 : 0;
    const bRun = b.status === 'inProgress' ? 1 : 0;
    if (aRun !== bRun) return bRun - aRun;
    return (Number(b.completedAt || b.startedAt) || 0) - (Number(a.completedAt || a.startedAt) || 0);
  });
}
