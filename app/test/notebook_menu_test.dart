import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/screens/home_screen.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/thread_notes.dart';
import 'package:vibe_hub/widgets/notebook_menu.dart';

class _HomeClient extends CodexClient {
  @override
  bool get initialized => true;

  @override
  ActiveTransport transportForHost(String hostId) => ActiveTransport.direct;
}

void main() {
  const global = NoteScope.global();
  final chat = NoteScope.thread('126', 't3:offline');
  final store = ThreadNotesStore.shared;
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester, NoteScope scope) async {
    final draft = TextEditingController(text: '待发送的草稿');
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: draft),
              NotebookMenu(
                client: CodexClient(),
                scope: scope,
                readDraft: () => draft.text,
                onRestore: (text, thread) async => draft.text = text,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.menu_book_rounded));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('new global note starts blank even with a nonempty composer', (tester) async {
    await open(tester, global);
    await tap(tester, '加全局笔记');
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
    await tap(tester, '取消');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '待发送的草稿');
    expect(await store.list(global.key), isEmpty);
  });

  testWidgets(
    'home notebook reads the real project draft without consuming attachments',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const draftKey = 'vibe_draft_h1_new_h1_C:/demo';
      SharedPreferences.setMockInitialValues({
        draftKey: '未发送的内容',
        'attachments:$draftKey': ['file-1'],
        'vibe_draft_home_quick_ask': '旧草稿',
      });
      final client = _HomeClient();
      client.hosts['h1'] = CodexHost(
        id: 'h1',
        name: '126',
        online: true,
        projects: const [
          CodexProject(id: 'demo', name: 'Demo', path: 'C:/demo'),
        ],
        threads: {},
      );
      await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.menu_book_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final action = find.text('对话框内容加入到笔记').hitTestable();
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final prefs = await SharedPreferences.getInstance();
      expect((await store.list(global.key)).single.text, '未发送的内容');
      expect(prefs.getString(draftKey), '未发送的内容');
      expect(prefs.getStringList('attachments:$draftKey'), ['file-1']);
      await tester.pumpWidget(const SizedBox());
      client.dispose();
    },
  );

  for (final scope in [global, chat]) {
    testWidgets('composer copy only writes to ${scope.key} and keeps draft', (
      tester,
    ) async {
      await open(tester, scope);
      expect(find.text(scope.isGlobal ? '加全局笔记' : '加笔记'), findsOneWidget);
      await tap(tester, '对话框内容加入到笔记');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '待发送的草稿',
      );
      expect((await store.list(scope.key)).single.text, '待发送的草稿');
      expect(await store.list(scope.isGlobal ? chat.key : global.key), isEmpty);
    });
  }

  testWidgets(
    'global notebook lists local notes first and folds offline host and chat',
    (tester) async {
      await store.add(global.key, '全局备忘');
      await store.add(chat.key, '离线备忘');
      await open(tester, global);
      await tap(tester, '全部笔记本');
      expect(find.text('全局备忘'), findsOneWidget);
      expect(find.textContaining('t3:offline'), findsNothing);
      expect(find.text('离线备忘'), findsNothing);
      await tester.tap(find.textContaining('126'));
      await tester.pumpAndSettle();
      expect(find.text('离线备忘'), findsNothing);
      await tester.tap(find.textContaining('t3:offline'));
      await tester.pumpAndSettle();
      expect(find.text('离线备忘'), findsOneWidget);
    },
  );

  testWidgets(
    'chat notebook edits existing note without changing global notebook',
    (tester) async {
      await store.add(global.key, '全局备忘');
      final original = await store.add(chat.key, '还没整理');
      await open(tester, chat);
      await tap(tester, '对话笔记列表');
      expect(find.text('全局备忘'), findsNothing);
      await tap(tester, '还没整理');
      await tap(tester, '编辑');
      await tester.enterText(find.byType(TextField).last, '已整理');
      await tap(tester, '保存');
      final saved = (await store.list(chat.key)).single;
      expect(saved.id, original!.id);
      expect(saved.text, '已整理');
      expect((await store.list(global.key)).single.text, '全局备忘');
    },
  );

  testWidgets(
    'favorites menu stays isolated and tapping sourced favorite jumps to anchor',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = _HomeClient();
      final thread = CodexThread(
        id: 't3:jump',
        hostId: 'h1',
        title: '锚点会话',
        preview: '',
        cwd: 'C:/demo',
        projectId: 'demo',
        pinned: false,
        status: 'idle',
        updatedAt: 100,
        createdAt: 100,
      );
      client.hosts['h1'] = CodexHost(
        id: 'h1',
        name: '126',
        online: true,
        projects: const [
          CodexProject(id: 'demo', name: 'Demo', path: 'C:/demo'),
        ],
        threads: {thread.id: thread},
      );
      final favScope = NoteScope.thread('h1', thread.id, kind: NoteKind.favorite);
      final saved = (await ThreadNotesStore.favorites.add(
        favScope.key,
        '重要片段',
        sourceItemId: 'msg-7',
        sourceExcerpt: '重要片段',
      ))!;
      expect(await ThreadNotesStore.shared.list(NoteScope.thread('h1', thread.id).key), isEmpty);

      CodexThread? jumpedThread;
      ThreadNote? jumpedNote;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotebookMenu(
              client: client,
              scope: const NoteScope.global(kind: NoteKind.favorite),
              readDraft: () => '',
              onRestore: (_, __) async {},
              onJumpToAnchor: (t, n) {
                jumpedThread = t;
                jumpedNote = n;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.star_outline_rounded));
      await tester.pumpAndSettle();
      await tap(tester, '全部收藏');
      final hostFinder = find.textContaining('126');
      await tester.ensureVisible(hostFinder);
      await tester.tap(hostFinder);
      await tester.pumpAndSettle();
      final projFinder = find.textContaining('Demo');
      await tester.ensureVisible(projFinder);
      await tester.tap(projFinder);
      await tester.pumpAndSettle();
      final threadFinder = find.textContaining('锚点会话');
      await tester.ensureVisible(threadFinder);
      await tester.tap(threadFinder);
      await tester.pumpAndSettle();
      final favFinder = find.text('重要片段');
      await tester.ensureVisible(favFinder);
      await tester.tap(favFinder);
      await tester.pumpAndSettle();
      await tap(tester, '定位到原位置');
      expect(jumpedThread?.id, thread.id);
      expect(jumpedNote?.id, saved.id);
      expect(jumpedNote?.sourceItemId, 'msg-7');
      await tester.pumpWidget(const SizedBox());
      client.dispose();
    },
  );

  for (final kind in [NoteKind.note, NoteKind.favorite]) {
    testWidgets(
      'annotation detail sheet exposes quote and insert for ${kind.name}',
      (tester) async {
        final scope = NoteScope.thread('h1', 't1', kind: kind);
        final saved = (await ThreadNotesStore.forKind(kind).add(
          scope.key,
          '清理一下磁盘空间，SLC 缓存会回升。',
          sourceItemId: 'm1',
          sourceExcerpt: '清理一下磁盘空间',
        ))!;
        String? quoted;
        String? inserted;

        Future<void> openSheet() async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => TextButton(
                    onPressed: () => showAnnotationDetailSheet(
                      ctx,
                      kind: kind,
                      scope: scope,
                      note: saved,
                      onJumpToSource: () {},
                      onQuote: (t) => quoted = t,
                      onInsert: (t) => inserted = t,
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
        }

        await openSheet();
        expect(find.text('加入引用'), findsOneWidget);
        expect(find.text('插入对话框'), findsOneWidget);
        await tester.tap(find.text('加入引用'));
        await tester.pumpAndSettle();
        expect(quoted, '清理一下磁盘空间，SLC 缓存会回升。');

        await openSheet();
        await tester.tap(find.text('插入对话框'));
        await tester.pumpAndSettle();
        expect(inserted, '清理一下磁盘空间，SLC 缓存会回升。');
      },
    );

    testWidgets(
      'notebook sheet action menu exposes quote and insert for ${kind.name}',
      (tester) async {
        final scope = NoteScope.thread('h1', 't1', kind: kind);
        await ThreadNotesStore.forKind(kind).add(scope.key, '关键结论内容');
        String? quoted;
        String? inserted;
        final client = _HomeClient();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NotebookMenu(
                client: client,
                scope: scope,
                readDraft: () => '',
                onQuote: (t, _) async => quoted = t,
                onRestore: (t, _) async => inserted = t,
              ),
            ),
          ),
        );

        Future<void> openActions() async {
          await tester.tap(find.byIcon(
            kind.isFavorite ? Icons.star_outline_rounded : Icons.menu_book_rounded,
          ));
          await tester.pumpAndSettle();
          await tap(tester, kind.isFavorite ? '对话收藏列表' : '对话笔记列表');
          await tester.tap(find.byIcon(Icons.more_horiz_rounded));
          await tester.pumpAndSettle();
        }

        await openActions();
        expect(find.text('加入引用'), findsOneWidget);
        expect(find.text('插入对话框'), findsOneWidget);
        await tester.tap(find.text('加入引用'));
        await tester.pumpAndSettle();
        expect(quoted, '关键结论内容');

        await openActions();
        await tester.tap(find.text('插入对话框'));
        await tester.pumpAndSettle();
        expect(inserted, '关键结论内容');

        await tester.pumpWidget(const SizedBox());
        client.dispose();
      },
    );
  }
}
