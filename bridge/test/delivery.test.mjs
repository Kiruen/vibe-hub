import test from 'node:test';
import assert from 'node:assert/strict';
import { answersFor, listQueuedItems, once, resumeOrQueue, startOrQueue, steer, validateUploads } from '../delivery.mjs';
import { AppServer, RpcError } from '../rpc.mjs';

const params = { threadId: 'thread', input: [{type: 'text', text: 'hi'}], clientUserMessageId: 'id' };
const rejection = message => new RpcError('turn/steer', {message});
function fake(error) {
  const calls = [];
  return {calls, async call(method, args) {
    assert.equal(method, 'turn/steer');
    calls.push(args);
    if (error && calls.length === 1) throw error;
  }};
}

test('direct steer keeps id and input', async () => {
  const app = fake();
  assert.equal((await steer(app, params, 'active')).delivery, 'steered');
  assert.deepEqual(app.calls, [{...params, expectedTurnId: 'active'}]);
});
test('changed turn retries once', async () => {
  const app = fake(rejection('turn mismatch'));
  await steer(app, params, 'old', () => 'fresh');
  assert.deepEqual(app.calls.map(c => c.expectedTurnId), ['old','fresh']);
});
test('finished turn returns control to start path', async () => {
  assert.equal(await steer(fake(rejection('no active turn')), params, 'old', () => null), null);
});
test('unloaded desktop thread resumes or queues exactly once on writer conflict', async () => {
  const calls = [];
  const app = {async call(method, data) {
    calls.push(method);
    if (method === 'turn/steer') throw rejection('thread not found: thread');
    if (method === 'thread/resume') throw rejection('thread already has an active writer');
    assert.deepEqual(data, params);
  }};
  assert.equal(await steer(app, params, 'active', () => 'active'), null);
  assert.equal((await resumeOrQueue(app, params)).delivery, 'queued');
  assert.deepEqual(calls, ['turn/steer','thread/resume','thread/queue/add']);
});
test('unloaded idle thread can resume normally', async () => {
  assert.equal(await resumeOrQueue({call: async () => ({})}, params), null);
});
test('queued messages restore from official queue with original client IDs and pagination', async () => {
  const app = {
    async call(method, {threadId, cursor}) {
      assert.equal(method, 'thread/queue/list');
      assert.equal(threadId, 'thread');
      const id = cursor ? 'second' : 'first';
      return {data: [{id, clientUserMessageId: id + '-client',
        input: [{type: 'text', text: 'queued ' + id}]}],
        nextCursor: cursor ? null : 'page-2'};
    },
  };
  const items = await listQueuedItems(app, 'thread');
  assert.deepEqual(items.map(item => [item.id, item.clientId, item.status]),
    [['queue-first', 'first-client', 'queued'], ['queue-second', 'second-client', 'queued']]);
});
test('writer race on start queues only existing threads', async () => {
  const app = {async call(method) {
    if (method === 'turn/start') throw rejection('already has an active writer');
    assert.equal(method, 'thread/queue/add');
  }};
  assert.equal((await startOrQueue(app, params, false)).delivery, 'queued');
  await assert.rejects(startOrQueue(app, params, true), /writer/);
});
for (const msg of ['invalid input', 'turn mismatch']) {
  test('no queue on ' + msg, async () => {
    const app = fake(rejection(msg));
    await assert.rejects(steer(app, params, 't', () => 't'), /未排队/);
    assert.equal(app.calls.length, 1);
  });
}
test('timeout does not trigger a second send', async () => {
  const app = fake(new Error('timeout'));
  await assert.rejects(steer(app, params, 't'), /timeout/);
  assert.equal(app.calls.length, 1);
});
test('legacy and structured answers', () => {
  assert.deepEqual(answersFor([{id:'a'},{id:'b'}], {a:'x',b:{answers:['y']}}),
    {answers:{a:{answers:['x']},b:{answers:['y']}}});
});
test('partial answer rejected', () => assert.throws(() => answersFor([{id:'a'},{id:'b'}], {a:'x'})));
for (const [name, files] of Object.entries({
  overflow: Array(11).fill({dataBase64:'YQ=='}), empty:[{dataBase64:''}],
  invalid:[{dataBase64:'!!!!'}], missing:[null], oversized:[{dataBase64:'a'.repeat(20971524)}],
})) test('reject ' + name, () => assert.throws(() => validateUploads(files)));
test('accept valid upload', () => assert.equal(validateUploads([{dataBase64:'YQ=='}]).length,1));
test('in flight deduplication and content collision', async () => {
  const messages = new Map();
  const send = () => 1;
  const first = once(messages, 'id', {name:'a',data:'x'}, send);
  assert.equal(first, once(messages, 'id', {name:'a',data:'x'}, send));
  assert.throws(() => once(messages, 'id', {name:'a',data:'y'}, send));
  await first;
});
for (const uncertain of [true,false]) test('retry when uncertain=' + uncertain, async () => {
  const messages = new Map();
  const first = once(messages,'id',{},() => {throw Object.assign(new Error('error'),{uncertain});});
  await assert.rejects(first);
  const second = once(messages,'id',{},() => 1);
  if (uncertain) assert.equal(first,second);
  else assert.equal(await second,1);
});
test('unhandled requests are explicitly rejected', () => {
  const app = new AppServer('.');
  app.on('clientRequest', () => false);
  app.write = record => assert.equal(record.error.code, -32601);
  app.handle({method:'unknown',id:1});
});
test('old prompt cannot write on new connection', () => {
  const app = new AppServer('.');
  let answer;
  app.on('clientRequest', (_,reply) => { answer = reply; });
  app.handle({method:'question',id:1});
  app.child = {};
  assert.throws(() => answer({}), /过期/);
});
