import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/chat_timeline.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/chat_history_store.dart';
import 'package:vibe_hub/widgets/meta_sheets.dart';

void main() {
  test('formatTagLabel omits # for emoji and review tags, keeps # for plain tags', () {
    expect(formatTagLabel('满意'), '满意');
    expect(formatTagLabel('好方案'), '好方案');
    expect(formatTagLabel('🔥紧急'), '🔥紧急');
    expect(formatTagLabel('⭐重点'), '⭐重点');
    expect(formatTagLabel('✅ 已完成'), '✅ 已完成');
    expect(formatTagLabel('重要'), '#重要');
    expect(formatTagLabel('排障'), '#排障');
    expect(formatTagLabel(''), '');
  });

  test('mergeItems preserves non-zero createdAt when server update omits it', () {
    final items = <ChatItem>[
      ChatItem(
        id: 'a1',
        kind: 'assistant',
        text: 'hello',
        status: 'streaming',
        createdAt: 1735500000,
      ),
    ];
    mergeItems(items, [
      ChatItem(
        id: 'a1',
        kind: 'assistant',
        text: 'hello world',
        status: 'completed',
        createdAt: 0,
      ),
    ]);
    expect(items.length, 1);
    expect(items.first.text, 'hello world');
    expect(items.first.status, 'completed');
    expect(items.first.createdAt, 1735500000);
  });

  test('ChatHistoryStore archives, merges, searches, exports and deletes', () async {
    final tmp = await Directory.systemTemp.createTemp('vibehub_hist_test_');
    addTearDown(() async {
      ChatHistoryStore.shared.setTestDirectory(null);
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    ChatHistoryStore.shared.setTestDirectory(tmp);

    ChatHistoryStore.shared.recordThread(
      hostId: 'h1',
      hostLabel: '168',
      threadId: 't1',
      title: '巡检摄像头',
      projectName: 'Capable',
      model: 'gpt-6.2-sol',
      items: [
        ChatItem(
          id: 'u1',
          kind: 'user',
          text: '帮我查一下137摄像头录像',
          status: 'completed',
          createdAt: 1735500010,
        ),
        ChatItem(
          id: 'a1',
          kind: 'assistant',
          text: '正在检查 137…',
          status: 'streaming',
          createdAt: 1735500012,
        ),
      ],
      immediate: true,
    );
    await ChatHistoryStore.shared.flushAll();

    // Streaming message finishes with longer text; older messages remain intact.
    ChatHistoryStore.shared.recordThread(
      hostId: 'h1',
      hostLabel: '168',
      threadId: 't1',
      title: '巡检摄像头',
      items: [
        ChatItem(
          id: 'a1',
          kind: 'assistant',
          text: '137 摄像头录像正常，最近两周无丢帧。',
          status: 'completed',
          createdAt: 0,
        ),
        ChatItem(
          id: 'tool1',
          kind: 'tool',
          title: 'shell',
          text: 'ls /recordings',
          detail: 'ok',
          status: 'completed',
          createdAt: 1735500013,
        ),
      ],
      immediate: true,
    );
    await ChatHistoryStore.shared.flushAll();

    final threads = await ChatHistoryStore.shared.listThreads();
    expect(threads.length, 1);
    expect(threads.first.messageCount, 3);
    expect(threads.first.hostLabel, '168');

    final msgs = await ChatHistoryStore.shared.loadMessages('h1', 't1');
    expect(msgs.length, 3);
    final reply = msgs.firstWhere((m) => m.id == 'a1');
    expect(reply.text, '137 摄像头录像正常，最近两周无丢帧。');
    expect(reply.createdAt, 1735500012);

    final hits = await ChatHistoryStore.shared.searchMessages(
      query: '无丢帧',
      role: 'assistant',
    );
    expect(hits.length, 1);
    expect(hits.first.thread.threadId, 't1');

    final toolHits = await ChatHistoryStore.shared.searchMessages(
      query: 'recordings',
      role: 'tool',
    );
    expect(toolHits.length, 1);

    final md = await ChatHistoryStore.shared.exportMarkdown('h1', 't1');
    expect(md, contains('# 巡检摄像头'));
    expect(md, contains('137 摄像头录像正常'));

    await ChatHistoryStore.shared.deleteThread('h1', 't1');
    expect(await ChatHistoryStore.shared.listThreads(), isEmpty);
  });
}
