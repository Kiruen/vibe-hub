import { execFileSync, spawn } from 'node:child_process';
import { existsSync, readdirSync, statSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { EventEmitter } from 'node:events';

export class RpcError extends Error {
  constructor(method, rpcError) {
    super(rpcError?.message || 'Codex rejected the request');
    this.method = method;
    this.code = rpcError?.code;
  }
}

const RUNTIME_CHECK_INTERVAL = 30_000;
const RUNTIME_IDLE_TIME = 5_000;

function runtimeFile(path) {
  try {
    const file = statSync(path, { throwIfNoEntry: false });
    if (file?.isFile() && file.size > 0) return file;
  } catch {
    // A desktop update can rename or remove a cache directory while we scan it.
  }
  return null;
}

function windowsRuntime(binary) {
  const files = [binary, ...['codex-code-mode-host.exe', 'codex-command-runner.exe']
    .map(name => join(dirname(binary), name))].map(runtimeFile);
  if (files.some(file => !file)) return null;
  return {
    binary,
    updatedAt: files[0].mtimeMs,
    key: JSON.stringify([binary, ...files.map(file => [file.mtimeMs, file.size, file.ino])]),
  };
}

export function resolveCodexRuntimes(env = process.env, platform = process.platform) {
  const runtimes = [];
  if (env.CODEX_BIN) {
    const binary = resolve(env.CODEX_BIN);
    const file = runtimeFile(binary);
    if (file) runtimes.push({ binary, key: JSON.stringify([binary, file.mtimeMs, file.size, file.ino]) });
  }
  if (platform === 'win32' && env.LOCALAPPDATA) {
    const binRoot = join(env.LOCALAPPDATA, 'OpenAI', 'Codex', 'bin');
    let directories = [];
    try { directories = readdirSync(binRoot); } catch {}
    const cached = [binRoot, ...directories.map(name => join(binRoot, name))]
      .map(directory => windowsRuntime(join(directory, 'codex.exe')))
      .filter(Boolean)
      .sort((a, b) => b.updatedAt - a.updatedAt);
    runtimes.push(...cached);
  }
  runtimes.push({ binary: 'codex', key: 'codex' });
  const seen = new Set();
  return runtimes.filter(({ binary }) => {
    if (seen.has(binary)) return false;
    seen.add(binary);
    return true;
  });
}

export function resolveCodexBinary() {
  return resolveCodexRuntimes()[0].binary;
}

export function resolveDesktopCodexBinary(env = process.env, platform = process.platform) {
  if (env.CODEX_BIN) {
    const binary = resolve(env.CODEX_BIN);
    if (runtimeFile(binary)) return binary;
  }
  if (platform === 'win32') {
    try {
      const installLocation = execFileSync(
        'powershell.exe',
        [
          '-NoProfile',
          '-Command',
          '(Get-AppxPackage OpenAI.Codex | Sort-Object Version -Descending | Select-Object -First 1).InstallLocation',
        ],
        { encoding: 'utf8', timeout: 5000, windowsHide: true, stdio: ['ignore', 'pipe', 'ignore'] },
      ).trim();
      if (installLocation) {
        const bundled = join(installLocation, 'app', 'resources', 'codex.exe');
        if (windowsRuntime(bundled)) return bundled;
      }
    } catch {
      // Fall back to LOCALAPPDATA / PATH discovery below.
    }
  }
  return resolveCodexBinary();
}

export class AppServer extends EventEmitter {
  constructor(home, resolveRuntimes = resolveCodexRuntimes) {
    super();
    this.home = home;
    this.resolveRuntimes = resolveRuntimes;
    this.serial = 0;
    this.pending = new Map();
    this.activeTurns = new Set();
    this.ready = null;
    this.child = null;
    this.transport = null;
    this.lastActivity = 0;
    this.nextRuntimeCheck = 0;
    this.preferredRuntime = null;
  }

  ensure() {
    const now = Date.now();
    if (this.transport === 'stdio' && now >= this.nextRuntimeCheck &&
        now - this.lastActivity >= RUNTIME_IDLE_TIME && !this.pending.size && !this.activeTurns.size) {
      this.nextRuntimeCheck = now + RUNTIME_CHECK_INTERVAL;
      const runtimes = this.resolveRuntimes();
      if (this.preferredRuntime !== runtimes[0].key) {
        this.ready = this.replaceRuntime(runtimes);
      }
    }
    this.ready ??= this.start();
    return this.ready;
  }

  start(runtimes) {
    return this.connect(runtimes).catch((error) => {
      this.ready = null;
      throw error;
    });
  }

  async replaceRuntime(runtimes) {
    const previous = this.child;
    this.transport = null;
    // Serialize callers behind the replacement handshake. Closing a stdio server
    // at idle also releases its writers before the new server resumes a thread.
    try {
      const exited = (previous.exitCode !== null && previous.exitCode !== undefined) ||
          (previous.signalCode !== null && previous.signalCode !== undefined)
        ? true
        : await new Promise(resolveExit => {
        const onExit = () => {
          clearTimeout(timer);
          resolveExit(true);
        };
        const timer = setTimeout(() => {
          previous.off('exit', onExit);
          resolveExit(false);
        }, 5000);
        previous.once('exit', onExit);
        previous.kill();
      });
      if (!exited && this.child === previous) {
        this.transport = 'stdio';
        console.warn('[rpc] deferred runtime update while the old Codex process is still running');
        return;
      }
      await this.connect(runtimes);
    } catch (error) {
      this.ready = null;
      throw error;
    }
  }

  async connect(runtimes = this.resolveRuntimes()) {
    const override = process.env.CODEX_APP_SERVER_SOCKET;
    const sock = override || join(this.home, 'app-server-control', 'app-server-control.sock');
    let lastError;
    if (override || existsSync(sock)) {
      for (const { binary } of runtimes) {
        try {
          await this.open(binary, ['app-server', 'proxy', '--sock', sock], 2_500);
          this.transport = 'socket';
          console.log('[rpc] connected to local codex socket:', sock);
          return;
        } catch (error) {
          lastError = error;
        }
      }
      if (override) throw lastError;
    }
    for (const [index, { binary }] of runtimes.entries()) {
      try {
        await this.open(binary,
          ['-c', 'thread_unload_delay_secs=2', 'app-server', '--listen', 'stdio://', '--disable', 'remote_control'],
          index < runtimes.length - 1 ? 7_500 : 20_000);
        this.transport = 'stdio';
        this.preferredRuntime = runtimes[0].key;
        this.nextRuntimeCheck = Date.now() + RUNTIME_CHECK_INTERVAL;
        console.log('[rpc] connected to codex stdio:', binary);
        return;
      } catch (error) {
        lastError = error;
        console.warn('[rpc] Codex startup failed:', error.message);
      }
    }
    throw lastError;
  }

  async open(binary, args, timeout) {
    const env = { ...process.env, CODEX_HOME: this.home };
    for (const key of Object.keys(env)) {
      if (/^(?:RELAY_URL|BRIDGE_TOKEN|ACCESS_TOKEN|DIRECT_TOKEN|BRIDGE_ID|BRIDGE_NAME)$/i.test(key)) {
        delete env[key];
      }
    }
    const child = spawn(binary, args, {
      windowsHide: true,
      stdio: ['pipe', 'pipe', 'pipe'],
      env,
    });
    this.child = child;
    this.stderrTail = '';
    child.stderr.on('data', (chunk) => {
      this.stderrTail = (this.stderrTail + chunk.toString('utf8')).slice(-8192);
    });
    child.stdin.on('error', () => {});
    const stream = createInterface({ input: child.stdout });
    stream.on('line', (line) => {
      if (this.child !== child) return;
      try {
        this.handle(JSON.parse(line));
      } catch {}
    });
    let initialized = false;
    const reset = () => {
      if (this.child !== child) return;
      this.child = null;
      if (initialized && this.transport) this.ready = null;
      this.transport = null;
      this.activeTurns.clear();
      for (const { reject, timer } of this.pending.values()) {
        clearTimeout(timer);
        reject(Object.assign(new Error('本机 Codex 进程已断开，请核对送达状态'), { uncertain: true }));
      }
      this.pending.clear();
      this.emit('disconnect');
    };
    child.once('error', reset);
    child.once('exit', reset);
    try {
      await this.call(
        'initialize',
        {
          clientInfo: { name: 'vibe_hub', title: 'VibeHub', version: '2.3.0' },
          capabilities: { experimentalApi: true },
        },
        timeout,
      );
      this.write({ method: 'initialized' });
      initialized = true;
    } catch (error) {
      child.kill();
      throw new Error(`无法启动本机 Codex (${binary})`, { cause: error });
    }
  }

  write(record) {
    if (!this.child?.stdin.writable) throw new Error('本机 Codex 应用服务未连接');
    this.child.stdin.write(JSON.stringify(record) + '\n');
  }

  call(method, params, timeout = 25_000) {
    if (/^(turn\/|thread\/(?:start|resume|fork|unsubscribe)$)/.test(method)) {
      this.lastActivity = Date.now();
    }
    return new Promise((resolve, reject) => {
      const id = ++this.serial;
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(Object.assign(new Error('本机 Codex 请求超时，请核对送达状态'), { uncertain: true }));
      }, timeout);
      this.pending.set(id, { method, resolve, reject, timer });
      try {
        this.write({ id, method, params });
      } catch (error) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(error);
      }
    });
  }

  handle(record) {
    if (record.method && record.id !== undefined) {
      const child = this.child;
      const reply = result => {
        if (child !== this.child) throw new Error('请求已过期');
        this.write({ id: record.id, result });
      };
      for (const handler of this.listeners('clientRequest')) {
        try {
          if (handler(record, reply) !== false) return;
        } catch (err) {
          this.write({ id: record.id, error: { code: -32603, message: String(err?.message || err) } });
          return;
        }
      }

      const approvals = {
        'item/commandExecution/requestApproval': { decision: 'decline' },
        'item/fileChange/requestApproval': { decision: 'decline' },
        'item/permissions/requestApproval': { permissions: {}, scope: 'turn' },
        'item/tool/requestUserInput': { answers: {} },
        'mcpServer/elicitation/request': { action: 'decline' },
        applyPatchApproval: { decision: 'denied' },
        execCommandApproval: { decision: 'denied' },
      };
      const result = Object.hasOwn(approvals, record.method) ? approvals[record.method] : null;
      if (result) {
        this.write({ id: record.id, result });
      } else {
        this.write({ id: record.id, error: { code: -32601, message: 'Unsupported client request' } });
      }
      return;
    }
    if (record.method) {
      const turnId = record.params?.turn?.id;
      if (turnId && record.method === 'turn/started') {
        this.activeTurns.add(turnId);
        this.lastActivity = Date.now();
      }
      if (turnId && record.method === 'turn/completed') {
        this.activeTurns.delete(turnId);
        this.lastActivity = Date.now();
      }
      this.emit('notification', record.method, record.params ?? {});
      return;
    }
    const request = this.pending.get(record.id);
    if (!request) return;
    clearTimeout(request.timer);
    this.pending.delete(record.id);
    if (record.error) {
      request.reject(new RpcError(request.method, record.error));
    } else {
      request.resolve(record.result);
    }
  }

  close() {
    this.child?.stdin.end();
    this.child?.kill();
  }
}
