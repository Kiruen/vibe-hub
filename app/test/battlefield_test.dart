import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/battlefield/battlefield_audio.dart';
import 'package:vibe_hub/battlefield/battlefield_camera.dart';
import 'package:vibe_hub/battlefield/battlefield_mapper.dart';
import 'package:vibe_hub/battlefield/battlefield_models.dart';
import 'package:vibe_hub/battlefield/battlefield_screen.dart';
import 'package:vibe_hub/battlefield/battlefield_settings.dart';
import 'package:vibe_hub/battlefield/battlefield_simulation.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/meta_models.dart';
import 'package:vibe_hub/services/codex_client.dart';

BattlefieldInput _sampleInput({
  Map<String, ThreadMeta> meta = const {},
}) {
  final t1 = CodexThread(
    id: 't3:cmd-1',
    nativeThreadIds: const ['native-1', 'native-2'],
    hostId: 'h1',
    title: '重构支付网关',
    preview: 'running',
    cwd: '/repos/pay',
    projectId: 'p1',
    pinned: true,
    status: 'active',
    updatedAt: 1735800000,
    createdAt: 1735700000,
    provider: 't3',
  );
  final native1 = CodexThread(
    id: 'native-1',
    hostId: 'h1',
    title: '子任务 A',
    preview: '',
    cwd: '/repos/pay',
    projectId: 'p1',
    pinned: false,
    status: 'active',
    updatedAt: 1735800000,
    createdAt: 1735700000,
    provider: 'codex',
  );
  final native2 = CodexThread(
    id: 'native-2',
    hostId: 'h1',
    title: '子任务 B',
    preview: '',
    cwd: '/repos/pay',
    projectId: 'p1',
    pinned: false,
    status: 'idle',
    updatedAt: 1735790000,
    createdAt: 1735700000,
    provider: 'codex',
  );
  final forked = CodexThread(
    id: 'fork-1',
    hostId: 'h1',
    title: '压测分支',
    preview: '',
    cwd: '/repos/pay',
    projectId: 'p1',
    pinned: false,
    status: 'idle',
    updatedAt: 1735795000,
    createdAt: 1735710000,
    provider: 'antigravity',
    forkedFrom: const BranchOrigin(threadId: 't3:cmd-1', title: '重构支付网关'),
  );
  final chat = CodexThread(
    id: 'gpt-1',
    hostId: 'h2',
    title: '周报润色',
    preview: '',
    cwd: '/.codex/chatgpt-chats',
    projectId: null,
    pinned: false,
    status: 'idle',
    updatedAt: 1735780000,
    createdAt: 1735700000,
    provider: 'chatgpt',
  );

  final host1 = CodexHost(
    id: 'h1',
    name: 'Host-126',
    online: true,
    messageCount: 120,
    projects: const [
      CodexProject(id: 'p1', name: 'Capable', path: '/repos/pay', pinned: true),
    ],
    threads: {
      t1.id: t1,
      native1.id: native1,
      native2.id: native2,
      forked.id: forked,
    },
  );
  final host2 = CodexHost(
    id: 'h2',
    name: 'Host-168',
    online: false,
    messageCount: 40,
    projects: const [],
    threads: {chat.id: chat},
  );

  return BattlefieldInput(
    hosts: [host1, host2],
    threadMeta: (h, t) => meta['$h::$t'] ?? const ThreadMeta(),
    projectMeta: (_, __) => const ProjectMeta(),
    hostMeta: (_) => null,
    isHostAvailable: (h) => h == 'h1',
    isThreadUnread: (t) => t.id == 'fork-1',
    getCachedSnapshot: (_, __) => null,
    favoriteKeys: const {'h1_t3:cmd-1'},
    draftKeys: const {'h1_fork-1'},
    noteKeys: const {},
    hostShortLabel: (h) => h == 'h1' ? '126' : '168',
    hostColor: (h) => h == 'h1' ? const Color(0xFF34D399) : const Color(0xFFA78BFA),
    transportKindForHost: (h) => h == 'h1' ? 'direct' : 'offline',
  );
}

void main() {
  test('mapper groups T3 wrapped native threads as satellites and links forks', () {
    final input = _sampleInput(meta: {
      'h1::t3:cmd-1': const ThreadMeta(tags: ['backend', 'urgent'], aiCategory: '研发/支付'),
      'h1::fork-1': const ThreadMeta(tags: ['perf'], aiCategory: '研发/压测'),
    });

    final snap = BattlefieldMapper.build(
      input,
      layoutMode: BattleLayoutMode.project,
      version: 1,
      now: DateTime.fromMillisecondsSinceEpoch(1735800000 * 1000),
    );

    expect(snap.islands.length, 2);
    expect(snap.stats.onlineIslands, 1);
    // native-1 and native-2 are absorbed as satellites under t3:cmd-1.
    expect(snap.armies.length, 3);
    expect(snap.stats.satellites, 2);
    expect(snap.supplyLines.length, 1);
    expect(snap.allTags, ['backend', 'perf', 'urgent']);

    final cmd = snap.armyByKey('h1::t3:cmd-1');
    expect(cmd, isNotNull);
    expect(cmd!.unitClass, UnitClass.strategist);
    expect(cmd.stance, ArmyStance.fighting);
    expect(cmd.isFavorite, isTrue);

    final fork = snap.armyByKey('h1::fork-1');
    expect(fork, isNotNull);
    expect(fork!.hasDraft, isTrue);
    expect(fork.unread, isTrue);
    expect(fork.unitClass, UnitClass.airship);

    // Spatial hit-test finds the commander directly.
    final hitIdx = snap.spatialGrid.hitTest(snap.armies, cmd.x, cmd.y, 12);
    expect(hitIdx, isNotNull);
    expect(snap.armies[hitIdx!].key, cmd.key);
  });

  test('mapper is deterministic and supports all four layout modes', () {
    final input = _sampleInput(meta: {
      'h1::t3:cmd-1': const ThreadMeta(aiCategory: '工程/核心'),
    });
    final now = DateTime.fromMillisecondsSinceEpoch(1735800000 * 1000);

    final p1 = BattlefieldMapper.build(input,
        layoutMode: BattleLayoutMode.project, version: 1, now: now);
    final p2 = BattlefieldMapper.build(input,
        layoutMode: BattleLayoutMode.project, version: 2, now: now);
    expect(p1.terrainSignature, p2.terrainSignature);
    expect(p1.armies.first.position, p2.armies.first.position);

    for (final mode in BattleLayoutMode.values) {
      final w = BattlefieldMapper.build(input,
          layoutMode: mode, version: 1, now: now);
      expect(w.islands, isNotEmpty, reason: 'mode=$mode');
      expect(w.armies.length, 3, reason: 'mode=$mode');
    }
  });

  test('simulation pools particles and classifies thread events cleanly', () {
    final world = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final sim = BattlefieldSimulation(maxParticleCapacity: 12);
    sim.syncWorld(world, snapInstant: true);
    const settings = BattlefieldSettings(quality: BattleQuality.eco);
    final army = world.armies.first;

    final sfx = sim.triggerEvent(
      army: army,
      kind: BattleEventKind.toolStrike,
      settings: settings,
    );
    expect(sfx, BattleSfxKind.sword);
    expect(sim.hasLiveFx, isTrue);
    expect(sim.liveLogs.length, 1);

    // Advance past particle life -> FX cools down cleanly.
    for (var i = 0; i < 40; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(sim.hasLiveFx, isFalse);

    expect(
      BattlefieldSimulation.classifyThreadEvent({'kind': 'prompt.request'})?.$1,
      BattleEventKind.promptAlert,
    );
    expect(
      BattlefieldSimulation.classifyThreadEvent({
        'kind': 'item.completed',
        'item': {'kind': 'reasoning'},
      })?.$1,
      BattleEventKind.reasoning,
    );
  });

  test('camera screen/world transforms round-trip accurately', () {
    final cam = BattlefieldCamera();
    const vp = Size(400, 800);
    cam.fitWorld(const Rect.fromLTWH(0, 0, 1000, 600), vp);
    const pt = Offset(240, 310);
    final w = cam.screenToWorld(pt, vp);
    final back = cam.worldToScreen(w, vp);
    expect((back - pt).distance, lessThan(0.01));
  });

  test('settings serialize/deserialize safely and audio generates valid WAV', () {
    const s = BattlefieldSettings(
      sfxEnabled: false,
      sfxVolume: 0.72,
      sfxCooldownMs: 400,
      timeOfDay: BattleTimeOfDay.night,
      quality: BattleQuality.ultra,
      defaultLayout: BattleLayoutMode.harness,
      showHiddenArmies: true,
    );
    final restored = BattlefieldSettings.fromJson(s.toJson());
    expect(restored.sfxEnabled, isFalse);
    expect(restored.sfxVolume, closeTo(0.72, 0.001));
    expect(restored.sfxCooldownMs, 400);
    expect(restored.timeOfDay, BattleTimeOfDay.night);
    expect(restored.quality, BattleQuality.ultra);
    expect(restored.defaultLayout, BattleLayoutMode.harness);
    expect(restored.showHiddenArmies, isTrue);

    for (final kind in BattleSfxKind.values) {
      final wav = BattlefieldAudio.synthesizeWav(kind);
      expect(wav.length, greaterThan(44));
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    }
  });

  testWidgets('BattlefieldScreen mounts, switches layout, opens settings',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = CodexClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      MaterialApp(home: BattlefieldScreen(client: client)),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('像素战场'), findsOneWidget);
    expect(find.text('大陆 · 集团军'), findsOneWidget);
    expect(find.text('AI 领地'), findsOneWidget);

    await tester.tap(find.text('AI 领地'));
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byTooltip('战场设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('总声效开关'), findsOneWidget);
    expect(find.text('声效与音效'), findsOneWidget);
    final scrollable = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(find.text('画质档位'), 180,
        scrollable: scrollable);
    expect(find.text('画质档位'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.text('渲染引擎：自研零依赖 Flutter 微引擎'), 220,
        scrollable: scrollable);
    expect(find.text('渲染引擎：自研零依赖 Flutter 微引擎'), findsOneWidget);
  });

  testWidgets('BattlefieldScreen focuses target sub-legion when opened from chat',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = CodexClient();
    addTearDown(client.dispose);
    client.hosts['h1'] = CodexHost(
      id: 'h1',
      name: 'Host-126',
      online: true,
      projects: const [
        CodexProject(id: 'p1', name: 'Capable', path: '/repos/capable'),
      ],
      threads: {
        't1': const CodexThread(
          id: 't1',
          hostId: 'h1',
          title: '战场视图调试',
          preview: '',
          cwd: '/repos/capable',
          projectId: 'p1',
          pinned: false,
          status: 'active',
          updatedAt: 1735800000,
          createdAt: 1735700000,
          provider: 'codex',
        ),
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: BattlefieldScreen(
          client: client,
          initialFocusThreadKey: 'h1::t1',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('下级军团 · 战场视图调试'), findsOneWidget);
    expect(find.textContaining('Capable集团军'), findsOneWidget);
    expect(find.text('全局视野'), findsOneWidget);
  });
}
