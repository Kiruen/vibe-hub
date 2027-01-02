import { spawn } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { createInterface } from 'node:readline';
import { appendFileSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createServer } from 'node:net';
import { WebSocket } from 'ws';
import { resolveDesktopCodexBinary } from './rpc.mjs';
import { ownerManifest } from './desktop_owner.mjs';

const args = process.argv.slice(2);
const binary = resolveDesktopCodexBinary();
const codexDir = process.env.CODEX_HOME || join(homedir(), '.codex');
const logPath = join(codexDir, 'vibe-hub-desktop-launcher.log');
function logEvent(message) {
  try {
    mkdirSync(codexDir, { recursive: true });
    appendFileSync(logPath, `${new Date().toISOString()} ${message}\n`);
  } catch {}
}
// Preserve the desktop's startup arguments and environment, including its
// dynamic MCP bindings. Only intercept its ordinary stdio app-server.
const FLAGS_WITH_VALUE = new Set(['--config', '-c', '--profile', '-p', '--model', '-m', '--cd', '-C', '--sandbox', '-s', '--ask-for-approval', '-a', '--listen', '--startup-client-info']);
const ONE_SHOT_FLAGS = new Set(['--help', '-h', '--version', '-V', '--print-startup-config', '--startup-oauth']);
const index = args.findIndex((arg, i) => arg === 'app-server' && (i === 0 || !FLAGS_WITH_VALUE.has(args[i - 1])));
const subcommand = args[index + 1];
const stdio = index >= 0 && (!subcommand || subcommand.startsWith('-')) &&
  !args.some((arg, i) => ONE_SHOT_FLAGS.has(arg) && (i === 0 || !FLAGS_WITH_VALUE.has(args[i - 1]))) &&
  !args.some((arg, i) => arg === '--listen' && args[i + 1] !== 'stdio://' ||
    arg.startsWith('--listen=') && arg !== '--listen=stdio://');
const env = { ...process.env, CODEX_CLI_PATH: binary };

if (!stdio) {
  const child = spawn(binary, args, { env, stdio: 'inherit', windowsHide: true });
  child.on('error', error => { console.error(error.message); process.exitCode = 1; });
  child.on('exit', code => { process.exitCode = code ?? 1; });
} else {
  await launchShared();
}

async function freePort() {
  const server = createServer();
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  return port;
}

async function launchShared() {
  const url = 'ws://127.0.0.1:' + await freePort();
  const token = randomBytes(32).toString('hex');
  const manifest = ownerManifest(codexDir);
  const activeTurns = new Map();
  const startingTurns = new Map();
  const serverArgs = [];
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--listen' && args[i + 1] === 'stdio://') { i++; continue; }
    if (args[i] === '--listen=stdio://' || args[i] === '--stdio') continue;
    serverArgs.push(args[i]);
  }
  serverArgs.push('--listen', url, '--ws-auth', 'capability-token',
    '--ws-token-sha256', createHash('sha256').update(token).digest('hex'));
  let socket;
  let lines;
  let stopped = false;
  let connected = false;
  const earlyLines = [];
  let stdinClosed = false;
  lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  const forwardLine = line => {
    if (!line.trim()) return;
    try {
      const { id, method, params } = JSON.parse(line);
      if (method === 'turn/start' && params?.threadId && id != null) {
        if (startingTurns.size >= 200) startingTurns.delete(startingTurns.keys().next().value);
        startingTurns.set(id, params.threadId);
      }
    } catch {}
    socket.send(line);
  };
  lines.on('line', line => {
    if (socket && socket.readyState === WebSocket.OPEN && connected) {
      forwardLine(line);
    } else if (earlyLines.length < 500) {
      earlyLines.push(line);
    }
  });
  lines.on('close', () => {
    stdinClosed = true;
    if (connected) stop();
  });
  logEvent(`starting binary=${binary} args=${JSON.stringify(serverArgs)}`);

  const child = spawn(binary, serverArgs, {
    env, stdio: ['ignore', 'ignore', 'inherit'], windowsHide: true,
  });
  const launcherPid = Number(process.env.VIBE_HUB_LAUNCHER_PID);
  const watchdog = setInterval(() => {
    if (!launcherPid) return;
    try { process.kill(launcherPid, 0); } catch { stop(); }
  }, 1000);
  watchdog.unref();
  function stop(code = 0) {
    if (stopped) return;
    stopped = true;
    clearInterval(watchdog);
    lines?.close();
    process.stdin.pause();
    socket?.terminate();
    if (!child.killed) child.kill();
    try {
      const current = JSON.parse(readFileSync(manifest, 'utf8'));
      if (current.pid === process.pid) rmSync(manifest);
    } catch {}
    process.exitCode = code;
  }
  child.once('error', () => stop(1));
  child.once('exit', code => stop(code ?? 1));
  process.once('SIGINT', () => stop());
  process.once('SIGTERM', () => stop());

  for (let attempt = 0; attempt < 60 && !stopped; attempt++) {
    socket = new WebSocket(url, {
      headers: { Authorization: 'Bearer ' + token },
      handshakeTimeout: 2000,
      perMessageDeflate: false,
    });
    const opened = await new Promise(resolve => {
      socket.once('open', () => resolve(true));
      socket.once('error', () => resolve(false));
      socket.once('close', () => resolve(false));
    });
    if (opened) { connected = true; break; }
    socket.removeAllListeners();
    try { socket.terminate(); } catch {}
    socket = null;
    await new Promise(resolve => setTimeout(resolve, 150));
  }
    if (!connected || stopped) {
      logEvent(`failed to connect ws=${url} stopped=${stopped}`);
      stop(1);
      return;
    }
    socket.on('error', err => { logEvent(`ws error: ${err?.message || err}`); stop(1); });
    socket.on('close', (code, reason) => { logEvent(`ws close code=${code} reason=${reason?.toString?.() || ''}`); stop(1); });
  socket.on('message', data => {
    try {
      const { id, method, params, result } = JSON.parse(data.toString());
      if (!method && startingTurns.has(id)) {
        const threadId = startingTurns.get(id);
        startingTurns.delete(id);
        if (result?.turn?.status === 'inProgress' && result.turn.id) {
          activeTurns.set(threadId, result.turn.id);
          publish();
        }
      } else if (method === 'turn/started' && params?.threadId && params.turn?.id) {
        activeTurns.set(params.threadId, params.turn.id);
        publish();
      } else if (method === 'turn/completed' && activeTurns.get(params?.threadId) === params?.turn?.id) {
        activeTurns.delete(params.threadId);
        publish();
      }
    } catch {}
    if (!process.stdout.write(data.toString() + '\n')) {
      socket.pause();
      process.stdout.once('drain', () => socket.resume());
    }
  });
  process.stdout.on('error', () => stop(1));
  function publish() {
    const temporary = manifest + '.' + process.pid + '.tmp';
    try {
      mkdirSync(codexDir, { recursive: true });
      writeFileSync(temporary, JSON.stringify({ url, token, pid: process.pid,
        activeTurns: Object.fromEntries(activeTurns) }), { mode: 0o600 });
      renameSync(temporary, manifest);
    } catch (error) {
      try { rmSync(temporary, { force: true }); } catch {}
      console.error('[desktop-owner] could not publish local endpoint:', error.code);
    }
  }
  publish();
  logEvent(`ready ws=${url} flushedEarlyLines=${earlyLines.length}`);
  while (earlyLines.length > 0 && socket.readyState === WebSocket.OPEN) {
    forwardLine(earlyLines.shift());
  }
  if (stdinClosed) stop();
}
