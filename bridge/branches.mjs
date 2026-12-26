export function branchTitle(title) {
  return ('[分支] ' + String(title || '新会话').replace(/^\[分支\]\s*/, '')).slice(0, 150);
}

export function branchProject(projects, projectId) {
  const project = projects.find(p => p.id === projectId);
  if (!project?.path || !projectId) throw new Error('目标项目已不可用，请重新选择');
  return project;
}

export async function importBranch(app, project, title, messages) {
  if (!Array.isArray(messages) || messages.length > 1000 ||
      messages.at(-1)?.kind !== 'assistant') throw new Error('缺少分支回复');
  let bytes = 0;
  const items = messages.map(({kind, text}) => {
    if (!['user', 'assistant'].includes(kind) || typeof text !== 'string' || !text.trim() ||
        (bytes += Buffer.byteLength(text)) > 512 * 1024) throw new Error('分支历史无效或过长');
    return {
      type: 'message', role: kind,
      content: [{ type: kind === 'user' ? 'input_text' : 'output_text', text }],
    };
  });
  const name = branchTitle(title);
  const {thread} = await app.call('thread/start', {cwd: project.path, ephemeral: false});
  const threadId = thread?.id;
  if (!threadId) throw new Error('未返回新分支 ID');
  try {
    await app.call('thread/inject_items', {threadId, items});
  } catch (error) {
    if (!error.uncertain) {
      await app.call('thread/archive', {threadId}).catch(() => {});
    }
    throw error;
  }
  await app.call('thread/name/set', {threadId, name}).catch(() => {});
  // Injected items are model-visible but are not turns in thread/items/list.
  const prefix = messages.map(({kind, text}, i) => ({
    id: 'branch-' + i, kind, text, status: 'completed',
  }));
  return {threadId, title: name, prefix};
}
