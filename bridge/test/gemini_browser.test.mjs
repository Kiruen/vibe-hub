import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { WebSocket } from 'ws';
import { createGeminiBrowser } from '../gemini_browser.mjs';

test('Gemini browser requires an extension and pairing, then relays streamed text', async () => {
  const home = mkdtempSync(join(tmpdir(), 'vh-gemini-browser-'));
  const server = createServer();
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  const browser = createGeminiBrowser({
    home,
    port,
    isLoopback: (req) => req.socket.remoteAddress === '127.0.0.1',
  });
  server.on('upgrade', browser.handleUpgrade);
  const url = `ws://127.0.0.1:${port}/gemini-browser`;
  const origin = `chrome-extension://${'a'.repeat(32)}`;
  let client;
  try {
    const untrusted = new WebSocket(url, { origin: 'https://example.test' });
    await assert.rejects(once(untrusted, 'open'));

    const unpaired = new WebSocket(url, { origin });
    await once(unpaired, 'open');
    const denied = once(unpaired, 'close');
    unpaired.send(JSON.stringify({ key: '0'.repeat(64) }));
    assert.equal((await denied)[0], 1008);

    client = new WebSocket(url, { origin });
    await once(client, 'open');
    const paired = once(client, 'message');
    client.send(JSON.stringify({ key: browser.pairingCode().split('.')[1] }));
    assert.equal(JSON.parse((await paired)[0]).type, 'paired');
    const request = once(client, 'message');
    const chunks = [];
    const response = browser.fetchInBrowser('https://gemini.google.com/app', {
      browserGeneration: browser.generation(),
      headers: { Cookie: 'legacy-stays-local', Accept: 'text/html' },
      onChunk: (text) => chunks.push(text),
    }, 3000);
    const outgoing = JSON.parse((await request)[0]);
    assert.deepEqual(outgoing.headers, { Accept: 'text/html' });
    client.send(JSON.stringify({ id: outgoing.id, chunk: 'Gemini' }));
    client.send(JSON.stringify({ id: outgoing.id, chunk: ' Neon' }));
    client.send(JSON.stringify({ id: outgoing.id, status: 200 }));
    assert.equal(await (await response).text(), 'Gemini Neon');
    assert.equal(chunks[0], 'Gemini');

    const abort = new AbortController();
    const start = once(client, 'message');
    const pending = browser.fetchInBrowser('https://gemini.google.com/app', {
      browserGeneration: browser.generation(),
      signal: abort.signal,
    }, 3000);
    const active = JSON.parse((await start)[0]);
    const cancel = once(client, 'message');
    abort.abort();
    await assert.rejects(pending, { name: 'AbortError' });
    assert.deepEqual(JSON.parse((await cancel)[0]), { id: active.id, type: 'cancel' });
    assert.equal(browser.status().browserConnected, true);
  } finally {
    client?.terminate();
    await new Promise((resolve) => server.close(resolve));
    rmSync(home, { recursive: true });
  }
});
