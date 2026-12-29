import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/quick_commands.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('QuickCommandsStore supports add, update, reorder, import/export, and usage count', () async {
    SharedPreferences.setMockInitialValues({});
    final store = QuickCommandsStore.shared;
    await store.ensureLoaded();
    final initialCount = store.items.length;
    expect(initialCount, greaterThan(0));

    final added = await store.add(
      title: '测试指令',
      content: '请帮我运行单元测试并汇总失败原因。',
      category: '开发',
    );
    expect(added, isNotNull);
    expect(store.items.length, initialCount + 1);
    expect(store.items.first.title, '测试指令');

    await store.recordUse(added!.id);
    expect(store.items.first.useCount, 1);

    await store.update(
      added.id,
      title: '测试指令 v2',
      content: '请运行全部测试并汇报。',
      category: '质检',
    );
    expect(store.items.first.title, '测试指令 v2');
    expect(store.items.first.category, '质检');

    final exported = store.exportJson();
    final dupImported = await store.importJson(exported);
    expect(dupImported, 0);

    final extraImported = await store.importJson(
      '[{"title":"新导入","content":"这是一条全新的导入指令","category":"通用"}]',
    );
    expect(extraImported, 1);

    await store.remove(added.id);
    expect(store.items.any((e) => e.id == added.id), isFalse);
  });

  test('CodexClient.findOwningT3Thread detects unambiguous T3 ownership', () {
    final client = CodexClient();
    client.hosts['pc'] = CodexHost(
      id: 'pc',
      name: 'PC',
      online: true,
      projects: const [],
      threads: {
        'native-1': const CodexThread(
          id: 'native-1',
          hostId: 'pc',
          title: 'API模块、按键与图片OCR',
          preview: '',
          cwd: 'C:/Projects/Capable',
          projectId: null,
          pinned: false,
          status: 'idle',
          updatedAt: 1,
          createdAt: 1,
        ),
        't3:abc': const CodexThread(
          id: 't3:abc',
          nativeThreadIds: ['native-1'],
          hostId: 'pc',
          title: 'API模块、按键与图片OCR',
          preview: '',
          cwd: 'C:/Projects/Capable',
          projectId: null,
          pinned: false,
          status: 'idle',
          updatedAt: 2,
          createdAt: 1,
        ),
        'native-2': const CodexThread(
          id: 'native-2',
          hostId: 'pc',
          title: 'Standalone Codex',
          preview: '',
          cwd: 'C:/Projects/Capable',
          projectId: null,
          pinned: false,
          status: 'idle',
          updatedAt: 1,
          createdAt: 1,
        ),
      },
    );

    final owner = client.findOwningT3Thread('pc', 'native-1');
    expect(owner?.id, 't3:abc');
    expect(client.findOwningT3Thread('pc', 't3:abc'), isNull);
    expect(client.findOwningT3Thread('pc', 'native-2'), isNull);
  });

  test('compileMentionsPrompt skips duplicate skill tags already in userText', () async {
    final client = CodexClient();
    final out = await client.compileMentionsPrompt(
      targetHostId: 'pc',
      userText: r'$my-skill 帮我检查这个模块',
      mentions: const [
        {'kind': 'skill', 'hostId': 'pc', 'id': 'my-skill', 'title': 'my-skill', 'path': ''},
      ],
    );
    final matches = RegExp(r'\$my-skill').allMatches(out).length;
    expect(matches, 1);
  });
}
