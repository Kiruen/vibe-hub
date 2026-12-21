import test from 'node:test';
import assert from 'node:assert/strict';
import { locate } from '../recall.mjs';

const text = 'x'.repeat(470)+'\n'+ '多机器分布式调度进展';
const rows=['excluded','allowed'].map(threadId=>({threadId,itemId:'anchor',text,lower:text}));
test('retrieval never crosses thread scope',()=>{
  assert.deepEqual(locate(rows,new Set(),'调度'),[]);
});
test('overlapping windows preserve exact source offsets',()=>{
  const [hit]=locate(rows,new Set(['allowed']),'多机器分布式调度进展');
  assert.equal(hit.itemId,'anchor');
  assert.equal(hit.threadId,'allowed');
  assert.equal(hit.line,2);
  assert.equal(hit.offset,471);
  assert.equal(hit.excerpt.slice(hit.mark),text.slice(471));
});
test('unrelated text does not fabricate a citation',()=>{
  assert.equal(locate(rows,new Set(['allowed']),'项目发布').length,0);
});
