import { spawn } from 'node:child_process';
import { StringDecoder } from 'node:string_decoder';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

function entryExists(entryPath, fileExists) {
  if (!entryPath) return false;
  if (fileExists(entryPath)) return true;
  // Electron .asar archives are virtual directories to Electron, not plain Node.js fs.
  const asarMatch = entryPath.match(/\.asar(?:[\\/]|$)/i);
  if (asarMatch && asarMatch.index > 0) {
    const asarFile = entryPath.slice(0, asarMatch.index + 5);
    return fileExists(asarFile);
  }
  return false;
}

/**
 * Locate the official T3 Code CLI launcher on this host.
 * Prefers invoking the Electron binary directly with ELECTRON_RUN_AS_NODE=1
 * so arguments and stdin are passed without cmd.exe quoting pitfalls.
 */
export function resolveT3CliCommand({
  env = process.env,
  home = homedir(),
  fileExists = existsSync,
  readText = (p) => readFileSync(p, 'utf8'),
} = {}) {
  const t3Home = env.T3CODE_HOME || join(home, '.t3');
  const defaultExe = join(home, 'AppData', 'Local', 'Programs', 't3code', 'T3 Code (Beta).exe');
  const defaultEntry = join(
    home,
    'AppData',
    'Local',
    'Programs',
    't3code',
    'resources',
    'server.asar',
    'apps',
    'server',
    'dist',
    'bin.mjs',
  );

  // Parse the official t3.cmd wrapper if present so updates/relocations are picked up automatically.
  const cmdCandidates = [env.T3CODE_CLI_PATH, join(t3Home, 'bin', 't3.cmd')].filter(Boolean);
  for (const cmdPath of cmdCandidates) {
    if (!fileExists(cmdPath)) continue;
    try {
      const content = readText(cmdPath);
      const match = content.match(/"([^"]*T3 Code[^"]*\.exe)"\s+"([^"]*bin\.mjs)"/i);
      if (match && fileExists(match[1]) && entryExists(match[2], fileExists)) {
        return {
          command: match[1],
          prefixArgs: [match[2]],
          env: {
            ...env,
            T3CODE_HOME: t3Home,
            ELECTRON_RUN_AS_NODE: '1',
            T3CODE_DESKTOP_CLI_LAUNCHER: '1',
          },
        };
      }
    } catch {}
  }

  if (fileExists(defaultExe) && entryExists(defaultEntry, fileExists)) {
    return {
      command: defaultExe,
      prefixArgs: [defaultEntry],
      env: {
        ...env,
        T3CODE_HOME: t3Home,
        ELECTRON_RUN_AS_NODE: '1',
        T3CODE_DESKTOP_CLI_LAUNCHER: '1',
      },
    };
  }

  return null;
}

export function createT3CliClient({
  spawnProcess = spawn,
  resolveCommand = resolveT3CliCommand,
  timeoutMs = 30_000,
} = {}) {
  function isAvailable() {
    return Boolean(resolveCommand());
  }

  function run(args, { stdinText = null, timeout = timeoutMs } = {}) {
    const spec = resolveCommand();
    if (!spec) {
      return Promise.reject(new Error('未找到本机 T3 Code CLI，请确认已安装并至少打开过一次 T3 Code'));
    }

    return new Promise((resolve, reject) => {
      const child = spawnProcess(spec.command, [...spec.prefixArgs, ...args], {
        env: spec.env,
        windowsHide: true,
        stdio: ['pipe', 'pipe', 'pipe'],
      });

      const MAX_OUTPUT = 256 * 1024;
      const outDec = new StringDecoder('utf8');
      const errDec = new StringDecoder('utf8');
      let stdout = '';
      let stderr = '';
      let settled = false;

      const timer = setTimeout(() => {
        if (settled) return;
        settled = true;
        try {
          if (process.platform === 'win32' && child.pid) {
            spawn('taskkill', ['/PID', String(child.pid), '/T', '/F'], { windowsHide: true, stdio: 'ignore' });
          } else {
            child.kill();
          }
        } catch {}
        reject(new Error(`调用 T3 CLI 超时（${Math.round(timeout / 1000)} 秒）`));
      }, timeout);

      child.stdout?.on('data', (chunk) => {
        if (stdout.length < MAX_OUTPUT) stdout += outDec.write(chunk).slice(0, MAX_OUTPUT - stdout.length);
      });
      child.stderr?.on('data', (chunk) => {
        if (stderr.length < MAX_OUTPUT) stderr += errDec.write(chunk).slice(0, MAX_OUTPUT - stderr.length);
      });
      child.stdin?.on('error', () => {});

      child.on('error', (err) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        reject(new Error(`启动 T3 CLI 失败: ${err.message}`));
      });

      child.on('close', (code) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        stdout += outDec.end();
        stderr += errDec.end();
        if (code !== 0) {
          const detail = (stderr || stdout || `退出码 ${code}`).trim().slice(0, 300);
          reject(new Error(`T3 发送失败：${detail}`));
          return;
        }
        resolve({ stdout: stdout.trim(), stderr: stderr.trim() });
      });

      if (stdinText !== null && stdinText !== undefined) {
        child.stdin?.end(String(stdinText), 'utf8');
      } else {
        child.stdin?.end();
      }
    });
  }

  async function sendMessage(threadId, message) {
    const rawId = String(threadId || '').replace(/^t3:/, '').trim();
    if (!rawId) throw new Error('缺少 T3 会话 ID');
    const text = String(message ?? '').trim();
    if (!text) throw new Error('消息不能为空');

    const { stdout } = await run(['thread', 'send', rawId, '-', '--json'], {
      stdinText: text,
    });

    let data = null;
    try {
      data = stdout ? JSON.parse(stdout) : null;
    } catch {}
    return { rawId, data, stdout };
  }

  return {
    isAvailable,
    sendMessage,
    run,
  };
}
