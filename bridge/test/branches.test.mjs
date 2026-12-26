import test from 'node:test';
import assert from 'node:assert/strict';
import {branchProject, importBranch} from '../branches.mjs';

const project = {id:'p', path:'/target'};
const messages = [{kind:'user', text:'question'}, {kind:'assistant', text:'answer'}];

test('branch import uses the target project, injects only messages and never starts a turn', async () => {
  const calls = [];
  const app = {async call(method, params) {
    calls.push([method, params]);
    if (method === 'thread/start') return {thread:{id:'new'}};
  }};
  const result = await importBranch(app, branchProject([project], 'p'), '[分支] Test', messages);
  assert.deepEqual(calls, [
    ['thread/start', {cwd: '/target', ephemeral: false}],
    ['thread/inject_items', {threadId:'new', items:[
      {type:'message', role:'user', content:[{type:'input_text', text:'question'}]},
      {type:'message', role:'assistant', content:[{type:'output_text', text:'answer'}]},
    ]}],
    ['thread/name/set', {threadId:'new', name:'[分支] Test'}],
  ]);
  assert.deepEqual(result.prefix.map(({kind,text}) => ({kind,text})), messages);
});

test('invalid targets, roles, truncated replies and oversized messages fail before creation', async () => {
  assert.throws(() => branchProject([project], 'other'), /不可用/);
  for (const invalid of [[], [messages[0]], [{kind:'system',text:'bad'}, ...messages],
    [{kind:'assistant',text:'a'.repeat(512*1024+1)}]]) {
    await assert.rejects(importBranch({}, project, 'Test', invalid), /分支/);
  }
});
