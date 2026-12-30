const status = document.getElementById('status');
const code = document.getElementById('code');

chrome.runtime.sendMessage({ action: 'status' }).then(({ connected }) => {
  if (connected) status.textContent = '已连接。请保留一个已登录的 Gemini 标签页。';
});

document.querySelector('form').addEventListener('submit', async (event) => {
  event.preventDefault();
  const match = /^(\d{1,5})\.([a-f0-9]{64})$/.exec(code.value.trim());
  if (!match || Number(match[1]) < 1 || Number(match[1]) > 65535) {
    status.textContent = '请输入本机管理面板给出的配对码';
    return;
  }
  status.textContent = '正在连接…';
  const { connected } = await chrome.runtime.sendMessage({
    action: 'pair', port: Number(match[1]), key: match[2],
  });
  if (connected) code.value = '';
  status.textContent = connected
    ? '已连接。请保留一个已登录的 Gemini 标签页。'
    : '连接失败，请核对本机 Bridge 和配对码。';
});
