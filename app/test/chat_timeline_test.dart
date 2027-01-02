import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/chat_timeline.dart';
import 'package:vibe_hub/models/codex_models.dart';

ChatItem msg(String id, String text, [String? image]) => ChatItem(
    id: id, kind: 'user', text: text, status: 'completed',
    attachments: [if (image != null) ChatAttachment(kind: 'image', name: image)]);

void main() {
  for (final (name, prior, incoming, expected) in [
    ('other user does not erase local', [msg('local-a','a')], [msg('b','b')], 'local-a,b'),
    ('echo stays in place', [msg('local-a','a'), msg('b','b')], [msg('a','a')], 'a,b'),
    ('old identical replay', [msg('a','a'), msg('local-a','a')], [msg('a','a')], 'a,local-a'),
    ('different images', [msg('local-a','','a')], [msg('b','','b')], 'local-a,b'),
    ('image echo', [msg('local-a','','a')], [msg('a','[a]','a')], 'a'),
    ('paged history retained', [msg('a','a'),msg('b','b')], [msg('b','b')], 'a,b'),
    ('missed events in order', [msg('a','a'),msg('c','c')], [msg('a','a'),msg('b','b'),msg('c','c')], 'a,b,c'),
    ('duplicate event', <ChatItem>[], [msg('a','a'),msg('a','a')], 'a'),
  ]) {
    test(name, () {
      mergeItems(prior, incoming);
      expect(prior.map((m) => m.id).join(','), expected);
    });
  }
  test('keep real caption', () => expect(bubbleText(msg('a','hello','b')), 'hello'));
  test('hide old attachment placeholder', () => expect(bubbleText(msg('a','[b]','b')), ''));
  test('queued user message reconciles with authoritative client ID even when attachments are transformed', () {
    const local = ChatItem(id: 'local-a', clientId: 'mobile-a',
      kind: 'user', text: 'caption', status: 'queued',
      attachments: [ChatAttachment(kind: 'image', name: 'photo.jpg')]);
    const remote = ChatItem(id: 'server-a', clientId: 'mobile-a',
      kind: 'user', text: 'caption', status: 'completed',
      attachments: [ChatAttachment(kind: 'image', name: 'renamed.jpg')]);
    final items = [local];
    mergeItems(items, [remote]);
    expect(items, [remote]);
  });
  test('same content from different submissions must stay distinct', () {
    const local = ChatItem(id: 'local-a', clientId: 'mobile-a',
      kind: 'user', text: 'caption', status: 'queued');
    const remote = ChatItem(id: 'server-b', clientId: 'mobile-b',
      kind: 'user', text: 'caption', status: 'completed');
    final items = [local];
    mergeItems(items, [remote]);
    expect(items, [local, remote]);
  });
  test('history echoes remove only the matching queued submission', () {
    const sent = ChatItem(id: 'history-first', clientId: 'first',
      kind: 'user', text: 'same', status: 'completed');
    const queuedFirst = ChatItem(id: 'queue-first', clientId: 'first',
      kind: 'user', text: 'same', status: 'queued');
    const queuedSecond = ChatItem(id: 'queue-second', clientId: 'second',
      kind: 'user', text: 'same', status: 'queued');
    expect(pendingQueueItems([sent], [queuedFirst, queuedSecond, queuedSecond]), [queuedSecond]);
  });
  test('queued antigravity echo with extra annotation reconciles by clientId', () {
    const local = ChatItem(
      id: 'local-agy-1',
      clientId: 'm-local-agy-1',
      kind: 'user',
      text: 'continue please',
      status: 'completed',
    );
    const remote = ChatItem(
      id: 'agy-u-123',
      clientId: 'm-local-agy-1',
      kind: 'user',
      text: 'continue please',
      annotations: ['已排队：当前任务完成后自动发送'],
      status: 'completed',
    );
    final items = [local];
    mergeItems(items, [remote]);
    expect(items, [remote]);
  });
  test('mention-expanded remote message reconciles with local bubble by clientId', () {
    const local = ChatItem(
      id: 'local-m-1',
      clientId: 'm-local-m-1',
      kind: 'user',
      text: '@src check this',
      status: 'completed',
    );
    const remote = ChatItem(
      id: 'agy-u-456',
      clientId: 'm-local-m-1',
      kind: 'user',
      text: '## Referenced Directory\npath: src\n\n@src check this',
      status: 'completed',
    );
    final items = [local];
    mergeItems(items, [remote]);
    expect(items.length, 1);
    expect(items.single.id, 'agy-u-456');
  });
  test('repeated resync echoes of same clientId produce one bubble', () {
    const local = ChatItem(
      id: 'local-dup',
      clientId: 'm-dup',
      kind: 'user',
      text: 'hello',
      status: 'completed',
    );
    const remote = ChatItem(
      id: 'srv-dup',
      clientId: 'm-dup',
      kind: 'user',
      text: 'hello',
      status: 'completed',
    );
    final items = [local];
    mergeItems(items, [remote]);
    mergeItems(items, [remote]);
    expect(items.length, 1);
    expect(items.single.id, 'srv-dup');
  });

  test('mergeAnchorPage preserves all newer ongoing items when jumping to an earlier quote', () {
    final live = [
      msg('m1', 'old quoted reply'),
      msg('m2', 'latest user prompt'),
      const ChatItem(id: 'm3', kind: 'reasoning', text: 'thinking...', status: 'inProgress'),
    ];
    // Simulate quote search slice containing only items before the reply.
    final slice = [live.first];
    final result = mergeAnchorPage(live, slice);
    expect(result.contiguous, isTrue);
    expect(result.items.map((e) => e.id).toList(), ['m1', 'm2', 'm3']);
  });

  test('mergeAnchorPage prepends contiguous older history without losing live tail', () {
    final live = [msg('m2', 'current'), msg('m3', 'ongoing')];
    final older = [msg('m0', 'ancient'), msg('m1', 'earlier'), msg('m2', 'current')];
    final result = mergeAnchorPage(live, older);
    expect(result.contiguous, isTrue);
    expect(result.items.map((e) => e.id).toList(), ['m0', 'm1', 'm2', 'm3']);
  });

  test('mergeAnchorPage keeps full disconnected older page without slicing tail', () {
    final live = [msg('m99', 'live now')];
    final older = [msg('m0', 'ancient'), msg('m1', 'next ancient')];
    final result = mergeAnchorPage(live, older);
    expect(result.contiguous, isFalse);
    expect(result.items.map((e) => e.id).toList(), ['m0', 'm1']);
  });
}
