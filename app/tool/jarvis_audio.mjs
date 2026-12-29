// Opt-in, billable. Only synthetic clips from jarvis_synthesize.ps1.
import { randomUUID, createHash } from 'node:crypto';
import { appendFileSync, readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';
import { WebSocket } from '../../bridge/node_modules/ws/wrapper.mjs';
import { connect, urls } from './jarvis_bridge.mjs';

const dir = new URL('../build/jarvis-audio/', import.meta.url);
const file = name => new URL(name, dir);
const uuid = () => randomUUID().replaceAll('-', '');
const batch = process.argv[2];
const tail = ['tail','drain'].includes(batch);
if (!['pilot', 'outdoor', 'ui'].includes(batch) && !tail) throw Error('Specify pilot, outdoor, ui, tail or drain');
let cases = JSON.parse(readFileSync(file(tail ? 'tail-manifest.json' : batch === 'ui' ? 'ui-manifest.json' : 'manifest.json')))
  .filter(c => c.pilot === (batch === 'pilot'));
const output = file(batch + '.jsonl');
async function credentials() {
  for (const url of urls) {
    let host;
    try {
      host = await connect(url);
      const cfg = await host.call('jarvis.nlsToken', {}, 8000);
      if (cfg.appKey && cfg.token) return cfg;
    } catch { /* try the next configured bridge */ }
    finally { host?.close(); }
  }
  throw Error('No NLS provider');
}

function clip({id, pilot}) {
  const pcm = readFileSync(file(id + '.pcm'));
  const profile = pilot ? 'quiet' : ['street', 'wind', 'drop', 'gust', 'walk'][id % 5];
  // Estimate speech end before mixing; exclude the synthesizer's silence tail.
  let end = pcm.length;
  while (end >= 2 && Math.abs(pcm.readInt16LE(end - 2)) < 180) end -= 2;
  if (end < 16000) throw Error('Empty audio');
  const data = Buffer.alloc(end + 38400);
  pcm.copy(data, 0, 0, end);
  let seed = 911 + id, low = 0;
  for (let i = 0; i < data.length && !pilot; i += 2) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    const white = seed / 2147483648 - 1;
    low = low * .95 + white * .05;
    const noise = {street: 280 * white, walk: 700 * low, wind: 4500 * low,
      gust: (1800 + 7000 * Math.sin(i / 7200) ** 6) * low, drop: 120 * white}[profile];
    const drop = profile === 'drop' && i % 32000 < 1280;
    data.writeInt16LE(drop ? 0 : Math.max(-32768, Math.min(32767, data.readInt16LE(i) + noise)), i);
  }
  return {data, end, profile};
}

const cfg = await credentials();
function transcribe(c) {
  const {data, end, profile} = clip(c);
  return new Promise(resolve => {
    const ws = new WebSocket('wss://nls-gateway.cn-shanghai.aliyuncs.com/ws/v1?token=' +
      encodeURIComponent(cfg.token), {handshakeTimeout: 6000});
    const finals = [];
    const task = uuid();
    let done = false, start, lastIndex = -1, at650 = '';
    function finish(error) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      ws.terminate();
      resolve({...c, profile, source:'synthetic-nls', ...(tail?{at650}:{}),
        sha256:createHash('sha256').update(data).digest('hex'), finals, error});
    }
    const timer = setTimeout(() => finish('timeout'), 18000);
    ws.on('error', () => finish('network'));
    ws.on('close', () => finish('closed'));
    function send(name, payload) {
      ws.send(JSON.stringify({header:{appkey:cfg.appKey, namespace:'SpeechTranscriber',
        name, task_id:task, message_id:uuid()},payload}));
    }
    ws.on('open', () => send('StartTranscription', {format:'pcm', sample_rate:16000,
      enable_intermediate_result:true, enable_punctuation_prediction:true,
      enable_inverse_text_normalization:true, max_sentence_silence:650}));
    ws.on('message', async raw => {
      const {header, payload} = JSON.parse(raw);
      switch (header.name) {
        case 'TranscriptionStarted':
          start = performance.now();
          for (let i = 0; i < (batch==='drain'?end+5120:data.length); i += 1280) {
            await delay(Math.max(0, start + i / 32 - performance.now()));
            if (done) return;
            ws.send(data.subarray(i, i + 1280));
          }
          send('StopTranscription', {});
          break;
        case 'TranscriptionResultChanged':
          if(performance.now()-start-end/32<=650) at650=payload.result;
          break;
        case 'SentenceEnd':
          if (payload.index <= lastIndex) break;
          lastIndex = payload.index;
          if (payload.result?.trim()) finals.push({text:payload.result,begin:payload.begin_time,end:payload.time,
            confidence:payload.confidence ?? -1,
            ms:Math.round(performance.now() - start - end / 32)});
          break;
        case 'TranscriptionCompleted': finish(finals.length ? null : 'silence'); break;
        case 'TaskFailed': finish('service-' + header.status); break;
      }
    });
  });
}

if (process.argv.includes('--resume')) {
  const rows = readFileSync(output, 'utf8').split('\n').filter(Boolean).map(JSON.parse);
  const completed = new Set(rows.filter(r => !r.error).map(r => r.id));
  cases = cases.filter(c => !completed.has(c.id));
} else {
  appendFileSync(output, '', {flag:'wx'});
}
let n = 0, errors = 0;
async function worker() {
  let consecutive = 0;
  while (cases.length && consecutive < 3) {
    const c = cases.shift();
    const row = await transcribe(c);
    appendFileSync(output, JSON.stringify(row) + '\n');
    if (row.error) {
      errors++;
      consecutive++;
      if (row.error === 'service-40000005') cases.unshift(c);
    } else {
      consecutive = 0;
    }
    if (++n % 10 === 0 || row.error) console.log({n, errors, last:row.error});
    if (cases.length) await delay(consecutive ? 5000 * consecutive : 300);
  }
}
await worker();
console.log({n, errors, remaining:cases.length});
if (cases.length || errors) process.exitCode = 1;
