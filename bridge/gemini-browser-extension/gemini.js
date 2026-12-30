const allowedPaths = new Map([
  ['/app', 'GET'],
  ['/_/BardChatUi/data/batchexecute', 'POST'],
  ['/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate', 'POST'],
]);

chrome.runtime.onMessage.addListener((request, sender, reply) => {
  if (sender.id !== chrome.runtime.id || sender.tab) return;
  (async () => {
    const url = new URL(request.url);
    if (url.origin !== location.origin || allowedPaths.get(url.pathname) !== request.method) {
      throw new Error('不支持的 Gemini 请求');
    }
    const response = await fetch(url, {
      method: request.method,
      headers: request.headers,
      body: request.body,
      credentials: 'same-origin',
      redirect: 'manual',
      signal: AbortSignal.timeout(request.timeoutMs),
    });
    if (response.type === 'opaqueredirect') {
      throw new Error('请在专用浏览器中登录 Gemini，然后刷新网页');
    }
    reply({ status: response.status, url: response.url, body: await response.text() });
  })().catch((error) => reply({ error: error.message }));
  return true;
});
