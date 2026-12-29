import { createHmac, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';

const cachedByHome = new Map();
const inflightByHome = new Map();
const encode = value => encodeURIComponent(value).replace(/[!'()*]/g, ch =>
  '%' + ch.charCodeAt(0).toString(16).toUpperCase());

export async function nlsToken(home) {
  const key = String(home || '');
  const existing = cachedByHome.get(key);
  if (existing?.expiresAt > Date.now() + 120000) return existing;
  if (inflightByHome.has(key)) return inflightByHome.get(key);
  const promise = (async () => {
    let cfg;
    try { cfg = JSON.parse(await readFile(join(home, 'jarvis-nls.json'), 'utf8')); }
    catch { throw Error('NLS credentials not configured'); }
    if (!cfg.nls_app_key) throw Error('NLS AppKey missing');
    let token = cfg.nls_token, expiresAt = Number(cfg.nls_token_expires_at);
    if (!token || !(expiresAt > Date.now() + 120000)) {
      const params = {
        AccessKeyId: cfg.nls_access_key_id, Action:'CreateToken', Format:'JSON',
        RegionId:'cn-shanghai', SignatureMethod:'HMAC-SHA1',
        SignatureNonce:randomUUID(), SignatureVersion:'1.0',
        Timestamp:new Date().toISOString().replace(/\.\d+Z$/, 'Z'), Version:'2019-02-28'
      };
      if (!params.AccessKeyId || !cfg.nls_access_key_secret) throw Error('NLS token expired');
      const query = Object.keys(params).sort().map(k => encode(k)+'='+encode(params[k])).join('&');
      const signature = createHmac('sha1',cfg.nls_access_key_secret+'&')
        .update('GET&%2F&'+encode(query)).digest('base64');
      const response = await fetch('https://nls-meta.cn-shanghai.aliyuncs.com/?Signature='+encode(signature)+'&'+query, {
        signal:AbortSignal.timeout(10000), redirect:'error'
      });
      if (!response.ok) throw Error('NLS token refresh failed');
      const data = await response.json();
      token = data.Token?.Id;
      expiresAt = Number(data.Token?.ExpireTime)*1000;
    }
    if (!token || !(expiresAt > Date.now())) throw Error('NLS token unavailable');
    const entry = {appKey:cfg.nls_app_key, token, expiresAt};
    cachedByHome.set(key, entry);
    return entry;
  })();
  inflightByHome.set(key, promise);
  try { return await promise; } finally { inflightByHome.delete(key); }
}
