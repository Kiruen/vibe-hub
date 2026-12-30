import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  createGeminiWebModule,
  extractConversationList,
  extractConversationTurns,
  extractSessionTokens,
  extractStreamGenerateReply,
  isChallengeOrLoginHtml,
  maskSecretValue,
  parseGeminiCookieInput,
  parseGeminiWebModels,
} from '../gemini.mjs';

test('gemini: web model catalog includes only discovered account model IDs', () => {
  const account = Array(18).fill(null);
  account[15] = [
    Object.assign(Array(20).fill(null), { 0: 'auto-id', 1: 'Auto', 17: 6 }),
    Object.assign(Array(20).fill(null), { 0: 'helium-id', 1: 'Helium', 17: 1 }),
    Object.assign(Array(20).fill(null), { 0: 'neon-id', 1: 'Deeper analysis', 17: 3, 19: 'Neon' }),
  ];
  account[16] = [22];
  const raw = JSON.stringify([['wrb.fr', 'otAQ7b', JSON.stringify(account)]]);
  const catalog = parseGeminiWebModels(raw);
  assert.deepEqual([...catalog.keys()], ['gemini-web-helium', 'gemini-web-neon']);
  assert.equal(catalog.get('gemini-web-neon').number, 3);
  assert.deepEqual(catalog.get('gemini-web-neon').capacity, [null, 2]);
});

test('gemini: parseGeminiCookieInput supports raw Cookie header and explicit fields', () => {
  const fromHeader = parseGeminiCookieInput({
    cookieHeader: 'Cookie: NID=abc; __Secure-1PSID=psid_1234567890; __Secure-1PSIDTS=ts_abcdef; OTHER=1',
  });
  assert.equal(fromHeader.psid, 'psid_1234567890');
  assert.equal(fromHeader.psidts, 'ts_abcdef');
  assert.equal(
    fromHeader.cookieHeader,
    'NID=abc; __Secure-1PSID=psid_1234567890; __Secure-1PSIDTS=ts_abcdef; OTHER=1',
  );

  const fromExplicit = parseGeminiCookieInput({ psid: 'p1', psidts: 't1' });
  assert.deepEqual(fromExplicit, { psid: 'p1', psidts: 't1', cookieHeader: '' });
  assert.equal(maskSecretValue('psid_1234567890'), 'psid…7890');
  assert.equal(maskSecretValue('short'), '••••');
});

test('gemini: session token extraction and login/challenge detection', () => {
  const html = '<script>"SNlM0e":"tok_abc:123","cfb2h":"boq_assistant-bard-web-server_2026","FdrFJe":"999999"</script>';
  assert.deepEqual(extractSessionTokens(html), {
    at: 'tok_abc:123',
    bl: 'boq_assistant-bard-web-server_2026',
    sid: '999999',
  });
  assert.equal(isChallengeOrLoginHtml('', 'https://accounts.google.com/ServiceLogin'), 'login');
  assert.equal(isChallengeOrLoginHtml('<div class="g-recaptcha"></div>', 'https://gemini.google.com/app'), 'challenge');
  assert.equal(isChallengeOrLoginHtml(html, 'https://gemini.google.com/app'), null);
});

test('gemini: parses StreamGenerate reply, listConversations, and readConversation', () => {
  const innerReply = [
    null,
    ['c_conv1', 'r_resp1'],
    null,
    null,
    [['rc_choice1', ['你好，这是来自 Gemini 网页额度的回复。']]],
  ];
  const rawStream = `)]}'\n\n123\n${JSON.stringify([['wrb.fr', null, JSON.stringify(innerReply)]])}\n`;
  assert.deepEqual(extractStreamGenerateReply(rawStream), {
    conversationId: 'c_conv1',
    responseId: 'r_resp1',
    choiceId: 'rc_choice1',
    reply: '你好，这是来自 Gemini 网页额度的回复。',
    thoughts: '',
  });

  const innerList = [null, null, [['c_1', '  旅行计划  ', null, null, null, [1798000000, 0]]]];
  const rawList = `)]}'\n${JSON.stringify([['wrb.fr', 'MaZiqc', JSON.stringify(innerList)]])}\n`;
  assert.deepEqual(extractConversationList(rawList), [
    { id: 'c_1', title: '旅行计划', updatedAt: 1798000000 },
  ]);

  const innerTurns = [[
    ['id1', 'r1', [['第二问']], [[['rc1', ['第二答']]]], [1798000010, 0]],
    ['id0', 'r0', [['第一问']], [[['rc0', ['第一答']]]], [1798000001, 0]],
  ]];
  const rawTurns = `)]}'\n${JSON.stringify([['wrb.fr', 'hNvQHb', JSON.stringify(innerTurns)]])}\n`;
  const parsed = extractConversationTurns(rawTurns, 'c_1');
  assert.equal(parsed.messages.length, 4);
  assert.deepEqual(
    parsed.messages.map((m) => [m.role, m.text]),
    [['user', '第一问'], ['assistant', '第一答'], ['user', '第二问'], ['assistant', '第二答']],
  );
});

test('gemini: module saves masked auth and surfaces login challenge cleanly', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'vh-gemini-'));
  try {
    const mod = createGeminiWebModule(dir, {
      fetchImpl: async (url) => {
        if (String(url).includes('/app')) {
          return new Response('<script>"SNlM0e":"at1","cfb2h":"bl1","FdrFJe":"sid1"</script>', {
            status: 200,
          });
        }
        return new Response('<html>unusual traffic captcha</html>', { status: 200 });
      },
    });
    assert.equal(mod.getStatus().configured, false);
    const saved = mod.saveAuth({ psid: 'abcdefghijkl1234', psidts: 'ts9999999999' });
    assert.equal(saved.configured, true);
    assert.equal(saved.psidMasked, 'abcd…1234');
    assert.equal(JSON.stringify(saved).includes('abcdefghijkl1234'), false);
    await assert.rejects(
      () => mod.sendDirectMessage({ text: 'hello' }),
      /人机验证/,
    );
    assert.equal(mod.clearAuth().configured, false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
