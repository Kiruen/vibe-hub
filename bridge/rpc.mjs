import { spawn } from 'node:child_process';
import { existsSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { EventEmitter } from 'node:events';

export class RpcError extends Error {
  constructor(method, rpcError) {
    super(rpcError?.message || 'Codex rejected the request');
    this.method = method;
    this.code = rpcError?.code;
  }
}

export function resolveCodexBinary() {
  if (process.env.CODEX_BIN && existsSync(process.env.CODEX_BIN)) {
    return process.env.CODEX_BIN;
  }
  const localAppData = process.env.LOCALAPPDATA;
  if (localAppData) {
    const binRoot = join(localAppData, 'OpenAI', 'Codex', 'bin');
    if (existsSync(binRoot)) {
      try {
        const candidates = readdirSync(binRoot)
          .map((dir) => join(binRoot, dir, 'codex.exe'))
          .filter((p) => existsSync(p))
          .sort((a, b) => statSync(b).mtimeMs - statSync(a).mtimeMs);
        if (candidates.length > 0) return candidates[0];
      } catch {}
    }
  }
  return 'codex';
}

export class AppServer extends EventEmitter {
  constructor(home) {
    super();
    this.home = home;
    this.binary = resolveCodexBinary();
    this.serial = 0;
    this.pending = new Map();
    this.ready = null;
    this.child = null;
  }

  ensure() {
    this.ready ??= this.connect().catch((error) => {
      this.ready = null;
      throw error;
    });
    return this.ready;
  }

  async connect() {
    const override = process.env.CODEX_APP_SERVER_SOCKET;
    const sock = override || join(this.home, 'app-server-control', 'app-server-control.sock');
    if (override || existsSync(sock)) {
      try {
        await this.open(['app-server', 'proxy', '--sock', sock], 2_500);
        console.log('[rpc] connected to local codex socket:', sock);
        return;
      } catch (error) {
        if (override) throw error;
      }
    }
    await this.open(
      ['-c', 'thread_unload_delay_secs=2', 'app-server', '--listen', 'stdio://', '--disable', 'remote_control'],
      20_000,
    );
    console.log('[rpc] connected to codex stdio:', this.binary);
  }

  async open(args, timeout) {
    const env = { ...process.env, CODEX_HOME: this.home };
    for (const key of Object.keys(env)) {
      if (/^(?:RELAY_URL|BRIDGE_TOKEN|ACCESS_TOKEN|DIRECT_TOKEN|BRIDGE_ID|BRIDGE_NAME)$/i.test(key)) {
        delete env[key];
      }
    }
    const child = spawn(this.binary, args, {
      windowsHide: true,
      stdio: ['pipe', 'pipe', 'pipe'],
      env,
    });
    this.child = child;
    child.stderr.resume();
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
      if (initialized) this.ready = null;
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
      throw new Error(`无法启动本机 Codex (${this.binary})`, { cause: error });
    }
  }

  write(record) {
    if (!this.child?.stdin.writable) throw new Error('本机 Codex 应用服务未连接');
    this.child.stdin.write(JSON.stringify(record) + '\n');
  }

  call(method, params, timeout = 25_000) {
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
        if (handler(record, reply) !== false) return;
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
