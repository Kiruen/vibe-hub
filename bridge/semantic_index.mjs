import { createHash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { existsSync, readFileSync } from 'node:fs';

export class SemanticIndex {
  constructor(home) {
    this.pauseFile = join(home,'jarvis-index.pause');
    this.config = JSON.parse(readFileSync(join(home,'jarvis-model.json'),'utf8'));
    this.db = new DatabaseSync(join(home,'jarvis-vectors.sqlite'));
    try { this.db.exec('PRAGMA busy_timeout = 3000; PRAGMA journal_mode = WAL;'); } catch {}
    this.db.exec('CREATE TABLE IF NOT EXISTS vectors (key TEXT PRIMARY KEY, hash TEXT NOT NULL, model TEXT NOT NULL, vector BLOB NOT NULL)');
    this.db.exec('CREATE INDEX IF NOT EXISTS vectors_content ON vectors(model,hash)');
    this.db.exec('CREATE TABLE IF NOT EXISTS rejected_vectors (model TEXT NOT NULL, hash TEXT NOT NULL, retry_at INTEGER NOT NULL, PRIMARY KEY(model,hash))');
    this.pruneRejected = this.db.prepare('DELETE FROM rejected_vectors WHERE retry_at <= ?');
    this.read = this.db.prepare('SELECT hash,model,vector FROM vectors WHERE key=?');
    this.write = this.db.prepare('INSERT OR REPLACE INTO vectors VALUES (?,?,?,?)');
    this.byHash = this.db.prepare('SELECT vector FROM vectors WHERE model=? AND hash=? LIMIT 1');
    this.rejected = this.db.prepare('SELECT retry_at FROM rejected_vectors WHERE model=? AND hash=?');
    this.rejectVector = this.db.prepare('INSERT OR REPLACE INTO rejected_vectors VALUES (?,?,?)');
    this.clearRejected = this.db.prepare('DELETE FROM rejected_vectors WHERE model=? AND hash=?');
    this.failed = new Set();
    this.rows = new Map();
    this.total = 0;
    this.lastError = '';
    this.running = false;
    this.queue = [];
    this.batchSize = 48;
    this.searches = 0;
  }

  async embed(input) {
    const response = await fetch(this.config.base.replace(/\/$/,'')+'/embeddings', {
      method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({model:this.config.embedding,input:input.map(text=>text.toWellFormed().replace(/[\x00-\x08\x0b\x0c\x0e-\x1f]/g,' '))}),
      signal:AbortSignal.timeout(25000),redirect:'error'
    });
    if(!response.ok){
      const error=Error('Embedding HTTP '+response.status);
      error.status=response.status;
      throw error;
    }
    const result=await response.json();
    if(!Array.isArray(result?.data))throw Error('Invalid embedding response');
    const vectors=result.data.sort((a,b)=>a.index-b.index).map(x=>Float32Array.from(x.embedding));
    if(vectors.length!==input.length||vectors.some(v=>!v.length||!v.every(Number.isFinite)))throw Error('Invalid vectors');
    return vectors.map(v=>{
      let sum=0;for(const n of v)sum+=n*n;
      const length=Math.sqrt(sum)||1;
      return v.map(n=>n/length);
    });
  }

  update(rows) {
    try { this.pruneRejected.run(Date.now()); } catch {}
    this.total=rows.length;
    this.queue=[];
    this.failed.clear();
    const keys=new Set();
    for(const row of rows){
      const key=row.threadId+'::'+row.itemId+'::'+row.offset;
      keys.add(key);
      const hash=createHash('sha256').update(row.excerpt).digest('hex');
      const existing=this.rows.get(key);
      if(existing?.hash===hash)continue;
      this.rows.delete(key);
      const saved=this.read.get(key);
      if(saved?.hash===hash&&saved.model===this.config.embedding){
        const bytes=Buffer.from(saved.vector);
        const vector=new Float32Array(bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.byteLength));
        this.rows.set(key,{...row,hash,vector});
      }else if((this.rejected.get(this.config.embedding,hash)?.retry_at??0)>Date.now()){
        this.failed.add(key);
      }else this.queue.push({key,row,hash});
    }
    for(const key of this.rows.keys())if(!keys.has(key))this.rows.delete(key);
    this.resume();
  }
  get paused(){return existsSync(this.pauseFile);}
  resume(){if(!this.running&&!this.paused&&this.queue.length)void this.build();}

  async embedRecover(entries, vectorsByHash) {
    if(!entries.length)return;
    try {
      const vectors=await this.embed(entries.map(([,text])=>text));
      entries.forEach(([hash],i)=>vectorsByHash.set(hash,vectors[i]));
    } catch(error) {
      if(![400,413,422].includes(error.status))throw error;
      if(entries.length===1){
        const [hash]=entries[0];
        this.rejectVector.run(this.config.embedding,hash,Date.now()+600000);
        return;
      }
      const middle=Math.ceil(entries.length/2);
      await this.embedRecover(entries.slice(0,middle),vectorsByHash);
      await this.embedRecover(entries.slice(middle),vectorsByHash);
    }
  }

  async build() {
    this.running=true;
    try {
      while(this.queue.length&&!this.paused){
        if(this.searches>0){await new Promise(resolve=>setTimeout(resolve,150));continue;}
        const batch=this.queue.slice(0,this.batchSize);
        const missing=new Map();
        const vectorsByHash=new Map();
        for(const item of batch){
          if(vectorsByHash.has(item.hash)||missing.has(item.hash))continue;
          const saved=this.byHash.get(this.config.embedding,item.hash);
          if(saved){
            const bytes=Buffer.from(saved.vector);
            vectorsByHash.set(item.hash,new Float32Array(bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.byteLength)));
          }else missing.set(item.hash,item.row.excerpt);
        }
        if(missing.size){
          try{
            await this.embedRecover([...missing],vectorsByHash);
          }catch(e){
            if(this.batchSize>12){this.batchSize=Math.max(12,Math.floor(this.batchSize/2));continue;}
            throw e;
          }
        }
        this.db.exec('BEGIN');
        try{
        for(let i=0;i<batch.length;i++){
          const {key,row,hash}=batch[i],vector=vectorsByHash.get(hash);
          if(!vector){this.failed.add(key);continue;}
          this.write.run(key,hash,this.config.embedding,Buffer.from(vector.buffer));
          this.clearRejected.run(this.config.embedding,hash);
          this.failed.delete(key);
          this.rows.set(key,{...row,hash,vector});
        }
        this.db.exec('COMMIT');
        }catch(e){this.db.exec('ROLLBACK');throw e;}
        this.queue.splice(0,batch.length);
        if(this.batchSize<48)this.batchSize=Math.min(48,this.batchSize+6);
        this.lastError=this.failed.size?'Some inputs were rejected; retry is scheduled':'';
        await new Promise(resolve=>setTimeout(resolve,350));
      }
    }catch(e){this.lastError=e.message;}
    finally{
      this.running=false;
      if(this.queue.length&&!this.paused){
        const retry=setTimeout(()=>this.resume(),10000);
        retry.unref?.();
      }
    }
  }

  close(){try{this.db?.close();}catch{}}

  status(){return {indexed:this.rows.size,total:this.total,failed:this.failed.size,running:this.running,paused:this.paused,error:this.lastError};}

  async search(query,allowed){
    if(!this.rows.size)return [];
    this.searches++;
    let vector;
    try{[vector]=await this.embed([query]);}
    finally{this.searches--;}
    const best=new Map();
    for(const row of this.rows.values()){
      if(!allowed.has(row.threadId)||row.vector.length!==vector.length)continue;
      let score=0;
      for(let i=0;i<vector.length;i++)score+=vector[i]*row.vector[i];
      if(score<.45||(best.get(row.threadId)?.score??0)>=score)continue;
      const {vector:ignored,hash,...hit}=row;
      best.set(row.threadId,{...hit,score});
    }
    return [...best.values()].sort((a,b)=>b.score-a.score).slice(0,12);
  }
}

export function semanticRows(catalog,messages){
  const result=catalog.map(row=>({
    threadId:row.id,itemId:'',kind:'catalog',ordinal:0,offset:0,line:1,mark:0,
    excerpt:[row.title,row.preview,row.cwd].filter(Boolean).join(' ').slice(0,750)
  }));
  const allowed=new Set(catalog.map(x=>x.id));
  // User messages are most useful for recovering the user's earlier requests.
  for(const row of [...messages].sort((a,b)=>Number(b.kind==='user')-Number(a.kind==='user'))){
    if(!allowed.has(row.threadId))continue;
    let line = 1;
    let prevOffset = 0;
    for(let offset=0;offset<row.text.length;offset+=640){
      if(offset>prevOffset){
        for(let i=prevOffset;i<offset;i++)if(row.text.charCodeAt(i)===10)line++;
        prevOffset=offset;
      }
      const excerpt=row.text.slice(offset,offset+760);
      if(excerpt.trim().length<10)continue;
      result.push({threadId:row.threadId,itemId:row.itemId,kind:row.kind,ordinal:row.ordinal,
        offset,line,mark:0,excerpt});
    }
  }
  return result.filter(x=>x.excerpt.trim());
}
