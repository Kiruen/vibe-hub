const allowedPaths = new Map([
  ['/app', 'GET'],
  ['/_/BardChatUi/data/batchexecute', 'POST'],
  ['/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate', 'POST'],
]);

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'gemini-fetch' || port.sender?.id !== chrome.runtime.id || port.sender?.tab) return;
  const abort = new AbortController();
  port.onDisconnect.addListener(() => abort.abort());
  const relay = async (request) => {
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
      signal: AbortSignal.any([abort.signal, AbortSignal.timeout(request.timeoutMs)]),
    });
    if (response.type === 'opaqueredirect') {
      port.postMessage({ status: 401, url: url.origin });
      return;
    }
    if (response.body) {
      const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
      try {
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          port.postMessage({ chunk: value });
        }
      } finally {
        reader.releaseLock();
      }
    }
    port.postMessage({ status: response.status, url: response.url });
  };
  function relayRequest(request) {
    port.onMessage.removeListener(relayRequest);
    relay(request).catch((error) => {
      if (!abort.signal.aborted) port.postMessage({ error: error.message });
    });
  }
  port.onMessage.addListener(relayRequest);
});
