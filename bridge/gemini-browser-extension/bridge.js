let socket;
let connected = false;
let keepAlive;

async function connect() {
  const { port, key } = await chrome.storage.local.get(['port', 'key']);
  if (!port || !key || socket?.readyState === WebSocket.CONNECTING || connected) return;
  const connection = new WebSocket(`ws://127.0.0.1:${port}/gemini-browser`);
  const requests = new Map();
  socket = connection;
  connection.onopen = () => connection.send(JSON.stringify({ key }));
  connection.onclose = () => {
    for (const request of requests.values()) request.cancel();
    requests.clear();
    if (socket !== connection) return;
    connected = false;
    clearInterval(keepAlive);
  };
  connection.onmessage = async ({ data }) => {
    if (socket !== connection) return;
    const request = JSON.parse(data);
    if (request.type === 'paired') {
      connected = true;
      keepAlive = setInterval(() => {
        if (connection.readyState === WebSocket.OPEN) connection.send('{}');
      }, 20000);
      return;
    }
    if (!connected || !request.id) return;
    if (request.type === 'cancel') {
      requests.get(request.id)?.cancel();
      requests.delete(request.id);
      return;
    }
    let completed = false;
    let port;
    requests.set(request.id, {
      cancel() {
        completed = true;
        port?.disconnect();
      },
    });
    const forward = (message) => {
      if (connection.readyState === WebSocket.OPEN) {
        connection.send(JSON.stringify({ ...message, id: request.id }));
      }
    };
    try {
      const tabs = await chrome.tabs.query({ url: 'https://gemini.google.com/*' });
      if (completed) return;
      const tab = tabs.find((candidate) => candidate.pinned) ?? tabs[0];
      if (!tab) throw new Error('请在专用浏览器打开并登录 Gemini');
      port = chrome.tabs.connect(tab.id, { name: 'gemini-fetch', frameId: 0 });
      port.onMessage.addListener((message) => {
        if (completed) return;
        forward(message);
        if (message.status != null || message.error) {
          completed = true;
          requests.delete(request.id);
          port.disconnect();
        }
      });
      port.onDisconnect.addListener(() => {
        void chrome.runtime.lastError;
        requests.delete(request.id);
        if (!completed) forward({ error: 'Gemini 标签页已断开，请刷新网页后重试' });
      });
      port.postMessage(request);
    } catch {
      requests.delete(request.id);
      forward({ error: '请打开或刷新专用浏览器中的 Gemini 标签页，并确认已登录' });
    }
  };
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.url !== chrome.runtime.getURL('setup.html')) return;
  if (message.action === 'status') {
    reply({ connected });
    return;
  }
  if (message.action !== 'pair') return;
  (async () => {
    socket?.close();
    socket = null;
    connected = false;
    clearInterval(keepAlive);
    await chrome.storage.local.set({ port: message.port, key: message.key });
    await connect();
    const deadline = Date.now() + 4500;
    while (!connected && socket?.readyState !== WebSocket.CLOSED && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    reply({ connected });
  })().catch(() => reply({ connected: false }));
  return true;
});

chrome.alarms.create('reconnect', { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === 'reconnect') void connect();
});
void connect();
