import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/meta_models.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/widgets/rich_markdown.dart';

class _OfflineCodexClient extends CodexClient {
  @override
  Future<void> connect() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ============================================================
  // 1. Model parsing & serialization tests
  // ============================================================
  group('Codex Models', () {
    test('ConnectionMode.fromString parses all modes and defaults to auto', () {
      expect(ConnectionMode.fromString('auto'), ConnectionMode.auto);
      expect(ConnectionMode.fromString('direct'), ConnectionMode.direct);
      expect(ConnectionMode.fromString('relay'), ConnectionMode.relay);
      expect(ConnectionMode.fromString('unknown'), ConnectionMode.auto);
      expect(ConnectionMode.fromString(null), ConnectionMode.auto);
    });

    test('CodexProject.fromJson handles defaults and explicit fields', () {
      final p = CodexProject.fromJson({
        'id': 'p1',
        'name': 'Capable',
        'path': 'P:/Capable',
        'pinned': true,
        'order': 2,
      });
      expect(p.id, 'p1');
      expect(p.name, 'Capable');
      expect(p.pinned, true);
      expect(p.order, 2);

      final minimal = CodexProject.fromJson({});
      expect(minimal.id, '');
      expect(minimal.pinned, false);
      expect(minimal.order, 9999);
    });

    test('CodexThread fromJson/toJson round-trip preserves fields', () {
      final t = CodexThread.fromJson({
        'id': 't1',
        'title': 'Fix bug',
        'preview': 'hello',
        'cwd': 'P:/Capable',
        'projectId': 'p1',
        'pinned': true,
        'status': 'active',
        'updatedAt': 1700000100,
        'createdAt': 1700000000,
      }, 'host-a');
      expect(t.hostId, 'host-a');
      expect(t.isActive, true);
      final map = t.toJson();
      expect(map['id'], 't1');
      expect(map['hostId'], 'host-a');
      expect(map['pinned'], true);
    });

    test('CodexHost.fromJson parses chatgptLoggedIn and nested threads', () {
      final h = CodexHost.fromJson({
        'id': 'h1',
        'name': 'PC-1',
        'online': true,
        'chatgptLoggedIn': true,
        'projects': [
          {'id': 'p1', 'name': 'Demo', 'path': '/demo'},
        ],
        'threads': [
          {'id': 't1', 'title': 'T1', 'cwd': '/demo', 'status': 'idle', 'updatedAt': 100},
        ],
      });
      expect(h.online, true);
      expect(h.chatgptLoggedIn, true);
      expect(h.projects.length, 1);
      expect(h.threads['t1']?.hostId, 'h1');
    });

    test('ChatItem.fromJson handles assistant, tool, and streaming flags', () {
      final a = ChatItem.fromJson({
        'id': 'a1',
        'kind': 'assistant',
        'text': 'Hello',
        'status': 'streaming',
      });
      expect(a.isStreaming, true);
      expect(a.kind, 'assistant');

      final done = ChatItem.fromJson({
        'id': 'a2',
        'kind': 'assistant',
        'text': 'Done',
        'status': 'completed',
      });
      expect(done.isStreaming, false);

      final quoted = ChatItem.fromJson({
        'id': 'u-q',
        'kind': 'user',
        'text': '<quoted_message>\nPrior reply\n</quoted_message>\n\nFollow up?',
        'status': 'completed',
      });
      expect(quoted.text, 'Follow up?');
      expect(quoted.annotations, ['Prior reply']);
    });

    test('preprocessMarkdownForDisplay formats LaTeX math and fixes CJK bold', () {
      const raw =
          r'公式叫作**近视远点公式 (Far Point) **。\[\boxed{距离 \approx \frac{10000}{度数}}\]';
      final out = preprocessMarkdownForDisplay(raw);
      expect(out.contains('**近视远点公式 (Far Point)**。'), true);
      expect(out.contains('≈'), true);
      expect(out.contains('10000 / 度数'), true);
      expect(out.contains(r'\boxed'), false);
    });

    test('preprocessMarkdownForDisplay cleans ChatGPT PUA url/cite/genui tokens', () {
      const raw =
          '参考 \uE200url\uE202SEC EDGAR\uE202https://sec.gov\uE201。\uE200cite\uE202turn1search2\uE201\n'
          '\uE200genui\uE202{"charts_widget_v2":{"content":{"xKey":"date","series":[{"dataKey":"p","label":"收盘价","valuePrefix":"\$"}],"data":[{"date":"11/19","p":97.17}]}}}\uE201';
      final out = preprocessMarkdownForDisplay(raw);
      expect(out.contains('[SEC EDGAR](https://sec.gov)'), true);
      expect(out.contains('turn1search2'), false);
      expect(out.contains('| date | 收盘价 |'), true);
      expect(out.contains(r'$97.17'), true);
      expect(out.contains('\uE200'), false);
    });

    test('ThreadMeta / ProjectMeta / HostMeta JSON round-trips cleanly', () {
      const tm = ThreadMeta(
        alias: 'My Thread',
        note: 'Important',
        tags: ['urgent', 'backend'],
        pinned: true,
        hidden: false,
        hideNonTextItems: false,
      );
      final tm2 = ThreadMeta.fromJson(tm.toJson());
      expect(tm2.alias, 'My Thread');
      expect(tm2.tags, ['urgent', 'backend']);
      expect(tm2.pinned, true);
      expect(tm2.hideNonTextItems, false);

      final tmCollapsed = ThreadMeta.fromJson(
          tm.copyWith(hideNonTextItems: true).toJson());
      expect(tmCollapsed.hideNonTextItems, true);

      final tmDefault = ThreadMeta.fromJson(const {});
      expect(tmDefault.hideNonTextItems, isNull);

      const pm = ProjectMeta(alias: 'Main', note: 'Core repo', pinned: true);
      final pm2 = ProjectMeta.fromJson(pm.toJson());
      expect(pm2.alias, 'Main');
      expect(pm2.pinned, true);

      const hm = HostMeta(alias: '168', colorHex: '#A78BFA');
      final hm2 = HostMeta.fromJson(hm.toJson());
      expect(hm2.alias, '168');
      expect(hm2.colorHex, '#A78BFA');
    });
  });

  // ============================================================
  // 2. Settings persistence & config export/import
  // ============================================================
  group('Settings Persistence', () {
    test('provisioned endpoints and token survive a later build with different defaults', () async {
      final first = _OfflineCodexClient()
        ..directUrls = ['ws://127.0.0.1:1/ws', 'ws://127.0.0.1:2/ws']
        ..token = 'test-provisioned-token';
      // Keep both test clients on the local loopback with no external calls.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('codex_mode', 'direct');
      await first.init();
      expect(prefs.getString('codex_token'), 'test-provisioned-token');
      expect(prefs.getStringList('codex_direct_urls_v2'), first.directUrls);
      first.dispose();
      final upgraded = _OfflineCodexClient()..token = '';
      await upgraded.init();
      expect(upgraded.token, 'test-provisioned-token');
      expect(upgraded.directUrls, ['ws://127.0.0.1:1/ws', 'ws://127.0.0.1:2/ws']);
      upgraded.dispose();
    });
    test('exactTime persists immediately to SharedPreferences', () async {
      final client = CodexClient();
      expect(client.exactTime, false);
      await client.setExactTime(true);
      expect(client.exactTime, true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('codex_exact_time_v1'), true);
      await client.setExactTime(false);
      expect(prefs.getBool('codex_exact_time_v1'), false);
      client.dispose();
    });

    test('exportConfigJson & importConfigJson round-trip settings and metadata', () async {
      final c1 = CodexClient();
      await c1.setExactTime(true);
      c1.hostMeta['h1'] = const HostMeta(alias: 'Studio', colorHex: '#34D399');
      final exported = c1.exportConfigJson();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded['settings']['exactTime'], true);
      c1.dispose();

      final c2 = CodexClient();
      expect(c2.exactTime, false);
      await c2.importConfigJson(exported);
      expect(c2.exactTime, true);
      expect(c2.hostMeta['h1']?.alias, 'Studio');
      c2.dispose();
    });
  });

  // ============================================================
  // 3. Smart Model & @-Mention Usage Ranking
  // ============================================================
  group('Smart Usage Ranking', () {
    test('recordModelUsage isolates providers and sorts by frequency', () async {
      final client = CodexClient();
      await client.recordModelUsage('codex', 'gpt-6-sol', 'low');
      await client.recordModelUsage('codex', 'gpt-6-luna', 'high');
      await client.recordModelUsage('codex', 'gpt-6-luna', 'high');
      await client.recordModelUsage('antigravity', 'gemini-4-neon', 'medium');

      expect(client.getModelUsageCount('codex', 'gpt-6-luna'), 2);
      expect(client.getModelUsageCount('antigravity', 'gpt-6-luna'), 0);
      expect(client.getModelUsageCount('antigravity', 'gemini-4-neon'), 1);

      final sorted = client.sortModelsByUsage('codex', [
        {'slug': 'gpt-5.6-sol', 'name': 'GPT-5.6 Sol'},
        {'slug': 'gpt-6-sol', 'name': 'GPT-6 Sol'},
        {'slug': 'gpt-6-luna', 'name': 'GPT-6 Luna'},
      ]);
      expect(sorted.map((m) => m['slug']).toList(), [
        'gpt-6-luna',
        'gpt-6-sol',
        'gpt-5.6-sol',
      ]);
      client.dispose();
    });

    test('getPreferredEffort selects majority effort per model', () async {
      final client = CodexClient();
      await client.recordModelUsage('codex', 'gpt-6-luna', 'low');
      await client.recordModelUsage('codex', 'gpt-6-luna', 'xhigh');
      await client.recordModelUsage('codex', 'gpt-6-luna', 'xhigh');
      expect(client.getPreferredEffort('codex', 'gpt-6-luna'), 'xhigh');
      expect(client.getPreferredEffort('codex', 'unused-model'), null);
      client.dispose();
    });

    test('recordMentionUsage tracks counts and timestamps across kinds', () async {
      final client = CodexClient();
      await client.recordMentionUsage('skill', 'deploy');
      await client.recordMentionUsage('skill', 'deploy');
      await client.recordMentionUsage('thread', 't-123');
      await client.recordMentionUsage('chatgpt', 'cg-999');

      expect(client.getMentionUsageCount('skill', 'deploy'), 2);
      expect(client.getMentionUsageCount('thread', 't-123'), 1);
      expect(client.getMentionUsageCount('chatgpt', 'cg-999'), 1);
      expect(client.getMentionLastUsedAt('skill', 'deploy') > 0, true);
      client.dispose();
    });
  });

  // ============================================================
  // 4. Multi-Host Aggregation & Routing
  // ============================================================
  group('Multi-Host Routing & Disambiguation', () {
    test('preferredChatGptHostId skips offline or unlogged-in hosts', () {
      final client = CodexClient();
      client.hosts['offline-logged'] = CodexHost(
        id: 'offline-logged',
        name: 'Offline',
        online: false,
        chatgptLoggedIn: true,
        projects: const [],
        threads: const {},
      );
      client.hosts['online-unlogged'] = CodexHost(
        id: 'online-unlogged',
        name: '126',
        online: true,
        chatgptLoggedIn: false,
        projects: const [],
        threads: const {},
      );
      client.hosts['online-logged'] = CodexHost(
        id: 'online-logged',
        name: '168',
        online: true,
        chatgptLoggedIn: true,
        projects: const [],
        threads: const {},
      );

      expect(
        client.preferredChatGptHostId(currentHostId: 'online-unlogged'),
        'online-logged',
      );
      expect(
        client.preferredChatGptHostId(currentHostId: 'online-logged'),
        'online-logged',
      );
      client.dispose();
    });

    test('allHostProjects disambiguates same-name projects across hosts', () {
      final client = CodexClient();
      client.hosts['h1'] = CodexHost(
        id: 'h1',
        name: '126',
        online: true,
        projects: const [CodexProject(id: 'p1', name: 'Capable', path: 'P:/Capable')],
        threads: const {},
      );
      client.hosts['h2'] = CodexHost(
        id: 'h2',
        name: '168',
        online: true,
        projects: const [CodexProject(id: 'p1', name: 'Capable', path: 'C:/Projects/Capable')],
        threads: const {},
      );
      final refs = client.allHostProjects;
      expect(refs.length, 2);
      expect(refs.map((r) => r.key).toSet(), {'h1::p1', 'h2::p1'});
      client.dispose();
    });

    test('markThreadRead clears unread status', () {
      final client = CodexClient();
      client.unreadBaselineTs = 1000;
      final t = CodexThread(
        id: 't1',
        hostId: 'h1',
        title: 'Unread',
        preview: '',
        cwd: '/a',
        projectId: null,
        pinned: false,
        status: 'idle',
        updatedAt: 2000,
        createdAt: 1500,
      );
      expect(client.isThreadUnread(t), true);
      client.markThreadRead(t);
      expect(client.isThreadUnread(t), false);
      client.dispose();
    });

    test('maxRelayFileMb clamps to [1, 50] and round-trips through config JSON', () async {
      final client = CodexClient();
      expect(client.maxRelayFileMb, 10);
      await client.setMaxRelayFileMb(0);
      expect(client.maxRelayFileMb, 1);
      await client.setMaxRelayFileMb(99);
      expect(client.maxRelayFileMb, 50);
      await client.setMaxRelayFileMb(24);
      expect(client.maxRelayFileMb, 24);

      final exported = client.exportConfigJson();
      final client2 = CodexClient();
      await client2.importConfigJson(exported);
      expect(client2.maxRelayFileMb, 24);
      client.dispose();
      client2.dispose();
    });

    test('parseRichMarkdownBlocks extracts SVG, Chart, Slider, and cleans Input fallback', () {
      const sample = '''
## 综合评分
```svg
<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><circle cx="50" cy="50" r="40" stroke="currentColor" fill="none"/></svg>
```
\uE200genui\uE202{"charts_widget_v2":{"content":{"chartType":"line","xKey":"date","series":[{"dataKey":"price","label":"收盘价","valuePrefix":"\$"}],"data":[{"date":"11/19","price":97.17},{"date":"11/20","price":88.91}]}}}\uE201
假设年化借券费率 (%)
[Input value unavailable]

> **Slider**
>
> Current value unavailable.
>
> **Range:** 60 to 220
>
> **Step:** 1
>
> **Scale labels:** 60 — \$60 · 140 — \$140 · 220 — \$220
''';
      final blocks = parseRichMarkdownBlocks(sample);
      expect(blocks.any((b) => b.kind == RichBlockKind.svg), true);
      expect(blocks.any((b) => b.kind == RichBlockKind.chart), true);
      expect(blocks.any((b) => b.kind == RichBlockKind.slider), true);

      final svgBlock = blocks.firstWhere((b) => b.kind == RichBlockKind.svg);
      final darkSvg = prepareSvgForDarkTheme(svgBlock.text);
      expect(darkSvg.contains('currentColor'), false);
      expect(darkSvg.contains('#F4F4F5'), true);

      final chartBlock = blocks.firstWhere((b) => b.kind == RichBlockKind.chart);
      expect(chartBlock.payload?['chartType'], 'line');
      expect((chartBlock.payload?['data'] as List).length, 2);

      final sliderBlock = blocks.firstWhere((b) => b.kind == RichBlockKind.slider);
      expect(sliderBlock.payload?['min'], 60);
      expect(sliderBlock.payload?['max'], 220);
      expect(sliderBlock.payload?['step'], 1);
      expect((sliderBlock.payload?['labels'] as List).length, 3);

      final mdText = blocks
          .where((b) => b.kind == RichBlockKind.markdown)
          .map((b) => b.text)
          .join('\n');
      expect(mdText.contains('[Input value unavailable]'), false);
      expect(mdText.contains('交互输入项'), true);
    });

    test('allHostProjects ranks pinned first, then most frequently/recently visited projects', () async {
      final client = CodexClient();
      client.hosts['h1'] = CodexHost(
        id: 'h1',
        name: '168',
        online: true,
        projects: const [
          CodexProject(id: 'p1', name: 'Alpha', path: '/a', order: 0),
          CodexProject(id: 'p2', name: 'Beta', path: '/b', order: 1),
          CodexProject(id: 'p3', name: 'Gamma', path: '/c', order: 2),
        ],
        threads: const {},
      );
      await client.recordProjectUsage('h1', 'p3');
      await client.recordProjectUsage('h1', 'p3');
      await client.recordProjectUsage('h1', 'p2');
      final ordered = client.allHostProjects.map((e) => e.project.id).toList();
      expect(ordered, ['p3', 'p2', 'p1']);
      client.dispose();
    });

    test('setPowerState tracks resumed and screen-interactive state safely', () {
      final client = _OfflineCodexClient();
      expect(client.appResumed, true);
      expect(client.screenInteractive, true);

      client.setPowerState(appResumed: false);
      expect(client.appResumed, false);
      expect(client.screenInteractive, true);

      client.setPowerState(screenInteractive: false);
      expect(client.appResumed, false);
      expect(client.screenInteractive, false);

      client.setPowerState(screenInteractive: true, appResumed: true);
      expect(client.appResumed, true);
      expect(client.screenInteractive, true);
      client.dispose();
    });
  });
}
