import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, unlinkSync, rmdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { SemanticIndex } from '../semantic_index.mjs';

test('a rejected embedding is isolated and valid neighbors persist', async () => {
  const directory=mkdtempSync(join(tmpdir(),'jarvis-index-'));
  writeFileSync(join(directory,'jarvis-model.json'),JSON.stringify({base:'http://localhost/v1',embedding:'test'}));
  const index=new SemanticIndex(directory);
  try {
    index.embed=async inputs=>{
      if(inputs.includes('bad')){
        const error=Error('Embedding HTTP 400');
        error.status=400;
        throw error;
      }
      return inputs.map(()=>new Float32Array([1,0]));
    };
    const rows=['good','bad','another'].map((excerpt,i)=>({threadId:'test',itemId:String(i),offset:0,excerpt}));
    index.update(rows);
    const deadline=Date.now()+5000;
    while(index.running&&Date.now()<deadline)await new Promise(resolve=>setTimeout(resolve,25));
    assert.equal(index.status().indexed,2);
    assert.equal(index.status().failed,1);
    assert.equal(index.status().running,false);
    index.update(rows);
    assert.equal(index.queue.length,0);
    assert.equal(index.status().failed,1);
  } finally {
    index.db.close();
    unlinkSync(join(directory,'jarvis-model.json'));
    unlinkSync(join(directory,'jarvis-vectors.sqlite'));
    rmdirSync(directory);
  }
});
