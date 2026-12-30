let socket;
let connected = false;
let keepAlive;

async function connect() {
  const { port, key } = await chrome.storage.local.get(['port', 'key']);
  if (!port || !key || socket?.readyState === WebSocket.CONNECTING || connected) return;
  const connection = new WebSocket(`ws://127.0.0.1:${port}/gemini-browser`);
  socket = connection;
  connection.onopen = () => connection.send(JSON.stringify({ key }));
  connection.onclose = () => {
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
    let result;
    try {
      const tabs = await chrome.tabs.query({ url: 'https://gemini.google.com/*' });
      const tab = tabs.find((candidate) => candidate.pinned) ?? tabs[0];
      if (!tab) throw new Error('请在专用浏览器打开并登录 Gemini');
      result = await chrome.tabs.sendMessage(tab.id, request);
    } catch {
      result = { error: '请打开或刷新专用浏览器中的 Gemini 标签页，并确认已登录' };
    }
    if (connection.readyState === WebSocket.OPEN) {
      connection.send(JSON.stringify({ ...result, id: request.id }));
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
