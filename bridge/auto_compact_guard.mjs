import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';

export const GUARD_SCRIPT_RELATIVE = 'scripts/block-auto-compact.mjs';
export const GUARD_STATE_FILE = 'auto_compact_guard.json';

export const GUARD_SCRIPT_SOURCE = `import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const codexHome = process.env.CODEX_HOME || path.join(os.homedir(), '.codex');
const stateFile = path.join(codexHome, '${GUARD_STATE_FILE}');

function isBlockingEnabled() {
  try {
    const raw = fs.readFileSync(stateFile, 'utf8');
    const data = JSON.parse(raw);
    return data?.blockAutoCompact !== false;
  } catch {
    return false;
  }
}

async function readStdin() {
  const chunks = [];
  for await (const chunk of process.stdin) {
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

async function main() {
  if (!isBlockingEnabled()) {
    process.exit(0);
  }
  const input = await readStdin();
  let payload = {};
  try {
    payload = input.trim() ? JSON.parse(input) : {};
  } catch {
    process.exit(0);
  }
  const trigger = String(payload.trigger || '').toLowerCase();
  if (trigger === 'auto') {
    process.stdout.write(
      JSON.stringify({
        continue: false,
        stopReason:
          'Automatic context compaction is disabled. Start a new chat or compact manually.',
      }) + '\\n',
    );
  }
  process.exit(0);
}

main().catch(() => process.exit(0));
`;

function normalizeSlash(filePath) {
  return String(filePath).replace(/\\/g, '/');
}

function readJsonSafe(filePath, fallback) {
  if (!existsSync(filePath)) return fallback;
  try {
    return JSON.parse(readFileSync(filePath, 'utf8'));
  } catch {
    return fallback;
  }
}

function hasGuardHook(hooksJson, scriptPath) {
  const preCompact = hooksJson?.hooks?.PreCompact;
  if (!Array.isArray(preCompact)) return false;
  const target = normalizeSlash(scriptPath).toLowerCase();
  return preCompact.some((entry) =>
    Array.isArray(entry?.hooks) &&
    entry.hooks.some((h) => normalizeSlash(h?.command || '').toLowerCase().includes(target)),
  );
}

export function createAutoCompactGuardManager({ codexHome, nodePath = process.execPath }) {
  const statePath = join(codexHome, GUARD_STATE_FILE);
  const hooksPath = join(codexHome, 'hooks.json');
  const scriptPath = join(codexHome, GUARD_SCRIPT_RELATIVE);

  function getStatus() {
    const state = readJsonSafe(statePath, null);
    const hooksJson = readJsonSafe(hooksPath, { hooks: {} });
    const hookInstalled = hasGuardHook(hooksJson, scriptPath);
    const blockAutoCompact = state ? state.blockAutoCompact !== false : false;
    return {
      blockAutoCompact,
      hookInstalled,
      statePath,
      hooksPath,
      scriptPath,
    };
  }

  function ensureHookInstalled() {
    mkdirSync(dirname(scriptPath), { recursive: true });
    if (!existsSync(scriptPath)) {
      writeFileSync(scriptPath, GUARD_SCRIPT_SOURCE, 'utf8');
    }
    const hooksJson = readJsonSafe(hooksPath, { hooks: {} });
    if (!hooksJson.hooks || typeof hooksJson.hooks !== 'object') {
      hooksJson.hooks = {};
    }
    if (!hasGuardHook(hooksJson, scriptPath)) {
      const cmd = `"${normalizeSlash(nodePath)}" "${normalizeSlash(scriptPath)}"`;
      const list = Array.isArray(hooksJson.hooks.PreCompact) ? hooksJson.hooks.PreCompact : [];
      list.push({
        matcher: '^auto$',
        hooks: [
          {
            type: 'command',
            command: cmd,
            timeout: 10,
          },
        ],
      });
      hooksJson.hooks.PreCompact = list;
      mkdirSync(dirname(hooksPath), { recursive: true });
      writeFileSync(hooksPath, `${JSON.stringify(hooksJson, null, 2)}\n`, 'utf8');
    }
  }

  function setEnabled(enabled) {
    const blockAutoCompact = Boolean(enabled);
    if (blockAutoCompact) {
      ensureHookInstalled();
    }
    mkdirSync(dirname(statePath), { recursive: true });
    writeFileSync(
      statePath,
      `${JSON.stringify({ blockAutoCompact }, null, 2)}\n`,
      'utf8',
    );
    return getStatus();
  }

  return {
    getStatus,
    setEnabled,
  };
}
