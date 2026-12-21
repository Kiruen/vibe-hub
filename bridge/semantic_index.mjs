import { createHash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { existsSync, readFileSync } from 'node:fs';

export class SemanticIndex {
  constructor(home) {
    this.pauseFile = join(home,'jarvis-index.pause');
    this.config = JSON.parse(readFileSync(join(home,'jarvis-model.json'),'utf8'));
    this.db = new DatabaseSync(join(home,'jarvis-vectors.sqlite'));
    this.db.exec('CREATE TABLE IF NOT EXISTS vectors (key TEXT PRIMARY KEY, hash TEXT NOT NULL, model TEXT NOT NULL, vector BLOB NOT NULL)');
    this.read = this.db.prepare('SELECT hash,model,vector FROM vectors WHERE key=?');
    this.write = this.db.prepare('INSERT OR REPLACE INTO vectors VALUES (?,?,?,?)');
    this.rows = new Map();
    this.total = 0;
    this.lastError = '';
    this.running = false;
    this.queue = [];
  }

  async embed(input) {
    const response = await fetch(this.config.base.replace(/\/$/,'')+'/embeddings', {
      method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({model:this.config.embedding,input}),
      signal:AbortSignal.timeout(25000),redirect:'error'
    });
    if(!response.ok)throw Error('Embedding HTTP '+response.status);
    const result=await response.json();
    const vectors=result.data.sort((a,b)=>a.index-b.index).map(x=>Float32Array.from(x.embedding));
    if(vectors.length!==input.length||vectors.some(v=>!v.length||!v.every(Number.isFinite)))throw Error('Invalid vectors');
    return vectors.map(v=>{
      let sum=0;for(const n of v)sum+=n*n;
      const length=Math.sqrt(sum)||1;
      return v.map(n=>n/length);
    });
  }

  update(rows) {
    this.total=rows.length;
    this.queue=[];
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
      }else this.queue.push({key,row,hash});
    }
    for(const key of this.rows.keys())if(!keys.has(key))this.rows.delete(key);
    this.resume();
  }
  get paused(){return existsSync(this.pauseFile);}
  resume(){if(!this.running&&!this.paused&&this.queue.length)void this.build();}

  async build() {
    this.running=true;
    try {
      while(this.queue.length&&!this.paused){
        const batch=this.queue.slice(0,12);
        const vectors=await this.embed(batch.map(x=>x.row.excerpt));
        for(let i=0;i<batch.length;i++){
          const {key,row,hash}=batch[i],vector=vectors[i];
          this.write.run(key,hash,this.config.embedding,Buffer.from(vector.buffer));
          this.rows.set(key,{...row,hash,vector});
        }
        this.queue=this.queue.filter(x=>!batch.includes(x));
        this.lastError='';
        await new Promise(resolve=>setTimeout(resolve,350));
      }
    }catch(e){this.lastError=e.message;}
    finally{this.running=false;}
  }

  status(){return {indexed:this.rows.size,total:this.total,running:this.running,paused:this.paused,error:this.lastError};}

  async search(query,allowed){
    if(!this.rows.size)return [];
    const [vector]=await this.embed([query]);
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
  for(const row of messages){
    if(!allowed.has(row.threadId))continue;
    for(let offset=0;offset<row.text.length;offset+=640){
      const excerpt=row.text.slice(offset,offset+760);
      if(excerpt.trim().length<10)continue;
    result.push({threadId:row.threadId,itemId:row.itemId,kind:row.kind,ordinal:row.ordinal,
        offset,line:row.text.slice(0,offset).split('\n').length,mark:0,excerpt});
    }
  }
  return result.filter(x=>x.excerpt.trim());
}
