import { Worker, parentPort, workerData } from 'node:worker_threads';
import { existsSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { toMobileItem } from './presentation.mjs';
import { createT3Store } from './t3_store.mjs';
import { SemanticIndex, semanticRows } from './semantic_index.mjs';

let worker, serial = 0;
const pending = new Map();

export function recall(home, ids, text, catalog = null, mode = 'lexical') {
  const query = String(text || '').trim().slice(0, 120);
  if (mode === 'lexical' && (query.length < 2 || !ids.length)) return { hits: [] };
  if (pending.size >= 6) throw Error('历史检索繁忙');
  if (!worker) {
    const w = worker = new Worker(new URL(import.meta.url), { workerData: { home } });
    w.on('message', ({ id, hits, status }) => {
      const p = pending.get(id);
      if (!p) return;
      clearTimeout(p.timer);
      pending.delete(id);
      if (hits) p.resolve({ hits, status });
      else p.reject(Error('历史读取失败'));
    });
    w.on('error', (err) => {
      try { console.error('[recall] worker error:', err?.message || err); } catch {}
    });
    w.on('exit', () => {
      if (worker !== w) return;
      worker = null;
      for (const p of pending.values()) {
        clearTimeout(p.timer);
        p.reject(Error('历史检索退出'));
      }
      pending.clear();
    });
    w.unref();
  }
  const id = ++serial;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      if (!pending.has(id)) return;
      pending.delete(id);
      reject(Error('历史检索超时'));
    }, 15_000);
    timer.unref?.();
    pending.set(id, { resolve, reject, timer });
    worker.postMessage({ id, ids, query, catalog, mode });
  });
}

export function locate(rows, allowed, query) {
  const q = query.toLowerCase().trim();
  const parts = [...new Set(q.match(/[a-z0-9]+|[\u3400-\u9fff]+/g)?.flatMap(s =>
    /^[a-z0-9]+$/.test(s) || s.length === 1 ? [s] : Array.from({length:s.length-1}, (_,i)=>s.slice(i,i+2))) || [])];
  if (!parts.length) return [];
  const best = new Map();
  for (const row of rows) {
    if (!allowed.has(row.threadId)) continue;
    for (let base = 0; base < row.text.length; base += 360) {
      const window = row.lower.slice(base,base+480);
      const exact = window.indexOf(q);
      let at = exact;
      let score = 2;
      if (at < 0) {
        let n = 0;
        for (const part of parts) {
          const pos = window.indexOf(part);
          if (pos < 0) continue;
          n++;
          if (at < 0) at = pos;
        }
        score = n / parts.length;
        if (score < .32 || (parts.length > 2 && n < 2)) continue;
      }
      if ((best.get(row.threadId)?.score || 0) >= score) continue;
      const offset = base+at;
      const start = Math.max(0,offset-110);
      best.set(row.threadId, {
        threadId:row.threadId,itemId:row.itemId,kind:row.kind,ordinal:row.ordinal,
        offset,line:row.text.slice(0,offset).split('\n').length,
        excerpt:row.text.slice(start,offset+230),mark:offset-start,score
      });
    }
  }
  return [...best.values()].sort((a,b)=>b.score-a.score).slice(0,12);
}

if (parentPort && workerData?.home) {
  const historyPath = join(workerData.home, 'thread_history_1.sqlite');
  let db = null;
  let stmt = null;
  const openHistory = () => {
    if (stmt || !existsSync(historyPath)) return;
    try {
      db = new DatabaseSync(historyPath, { readOnly: true, timeout: 1200 });
      stmt = db.prepare("SELECT thread_id, rollout_ordinal, item_json FROM thread_items WHERE item_type IN ('userMessage','agentMessage') ORDER BY rowid DESC");
    } catch {
      try { db?.close(); } catch {}
      db = null;
      stmt = null;
    }
  };
  const t3=createT3Store(workerData.t3UserDataDir || undefined,()=>{});
  let rows=[], refreshed=0;
  let semantic, semanticRefreshed=0;
  parentPort.on('close', () => {
    try { semantic?.close?.(); } catch {}
    try { t3.close?.(); } catch {}
    try { db?.close(); } catch {}
  });
  function collect(id,item,ordinal) {
    if (!item?.text || !item.id || !['user','assistant'].includes(item.kind)) return;
    rows.push({threadId:id,itemId:item.id,kind:item.kind,ordinal,text:item.text,lower:item.text.toLowerCase()});
  }
  parentPort.on('message',async ({id,ids,query,catalog,mode})=>{
    try {
      if(mode==='index'&&semantic?.running){
        parentPort.postMessage({id,hits:[],status:semantic.status()});
        return;
      }
      if(Date.now()-refreshed>60000){
        rows=[];
        openHistory();
        if (stmt) {
          for(const r of stmt.iterate()){
            try{collect(r.thread_id,toMobileItem(JSON.parse(r.item_json)),r.rollout_ordinal);}catch{}
          }
        }
        for(const t of t3.listThreads()){
          try{
            const items=t3.readThread(t.id)?.items||[];
            for(let i=items.length-1;i>=0;i--)collect(t.id,items[i],i);
          }catch{}
        }
        refreshed=Date.now();
      }
      if (mode !== 'lexical') {
        semantic ??= new SemanticIndex(workerData.home);
        if (Date.now()-semanticRefreshed>60000 && !semantic.running) {
          semantic.update(semanticRows(Array.isArray(catalog) ? catalog : [],rows));
          semanticRefreshed=Date.now();
        }
        semantic.resume();
        const hits=mode==='semantic'?await semantic.search(query,new Set(ids)):[];
        parentPort.postMessage({id,hits,status:semantic.status()});
      } else {
        parentPort.postMessage({id,hits:locate(rows,new Set(ids),query)});
      }
    }catch{parentPort.postMessage({id});}
  });
}
