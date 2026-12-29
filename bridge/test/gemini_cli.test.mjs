import test from 'node:test';
import assert from 'node:assert/strict';
import {
  parseGeminiCliModelsOutput,
  parseGeminiCliStreamEvent,
  isTransientGeminiCliError,
} from '../providers/gemini_cli.mjs';

test('gemini-cli: parseGeminiCliModelsOutput extracts slugs, names, and context limits', () => {
  const sample = `Available Gemini Models:

auto (Auto)
  Description:   Let Gemini CLI decide
  Context limit: 1,048,576 input tokens / 65,536 output tokens

gemini-2.5-pro (gemini-2.5-pro)
  Context limit: 1,048,576 input tokens / 65,536 output tokens

gemini-3.5-flash (gemini-3.5-flash)
  Context limit: 1,048,576 input tokens / 65,536 output tokens
`;
  const models = parseGeminiCliModelsOutput(sample);
  assert.equal(models.length, 3);
  assert.equal(models[0].slug, 'auto');
  assert.equal(models[0].name, 'Auto');
  assert.equal(models[0].contextLimit, 1048576);
  assert.equal(models[1].slug, 'gemini-2.5-pro');
  assert.equal(models[2].slug, 'gemini-3.5-flash');
});

test('gemini-cli: parseGeminiCliStreamEvent parses init, delta, tool_use, tool_result, result', () => {
  assert.deepEqual(
    parseGeminiCliStreamEvent({ type: 'init', session_id: 's1', model: 'gemini-2.5-pro' }),
    { kind: 'init', sessionId: 's1', model: 'gemini-2.5-pro' },
  );
  assert.deepEqual(
    parseGeminiCliStreamEvent({ type: 'message', role: 'assistant', content: '你好', delta: true }),
    { kind: 'delta', sessionId: '', text: '你好', replace: false },
  );
  assert.deepEqual(
    parseGeminiCliStreamEvent({ type: 'message', role: 'user', content: 'hi' }),
    { kind: 'ignore', sessionId: '' },
  );
  assert.deepEqual(
    parseGeminiCliStreamEvent({
      type: 'tool_use',
      tool_id: 't1',
      tool_name: 'run_shell_command',
      parameters: { command: 'ls' },
    }),
    { kind: 'tool_use', sessionId: '', id: 't1', name: 'run_shell_command', params: { command: 'ls' } },
  );
  assert.deepEqual(
    parseGeminiCliStreamEvent({ type: 'tool_result', tool_id: 't1', status: 'success', output: 'ok' }),
    { kind: 'tool_result', sessionId: '', id: 't1', status: 'completed', output: 'ok' },
  );
  const res = parseGeminiCliStreamEvent({ type: 'result', status: 'success', response: 'done' });
  assert.equal(res.kind, 'result');
  assert.equal(res.response, 'done');
});

test('gemini-cli: auth errors are not treated as transient retries', () => {
  assert.equal(isTransientGeminiCliError('Please set an Auth method'), false);
  assert.equal(isTransientGeminiCliError('429 rate limit exceeded'), true);
});
