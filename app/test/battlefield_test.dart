import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vibe_hub/battlefield/battlefield_arena_sheet.dart';
import 'package:vibe_hub/battlefield/battlefield_artifacts.dart';
import 'package:vibe_hub/battlefield/battlefield_audio.dart';
import 'package:vibe_hub/battlefield/battlefield_camera.dart';
import 'package:vibe_hub/battlefield/battlefield_mapper.dart';
import 'package:vibe_hub/battlefield/battlefield_models.dart';
import 'package:vibe_hub/battlefield/battlefield_screen.dart';
import 'package:vibe_hub/battlefield/battlefield_settings.dart';
import 'package:vibe_hub/battlefield/battlefield_simulation.dart';
import 'package:vibe_hub/battlefield/rts_ai_director.dart';
import 'package:vibe_hub/battlefield/rts_asset_index.dart';
import 'package:vibe_hub/battlefield/rts_asset_sheet.dart';
import 'package:vibe_hub/battlefield/rts_builder.dart';
import 'package:vibe_hub/battlefield/rts_command_api.dart';
import 'package:vibe_hub/battlefield/rts_enemy_extractor.dart';
import 'package:vibe_hub/battlefield/rts_models.dart';
import 'package:vibe_hub/battlefield/rts_painter.dart';
import 'package:vibe_hub/battlefield/rts_persistence.dart';
import 'package:vibe_hub/battlefield/rts_recorder.dart';
import 'package:vibe_hub/battlefield/rts_simulation.dart';
import 'package:vibe_hub/battlefield/rts_terrain.dart';
import 'package:vibe_hub/battlefield/rts_viewport_streamer.dart';
import 'package:vibe_hub/battlefield/rts_widgets.dart';
import 'package:vibe_hub/jarvis/gateway.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/meta_models.dart';
import 'package:vibe_hub/models/rule_models.dart';
import 'package:vibe_hub/services/codex_client.dart';

BattlefieldInput _sampleInput({
  Map<String, ThreadMeta> meta = const {},
  ThreadSnapshotData? Function(String hostId, String threadId)? snapshotOf,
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
    getCachedSnapshot: snapshotOf ?? (_, __) => null,
    favoriteKeys: const {'h1_t3:cmd-1'},
    draftKeys: const {'h1_fork-1'},
    noteKeys: const {},
    hostShortLabel: (h) => h == 'h1' ? '126' : '168',
    hostColor: (h) =>
        h == 'h1' ? const Color(0xFF34D399) : const Color(0xFFA78BFA),
    transportKindForHost: (h) => h == 'h1' ? 'direct' : 'offline',
  );
}

void main() {
  test('mapper deduplicates bound T3/Codex pairs and maps modern unit classes',
      () {
    final input = _sampleInput(meta: {
      'h1::t3:cmd-1':
          const ThreadMeta(tags: ['backend', 'urgent'], aiCategory: '研发/支付'),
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
    // native-1 and native-2 are strictly folded into t3:cmd-1.
    expect(snap.armies.length, 3);
    expect(snap.stats.satellites, 2);
    expect(snap.stats.deduplicatedCount, 2);
    expect(snap.supplyLines.length, 1);
    expect(snap.allTags, ['backend', 'perf', 'urgent']);

    final cmd = snap.armyByKey('h1::t3:cmd-1');
    expect(cmd, isNotNull);
    expect(cmd!.unitClass, UnitClass.commandVec);
    expect(cmd.stance, ArmyStance.fighting);
    expect(cmd.isFavorite, isTrue);

    // Alias lookup resolves native Codex thread back to canonical T3 legion.
    expect(snap.armyByKey('h1::native-1')?.key, 'h1::t3:cmd-1');
    expect(snap.armyByKey('h1::native-2')?.key, 'h1::t3:cmd-1');
    expect(
      snap.boundChildKeysOf('h1::t3:cmd-1'),
      ['h1::native-1', 'h1::native-2'],
    );

    final fork = snap.armyByKey('h1::fork-1');
    expect(fork, isNotNull);
    expect(fork!.hasDraft, isTrue);
    expect(fork.unread, isTrue);
    expect(fork.unitClass, UnitClass.chopper);

    final hitIdx = snap.spatialGrid.hitTest(snap.armies, cmd.x, cmd.y, 12);
    expect(hitIdx, isNotNull);
    expect(snap.armies[hitIdx!].key, cmd.key);
  });

  test('archived T3 shell never hides a live native Codex thread', () {
    const liveNative = CodexThread(
      id: 'codex-live',
      hostId: 'h1',
      title: '活着的原生任务',
      preview: '',
      cwd: '/repos/app',
      projectId: 'p1',
      pinned: false,
      status: 'active',
      updatedAt: 1735800100,
      createdAt: 1735800000,
      provider: 'codex',
    );
    const archivedShell = CodexThread(
      id: 't3:old-shell',
      nativeThreadIds: ['codex-live'],
      hostId: 'h1',
      title: '已归档外壳',
      preview: '',
      cwd: '/repos/app',
      projectId: 'p1',
      pinned: false,
      status: 'archived',
      updatedAt: 1735800050,
      createdAt: 1735790000,
      provider: 't3',
    );
    final canon = BattlefieldMapper.canonicalizeThreads(
      [liveNative, archivedShell],
    );
    expect(canon.absorbedNativeKeys, isNot(contains('h1::codex-live')));
  });

  test('spacious bay layout separates 330+ threads without coordinate overlap',
      () {
    final threads = <String, CodexThread>{};
    for (var i = 0; i < 330; i++) {
      threads['t-$i'] = CodexThread(
        id: 't-$i',
        hostId: 'h1',
        title: '作战单元 $i',
        preview: '',
        cwd: '/repos/capable',
        projectId: 'p1',
        pinned: i < 5,
        status: i == 0 ? 'active' : 'idle',
        updatedAt: 1735800000 - i * 60,
        createdAt: 1735700000,
        provider: 'codex',
      );
    }
    final input = BattlefieldInput(
      hosts: [
        CodexHost(
          id: 'h1',
          name: 'Host-168',
          online: true,
          projects: const [
            CodexProject(id: 'p1', name: 'Capable', path: '/repos/capable'),
          ],
          threads: threads,
        ),
      ],
      threadMeta: (_, __) => const ThreadMeta(),
      projectMeta: (_, __) => const ProjectMeta(),
      hostMeta: (_) => null,
      isHostAvailable: (_) => true,
      isThreadUnread: (_) => false,
      getCachedSnapshot: (_, __) => null,
      favoriteKeys: const {},
      draftKeys: const {},
      noteKeys: const {},
      hostShortLabel: (_) => '168',
      hostColor: (_) => const Color(0xFFA78BFA),
      transportKindForHost: (_) => 'direct',
    );

    final world = BattlefieldMapper.build(
      input,
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    expect(world.armies.length, 330);
    // Ensure distinct positions across all 330 armies (frontline + reserve).
    for (var i = 0; i < world.armies.length; i++) {
      for (var j = i + 1; j < world.armies.length; j++) {
        final d = (world.armies[i].position - world.armies[j].position).distance;
        expect(d, greaterThanOrEqualTo(30.0),
            reason: 'armies $i and $j overlapped ($d)');
      }
    }
  });

  test('artifacts classifier distinguishes READ/WRITE/CMD and intermediate/final',
      () {
    const readItem = ChatItem(
      id: 'i-read',
      kind: 'tool',
      title: 'read_file',
      text: '读取代码',
      detail: r'$ read_file C:\repos\app\lib\main.dart',
      status: 'completed',
    );
    const writeItem = ChatItem(
      id: 'i-write',
      kind: 'tool',
      title: 'edit_file',
      text: '修改核心文件',
      status: 'completed',
      changes: [
        FileDiffEntry(
          path: r'C:\repos\app\lib\battlefield_screen.dart',
          name: 'battlefield_screen.dart',
          additions: 42,
          deletions: 8,
          diff: '',
        ),
        FileDiffEntry(
          path: r'C:\repos\app\test\scratch_tmp.dart',
          name: 'scratch_tmp.dart',
          additions: 5,
          deletions: 0,
          diff: '',
        ),
      ],
    );
    const cmdItem = ChatItem(
      id: 'i-cmd',
      kind: 'tool',
      title: 'command_execution',
      text: 'pwsh build',
      detail: r'$ pwsh -File scripts/build_apk.ps1',
      status: 'inProgress',
    );

    expect(BattlefieldArtifacts.classifyItem(readItem), TacticalOpKind.read);
    expect(BattlefieldArtifacts.classifyItem(writeItem), TacticalOpKind.edit);
    expect(BattlefieldArtifacts.classifyItem(cmdItem), TacticalOpKind.command);
    expect(cmdItem.isRunning, isTrue);
    expect(readItem.isRunning, isFalse);

    expect(
      BattlefieldArtifacts.classifyArtifactTier('app/release/vibe-hub.apk'),
      ArtifactTier.finalProduct,
    );
    expect(
      BattlefieldArtifacts.classifyArtifactTier('app/lib/main.dart'),
      ArtifactTier.finalProduct,
    );
    expect(
      BattlefieldArtifacts.classifyArtifactTier('app/test/foo_test.dart'),
      ArtifactTier.intermediate,
    );
    expect(
      BattlefieldArtifacts.classifyArtifactTier('scratch/debug.log'),
      ArtifactTier.intermediate,
    );

    final primarySnap = ThreadSnapshotData(
      threadId: 't3:cmd-1',
      hostId: 'h1',
      title: '主指挥',
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: const [readItem, writeItem, cmdItem],
    );
    final childSnap = ThreadSnapshotData(
      threadId: 'native-1',
      hostId: 'h1',
      title: '原生子任务',
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'idle',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'child-op-1',
          kind: 'reasoning',
          text: '排查支付重试策略',
          status: 'completed',
        ),
      ],
    );

    final world = BattlefieldMapper.build(
      _sampleInput(snapshotOf: (h, t) => t == 't3:cmd-1' ? primarySnap : null),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = world.armyByKey('h1::t3:cmd-1')!;
    final arena = BattlefieldArtifacts.buildArena(
      army: army,
      snapshot: primarySnap,
      childSnapshots: [(label: '原生子任务', snapshot: childSnap)],
    );

    expect(arena.hasRealData, isTrue);
    expect(arena.sourceCount, 2);
    expect(arena.allOps.length, 4);
    expect(arena.allOps.first.active, isTrue);
    expect(arena.allOps.first.command, contains('build_apk.ps1'));
    expect(
      arena.allOps.any((o) => o.fromChildLabel == '原生子任务'),
      isTrue,
    );
    expect(arena.summary.readOps, 1);
    expect(arena.summary.writeOps, 1);
    expect(arena.summary.cmdOps, 1);
    expect(arena.summary.reasoningOps, 1);
    expect(arena.summary.finalCount, greaterThanOrEqualTo(1));
    expect(arena.summary.intermediateCount, greaterThanOrEqualTo(1));
  });

  test('ChatItem.isRunning detects inProgress, running, waiting, streaming', () {
    for (final s in ['streaming', 'inProgress', 'running', 'waiting']) {
      expect(
        ChatItem(id: s, kind: 'tool', text: 'x', status: s).isRunning,
        isTrue,
        reason: 'status=$s should be running',
      );
    }
    for (final s in ['completed', 'failed', 'idle', '']) {
      expect(
        ChatItem(id: s, kind: 'tool', text: 'x', status: s).isRunning,
        isFalse,
        reason: 'status=$s should not be running',
      );
    }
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

  test('settings serialize/deserialize safely and audio generates audible WAV',
      () {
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
      final bd = ByteData.sublistView(wav, 44);
      var maxAmp = 0;
      for (var i = 0; i + 1 < bd.lengthInBytes; i += 2) {
        final v = bd.getInt16(i, Endian.little).abs();
        if (v > maxAmp) maxAmp = v;
      }
      expect(maxAmp, greaterThan(1000), reason: '$kind WAV should be audible');
    }
  });

  testWidgets('BattlefieldScreen mounts unified mega-map, opens AI console & settings',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = CodexClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      MaterialApp(home: BattlefieldScreen(client: client)),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('红警战场'), findsOneWidget);
    expect(find.text('指挥台/AI'), findsOneWidget);
    expect(find.text('定位全图'), findsOneWidget);

    await tester.tap(find.text('指挥台/AI'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('红警指挥台 · API / AI Director'), findsOneWidget);
    expect(find.text('建海军船坞'), findsOneWidget);
    await tester.tap(find.text('建海军船坞'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.textContaining('API 直调'), findsOneWidget);
    Navigator.of(tester.element(find.text('红警指挥台 · API / AI Director'))).pop();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byTooltip('战场设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('音效'), findsOneWidget);
    expect(find.text('画面'), findsOneWidget);
    expect(find.text('性能'), findsOneWidget);
    expect(find.text('编组'), findsOneWidget);
    expect(find.text('总声效开关'), findsOneWidget);

    await tester.tap(find.text('画面'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('画质档位'), findsOneWidget);

    await tester.tap(find.text('性能'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.scrollUntilVisible(
      find.text('渲染引擎：自研零依赖 Flutter 微引擎'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('渲染引擎：自研零依赖 Flutter 微引擎'), findsOneWidget);

    await tester.tap(find.text('编组'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('进入时默认阵型'), findsOneWidget);
  });

  testWidgets('BattlefieldScreen flies inline inside unified mega-map & opens Arena sheet',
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
    client.decodeSnapshot('h1', 't1', {
      'thread': {
        'id': 't1',
        'hostId': 'h1',
        'title': '战场视图调试',
        'cwd': '/repos/capable',
        'status': 'active',
        'items': [
          {
            'id': 'cmd-live',
            'kind': 'tool',
            'title': 'command_execution',
            'text': 'build apk',
            'detail': r'$ pwsh -File scripts/build_apk.ps1',
            'status': 'inProgress',
          },
          {
            'id': 'edit-1',
            'kind': 'tool',
            'title': 'edit_file',
            'text': 'update painter',
            'status': 'completed',
            'changes': [
              {
                'path': 'app/lib/battlefield/battlefield_painter.dart',
                'name': 'battlefield_painter.dart',
                'additions': 120,
                'deletions': 24,
              }
            ],
          },
        ],
      },
    });

    await tester.pumpWidget(
      MaterialApp(
        home: BattlefieldScreen(
          client: client,
          initialFocusThreadKey: 'h1::t1',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('红警战场'), findsOneWidget);
    expect(find.text('指挥台/AI'), findsOneWidget);
    expect(find.text('实时'), findsOneWidget);
    expect(find.text('回放'), findsOneWidget);
    expect(find.text('战况明细'), findsWidgets);

    // Toggle into Replay mode and verify scrubber bar appears!
    await tester.tap(find.text('回放'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('#0 基地展开'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    await tester.tap(find.text('实时'));
    await tester.pump(const Duration(milliseconds: 120));

    final detailsChip = find.text('战况明细').first;
    await tester.ensureVisible(detailsChip);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(detailsChip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('战况明细 · 战场视图调试'), findsOneWidget);
    // Visible both inside the live RtsPhaseBanner and inside the Arena sheet.
    expect(find.textContaining('scripts/build_apk.ps1'), findsAtLeastNWidgets(1));
    expect(find.text('运行中'), findsOneWidget);

    final finalTab = find.descendant(
      of: find.byType(ChoiceChip),
      matching: find.textContaining('最终产物'),
    );
    await tester.ensureVisible(finalTab);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(finalTab);
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      find.text('app/lib/battlefield/battlefield_painter.dart'),
      findsOneWidget,
    );
  });

  test('RTS v2 enforces zero clones, semantic naming, strict ceasefire & replay timeline', () {
    final primarySnap = ThreadSnapshotData(
      threadId: 't3:cmd-1',
      hostId: 'h1',
      title: '主指挥',
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'idle',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'r1',
          kind: 'tool',
          title: 'read_file',
          text: '读配置',
          detail: r'$ read_file C:\repos\pay\config.dart',
          status: 'completed',
        ),
        ChatItem(
          id: 'p1',
          kind: 'tool',
          title: 'command_execution',
          text: 'pwsh',
          detail: r'$ "C:\Program Files\PowerShell\7\pwsh.exe" -Command "flutter test"',
          status: 'completed',
        ),
        ChatItem(
          id: 'p2',
          kind: 'tool',
          title: 'command_execution',
          text: 'pwsh',
          detail: r'$ "C:\Program Files\PowerShell\7\pwsh.exe" -Command "flutter test"',
          status: 'completed',
        ),
        ChatItem(
          id: 'p3',
          kind: 'tool',
          title: 'command_execution',
          text: 'pwsh',
          detail: r'$ "C:\Program Files\PowerShell\7\pwsh.exe" -Command "pwsh.exe -Command scripts/build_apk.ps1"',
          status: 'completed',
        ),
        ChatItem(
          id: 'w1',
          kind: 'tool',
          title: 'edit_file',
          text: '写网关',
          status: 'completed',
          changes: [
            FileDiffEntry(
              path: r'C:\repos\pay\gateway.dart',
              name: 'gateway.dart',
              additions: 90,
              deletions: 12,
              diff: '',
            ),
            FileDiffEntry(
              path: r'C:\repos\pay\test\scratch.tmp',
              name: 'scratch.tmp',
              additions: 10,
              deletions: 0,
              diff: '',
            ),
          ],
        ),
        ChatItem(
          id: 'w2',
          kind: 'tool',
          title: 'edit_file',
          text: '再改网关',
          status: 'completed',
          changes: [
            FileDiffEntry(
              path: r'C:\repos\pay\gateway.dart',
              name: 'gateway.dart',
              additions: 15,
              deletions: 4,
              diff: '',
            ),
          ],
        ),
      ],
    );

    final snap = BattlefieldMapper.build(
      _sampleInput(snapshotOf: (h, t) => t == 't3:cmd-1' ? primarySnap : null),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    // Construct a genuinely idle/ended army for strict ceasefire verification
    final baseArmy = snap.armyByKey('h1::t3:cmd-1')!;
    final idleArmy = BattleArmy(
      key: baseArmy.key,
      hostId: baseArmy.hostId,
      threadId: baseArmy.threadId,
      townId: baseArmy.townId,
      islandId: baseArmy.islandId,
      title: baseArmy.title,
      rawTitle: baseArmy.rawTitle,
      x: baseArmy.x,
      y: baseArmy.y,
      unitClass: baseArmy.unitClass,
      stance: ArmyStance.camping,
      hostColor: baseArmy.hostColor,
      hostLabel: baseArmy.hostLabel,
      projectLabel: baseArmy.projectLabel,
      aiCategory: baseArmy.aiCategory,
      tags: baseArmy.tags,
      pinned: baseArmy.pinned,
      unread: baseArmy.unread,
      hidden: baseArmy.hidden,
      archived: baseArmy.archived,
      hasDraft: baseArmy.hasDraft,
      hasNote: baseArmy.hasNote,
      isFavorite: baseArmy.isFavorite,
      hasPendingPrompt: false,
      updatedAtMs: baseArmy.updatedAtMs,
      activeSinceSec: null,
      recencyScore: baseArmy.recencyScore,
      powerLevel: baseArmy.powerLevel,
      cachedTurns: 6,
      cachedTools: baseArmy.cachedTools,
      cachedReasonings: baseArmy.cachedReasonings,
      cachedDiffAdd: baseArmy.cachedDiffAdd,
      cachedDiffDel: baseArmy.cachedDiffDel,
      cachedContextPct: baseArmy.cachedContextPct,
      scheduledCount: baseArmy.scheduledCount,
      forkParentKey: baseArmy.forkParentKey,
      satellites: baseArmy.satellites,
      seed: baseArmy.seed,
    );

    final world = RtsBuilder.buildSkirmish(army: idleArmy, snapshot: primarySnap);

    // 1. Buildings + BattleLab unlocked on complex diff/turns
    expect(world.buildings.any((b) => b.buildingKind == RtsBuildingKind.hqYard), isTrue);
    expect(world.buildings.any((b) => b.buildingKind == RtsBuildingKind.refinery), isTrue);
    expect(world.buildings.any((b) => b.buildingKind == RtsBuildingKind.warFactory), isTrue);
    expect(world.buildings.any((b) => b.buildingKind == RtsBuildingKind.battleLab), isTrue);

    // 2. STRICT zero-clone uniqueness across ALL entities!
    final skKeys = world.allEntities.map((e) => e.canonicalKey).toList();
    expect(skKeys.toSet().length, skKeys.length,
        reason: 'every skirmish entity must have a unique canonicalKey');

    // 3. Smart semantic naming: NO pwsh.exe clones; repeated flutter test expands into lively sibling units!
    expect(world.units.any((u) => u.label.toLowerCase().contains('pwsh')), isFalse);
    final testUnits = world.units
        .where((u) => u.canonicalKey == 'cmd:run_tests' || u.canonicalKey.startsWith('cmd:run_tests#'))
        .toList();
    expect(testUnits.length, 2,
        reason: '2 flutter test ops should expand into 2 real sibling artillery units');
    final testUnit = testUnits.first;
    expect(testUnit.stackCount, 1);
    expect(testUnit.label, contains('实弹演习测试'));
    expect(testUnit.label, isNot(contains('×2')));
    // Combat/test units MUST target the Red Hostile Test Bunker, NEVER our own codebase files!
    final hostile = world.resources.firstWhere(
      (r) => r.resourceKind == RtsResourceKind.hostileTarget,
    );
    expect(testUnit.targetEntityId, hostile.id);
    // Edit units MUST perform welding/construction (repair), NEVER shoot their own file!
    final editUnit = world.units.firstWhere((u) => u.canonicalKey == 'edit:gateway.dart');
    expect(editUnit.defaultOrder, RtsOrderKind.repair);
    expect(world.units.any((u) => u.canonicalKey == 'cmd:build_apk'), isTrue);
    // Healthy normal conversation MUST NOT falsely trigger low power!
    expect(world.isLowPower, isFalse);

    // Duplicate edits to gateway.dart fold into ONE unique resource!
    final gatewayNodes = world.resources
        .where((r) => r.label.contains('gateway.dart'))
        .toList();
    expect(gatewayNodes.length, 1);

    // 4. STRICT LIVE ceasefire sync: ended/idle conversation fires ZERO fake shots & ZERO drift!
    expect(world.liveState, RtsLiveState.ceasefire);
    final sim = RtsSimulation();
    final playedSfx = <BattleSfxKind>[];
    sim.onSfx = playedSfx.add;
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    final initialPositions = {for (final u in world.units) u.id: u.position};
    for (var i = 0; i < 200; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(sim.projectiles, isEmpty);
    expect(playedSfx, isEmpty);
    for (final u in world.units) {
      expect((u.position - initialPositions[u.id]!).distance, lessThan(0.01));
    }

    // Active combat demo/firing MUST emit audible SFX!
    sim.triggerDemoSalvo(testUnit, world, settings);
    expect(playedSfx, contains(BattleSfxKind.sword));

    // 5. Explicit player move order moves unit even in ceasefire
    final tank = world.units.firstWhere((u) => u.canonicalKey == 'cmd:build_apk');
    sim.issueMoveOrder(tank, 980, 720, world.bounds);
    for (var i = 0; i < 240; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect((tank.position - const Offset(980, 720)).distance, lessThan(60));

    // 6. REPLAY chronological timeline hides future entities & steps forward cleanly
    expect(world.maxReplayStep, 6);
    sim.enterReplayMode(world, startStep: 0, autoPlay: false);
    expect(sim.sessionMode, RtsSessionMode.replay);
    expect(sim.isEntityVisible(world.entityById('bld:hq')!), isTrue);
    expect(sim.isEntityVisible(tank), isFalse);
    sim.seekReplay(world, world.maxReplayStep, settings);
    expect(sim.isEntityVisible(tank), isTrue);

    // 7. Global Theater: STRICT 1 unique unit per canonical conversation (ZERO cloned escorts!)
    final theater = RtsBuilder.buildTheater(snap);
    final thKeys = theater.allEntities.map((e) => e.canonicalKey).toList();
    expect(thKeys.toSet().length, thKeys.length,
        reason: 'theater entities must be strictly unique');
    expect(theater.units.length, snap.armies.length);
    expect(theater.deduplicatedCount, 2);
  });

  test('RtsPersistence preserves rearranged positions & attributes and auto-arranges cleanly', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world1 = RtsBuilder.buildTheater(snap);
    final store = RtsPersistence();
    final unit = world1.units.first;
    unit.x = 777.5;
    unit.y = 444.2;
    unit.heading = 1.25;
    unit.stats.xp = 120;
    unit.stats.rank = 3;
    unit.stats.kills = 42;
    store.saveEntity(world1, 'theater', unit, immediate: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Reload cleanly with a fresh RtsPersistence + rebuilt world
    final store2 = RtsPersistence();
    await store2.loadScope('theater');
    final world2 = RtsBuilder.buildTheater(snap);
    final restoredCount = store2.applyToWorld(world2, 'theater');
    expect(restoredCount, 1);
    final restoredUnit = world2.units.firstWhere(
      (u) => u.canonicalKey == unit.canonicalKey,
    );
    expect(restoredUnit.x, closeTo(777.5, 0.2));
    expect(restoredUnit.y, closeTo(444.2, 0.2));
    expect(restoredUnit.heading, closeTo(1.25, 0.01));
    expect(restoredUnit.stats.xp, 120);
    expect(restoredUnit.stats.rank, 3);
    expect(restoredUnit.stats.kills, 42);
    expect(restoredUnit.hasSavedPose, isTrue);

    // Auto-arrange perimeter & parade formations
    RtsPersistence.applyAutoFormation(world2, RtsFormationPreset.parade);
    final paradePos = world2.units.map((u) => u.position).toList();
    expect(paradePos.length, world2.units.length);
    for (var i = 0; i < paradePos.length; i++) {
      for (var j = i + 1; j < paradePos.length; j++) {
        expect((paradePos[i] - paradePos[j]).distance, greaterThanOrEqualTo(50));
      }
    }
    await store2.saveWorld(world2, 'theater');

    // Clear restores default behavior cleanly
    await store2.clearScope('theater');
    expect(store2.cachedScope('theater'), isEmpty);
    store.dispose();
    store2.dispose();
  });

  testWidgets('BattlefieldArenaSheetContent exposes onOpenChat callback',
      (tester) async {
    var opened = false;
    final world = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final arena = BattlefieldArtifacts.buildArena(
      army: world.armies.first,
      snapshot: null,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BattlefieldArenaSheetContent(
            arena: arena,
            onOpenChat: () => opened = true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入对话'));
    expect(opened, isTrue);
  });

  test('Unified Mega-Map guarantees zero unit-on-base overlap even with 330+ threads & includes navy', () {
    final threads = <String, CodexThread>{};
    for (var i = 0; i < 330; i++) {
      threads['t-$i'] = CodexThread(
        id: 't-$i',
        hostId: 'h1',
        title: '军团 $i',
        preview: '',
        cwd: '/repos/capable',
        projectId: 'p1',
        pinned: i < 2,
        status: i == 0 ? 'active' : 'idle',
        updatedAt: 1735800000 - i * 30,
        createdAt: 1735700000,
        provider: 'codex',
      );
    }
    final input = BattlefieldInput(
      hosts: [
        CodexHost(
          id: 'h1',
          name: 'Host-168',
          online: true,
          projects: const [
            CodexProject(id: 'p1', name: 'Capable', path: '/repos/capable'),
          ],
          threads: threads,
        ),
      ],
      threadMeta: (_, __) => const ThreadMeta(),
      projectMeta: (_, __) => const ProjectMeta(),
      hostMeta: (_) => null,
      isHostAvailable: (_) => true,
      isThreadUnread: (_) => false,
      getCachedSnapshot: (_, __) => null,
      favoriteKeys: const {},
      draftKeys: const {},
      noteKeys: const {},
      hostShortLabel: (_) => '168',
      hostColor: (_) => const Color(0xFFA78BFA),
      transportKindForHost: (_) => 'direct',
    );
    final snap = BattlefieldMapper.build(
      input,
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final unified = RtsBuilder.buildUnifiedWorld(snap);

    // Must contain coastal naval yard + destroyer + submarine
    expect(unified.buildings.any((b) => b.buildingKind == RtsBuildingKind.navalYard), isTrue);
    expect(unified.units.any((u) => u.unitKind == RtsUnitKind.destroyer), isTrue);
    expect(unified.units.any((u) => u.unitKind == RtsUnitKind.submarine), isTrue);

    // ZERO conversation units may sit on top of ANY walled base pad!
    final convUnits = unified.units.where((u) => u.id.startsWith('army:')).toList();
    expect(convUnits.length, 330);
    for (final u in convUnits) {
      for (final pad in unified.basePads) {
        expect(pad.rect.contains(u.position), isFalse,
            reason: 'unit ${u.id} overlapped base pad ${pad.label}');
      }
    }
    // Check clean spacing across staging yard units
    for (var i = 0; i < convUnits.length; i++) {
      for (var j = i + 1; j < convUnits.length; j++) {
        expect((convUnits[i].position - convUnits[j].position).distance,
            greaterThanOrEqualTo(56.0));
      }
    }

    // Inline conversation deployment inserts ops inside the SAME unified mega-map!
    final sampleSnap = ThreadSnapshotData(
      threadId: 't-0',
      hostId: 'h1',
      title: '军团 0',
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: [
        ChatItem(
          id: 'cmd-1',
          kind: 'tool',
          title: 'command_execution',
          text: 'test',
          detail: r'$ flutter test',
          status: 'inProgress',
        ),
      ],
    );
    final focusPt = RtsBuilder.deployConversationOps(
      unified,
      snap.armies.first,
      sampleSnap,
    );
    expect(unified.bounds.contains(focusPt), isTrue);
    expect(unified.units.any((u) => u.id.startsWith('inl:')), isTrue);
    expect(unified.replayTimeline, isNotEmpty);
  });

  test('RtsCommandApi full lifecycle & ultra-fast 0-token RtsAiDirector routing', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    final store = RtsPersistence();
    final api = RtsCommandApi(
      getWorld: () => world,
      sim: sim,
      getSettings: () => const BattlefieldSettings(),
      persistence: store,
    );
    final ai = RtsAiDirector();
    await ai.load();

    // 1. Schema & query
    expect(RtsCommandApi.schema().length, greaterThanOrEqualTo(14));
    expect(api.queryWorldSummary()['projects'], greaterThan(0));

    // 2. Build navalYard -> damage -> repair -> destroy
    final built = api.execute({'cmd': 'build_structure', 'kind': 'navalYard', 'label': '试验船坞'});
    expect(built.ok, isTrue);
    final nyId = built.entityId!;
    final dmg = api.execute({'cmd': 'damage_structure', 'entityId': nyId, 'amount': 200});
    expect(dmg.ok, isTrue);
    expect(world.entityById(nyId)!.stats.hp, closeTo(650, 0.1));
    final rep = api.execute({'cmd': 'repair_structure', 'entityId': nyId});
    expect(rep.ok, isTrue);
    expect(world.entityById(nyId)!.stats.hp, closeTo(850, 0.1));
    final del = api.execute({'cmd': 'destroy_structure', 'entityId': nyId});
    expect(del.ok, isTrue);
    expect(world.entityById(nyId), isNull);

    // 3. Train navy / armor / air / harvester
    final tr = api.execute({'cmd': 'train_unit', 'kind': 'destroyer', 'count': 2});
    expect(tr.ok, isTrue);
    final dest = world.entityById(tr.entityId!)!;
    expect(dest.isNaval, isTrue);
    expect(api.execute({'cmd': 'train_unit', 'kind': 'apocalypse'}).ok, isTrue);
    expect(api.execute({'cmd': 'train_unit', 'kind': 'chopper'}).ok, isTrue);
    expect(api.execute({'cmd': 'train_unit', 'kind': 'harvester'}).ok, isTrue);

    // 4. Move, spawn hostile target, attack, stop
    expect(api.execute({'cmd': 'move_unit', 'entityId': dest.id, 'x': 600, 'y': 500}).ok, isTrue);
    final tgt = api.execute({'cmd': 'spawn_resource', 'kind': 'hostileTarget'});
    expect(tgt.ok, isTrue);
    expect(api.execute({'cmd': 'attack_target', 'entityId': dest.id, 'targetId': tgt.entityId}).ok, isTrue);
    expect(api.execute({'cmd': 'stop_unit', 'all': true}).ok, isTrue);
    expect(api.eventLog.length, greaterThanOrEqualTo(10));

    // 5. Ultra-fast 0-token local AI natural-language order + briefing + cached classify
    final outcome = await ai.dispatchNaturalOrder('造2艘驱逐舰和1辆天启坦克', api);
    expect(outcome.engine, 'local');
    expect(outcome.estimatedTokens, 0);
    expect(outcome.results.every((r) => r.ok), isTrue);

    final briefing = await ai.summarizeBattle(api);
    expect(briefing, contains('态势'));
    final cachedBriefing = await ai.summarizeBattle(api);
    expect(cachedBriefing, briefing);

    final cls1 = await ai.classifyCommand('docker compose up -d');
    final cls2 = await ai.classifyCommand('DOCKER COMPOSE UP -D');
    expect(cls1['unitKind'], 'destroyer');
    expect(cls2['label'], cls1['label']);

    store.dispose();
  });

  test('RtsBlackboxRecorder defaults ON, persists JSONL, pauses, exports, and clears', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = await Directory.systemTemp.createTemp('vibe_hub_rec_test_');
    try {
      final rec = RtsBlackboxRecorder(
        maxMemoryEntries: 50,
        flushBatchSize: 2,
      );
      expect(rec.enabled, isTrue);
      expect(rec.isUnlimitedArchive, isTrue);
      await rec.init(storageDirOverride: tmpDir);
      rec.record(source: 'bg', verb: 'turn.started', summary: '测试对话开始');
      rec.record(source: 'api', verb: 'train_unit', summary: '造驱逐舰');
      for (var i = 0; i < 65; i++) {
        rec.record(source: 'bg', verb: 'archive_item_$i', summary: '无上限存档条目 $i');
      }
      await rec.flushNow();

      // Memory ring stays bounded at 50 for zero RAM bloat while disk keeps ALL entries!
      expect(rec.entryCount, 50);
      expect(rec.totalRecordedCount, greaterThanOrEqualTo(68));
      expect(rec.archiveFileCount, 1);
      final jsonl = await rec.exportJsonl();
      expect(jsonl, contains('turn.started'));
      expect(jsonl, contains('train_unit'));
      expect(jsonl, contains('archive_item_0'));
      expect(jsonl, contains('archive_item_64'));
      expect(rec.diskBytes, greaterThan(0));

      await rec.setEnabled(false);
      final countWhilePaused = rec.totalRecordedCount;
      rec.record(source: 'bg', verb: 'ignored_event', summary: '不应记录');
      expect(rec.totalRecordedCount, countWhilePaused);

      await rec.setEnabled(true);
      rec.record(source: 'bg', verb: 'resumed_event', summary: '恢复后记录');
      final exported2 = await rec.exportJsonl();
      expect(exported2, contains('resumed_event'));
      expect(exported2, isNot(contains('ignored_event')));

      await rec.clear();
      expect(rec.entryCount, 0);
      expect(rec.totalRecordedCount, 0);
      expect(rec.archiveFileCount, 0);
      expect(rec.diskBytes, 0);
      rec.dispose();
    } finally {
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('Global shared file nexus deduplicates identical files across conversations', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    expect(snap.armies.length, greaterThanOrEqualTo(2));
    final unified = RtsBuilder.buildUnifiedWorld(snap);
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];

    final snapA = ThreadSnapshotData(
      threadId: armyA.threadId,
      hostId: armyA.hostId,
      title: armyA.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'fa-1',
          kind: 'tool',
          title: 'file_change',
          text: 'edit',
          detail: 'UPDATE app/lib/screens/chat_screen.dart',
          status: 'inProgress',
          changes: [
            FileDiffEntry(
              path: 'app/lib/screens/chat_screen.dart',
              name: 'chat_screen.dart',
              additions: 12,
              deletions: 3,
              diff: '',
            ),
          ],
        ),
      ],
    );
    final snapB = ThreadSnapshotData(
      threadId: armyB.threadId,
      hostId: armyB.hostId,
      title: armyB.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'fb-1',
          kind: 'tool',
          title: 'file_change',
          text: 'edit',
          detail: 'UPDATE app/lib/screens/chat_screen.dart',
          status: 'inProgress',
          changes: [
            FileDiffEntry(
              path: 'app/lib/screens/chat_screen.dart',
              name: 'chat_screen.dart',
              additions: 4,
              deletions: 1,
              diff: '',
            ),
          ],
        ),
      ],
    );

    RtsBuilder.deployConversationOps(unified, armyA, snapA);
    RtsBuilder.deployConversationOps(unified, armyB, snapB);

    final sharedNodes = unified.resources
        .where((r) => r.id == 'gfile:screens/chat_screen.dart')
        .toList();
    expect(sharedNodes.length, 1);
    final node = sharedNodes.single;
    expect(node.stackCount, 2);
    expect(node.subtitle, contains('2'));
    final linkedUnits = unified.units.where((u) => u.targetEntityId == node.id).toList();
    expect(linkedUnits.length, greaterThanOrEqualTo(2));
  });

  test('Combat lifecycle: shield/armor damage, destruction, XP bounty, turret auto-defense & enemy spawn API', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    final store = RtsPersistence();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    final api = RtsCommandApi(
      getWorld: () => world,
      sim: sim,
      persistence: store,
      getSettings: () => settings,
    );

    // 1. Place allied turret and spawn weak enemy drone nearby via API (far from default bases)
    final tx = world.bounds.right - 220;
    final ty = world.bounds.bottom - 220;
    final buildRes = api.execute({
      'cmd': 'build_structure',
      'kind': 'turret',
      'x': tx,
      'y': ty,
      'label': '防线炮塔A',
    });
    expect(buildRes.ok, isTrue);
    final turret = world.entityById(buildRes.entityId!)!;
    turret.isLiveActive = false; // even in ceasefire, turret MUST auto-defend vs real enemy!

    final spawnRes = api.execute({
      'cmd': 'spawn_enemy',
      'kind': 'drone',
      'x': tx - 110,
      'y': ty,
      'label': '敌方侦察机',
    });
    expect(spawnRes.ok, isTrue);
    final enemy = world.entityById(spawnRes.entityId!)!;
    expect(enemy.isEnemy, isTrue);
    expect(enemy.stats.maxShield, greaterThan(0));
    expect(enemy.deployProgress, lessThan(0.5),
        reason: 'newly spawned enemy must enter smoothly rather than popping in');
    expect((enemy.position - Offset(tx - 110, ty)).distance, greaterThan(20),
        reason: 'enemy must roll/fly in from further out toward rally point');
    final initialCredits = world.credits;

    // Step simulation until turret fires real shells, drains shield + HP, and destroys enemy
    for (var i = 0; i < 300; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
      if (world.entityById(enemy.id) == null) break;
    }
    expect(world.entityById(enemy.id), isNull,
        reason: 'allied turret should destroy hostile enemy unit in range');
    expect(turret.stats.kills, greaterThanOrEqualTo(1));
    expect(turret.stats.xp, greaterThanOrEqualTo(25));
    expect(world.credits, greaterThan(initialCredits));

    // 2. Newly trained unit rolls out smoothly from factory bay instead of teleporting
    final trainRes = api.execute({
      'cmd': 'train_unit',
      'kind': 'tank',
      'x': 900,
      'y': 600,
    });
    expect(trainRes.ok, isTrue);
    final newTank = world.entityById(trainRes.entityId!)!;
    expect(newTank.deployProgress, lessThan(0.5));
    expect(newTank.order, RtsOrderKind.move);

    // 3. Auto-formation with animate=true issues smooth move orders instead of instant teleport
    final tankBefore = newTank.position;
    RtsPersistence.applyAutoFormation(world, RtsFormationPreset.parade, animate: true);
    expect(newTank.position, equals(tankBefore));
    expect(newTank.order, RtsOrderKind.move);

    // 4. Lifecycle TTL expiration triggers smooth RETREAT to map edge before removal
    final tempEnemy = sim.spawnEnemyUnit(
      world,
      kind: RtsUnitKind.infantry,
      x: 220,
      y: world.bounds.bottom - 220,
      label: '限时突袭兵',
      ttlSeconds: 1.0,
      settings: settings,
    );
    expect(world.entityById(tempEnemy.id), isNotNull);
    for (var i = 0; i < 30; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(tempEnemy.isRetreating, isTrue,
        reason: 'expired ephemeral unit must retreat toward map edge first');
    expect(world.entityById(tempEnemy.id), isNotNull,
        reason: 'retreating unit must not pop out instantaneously');
    for (var i = 0; i < 200; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
      if (world.entityById(tempEnemy.id) == null) break;
    }
    expect(world.entityById(tempEnemy.id), isNull,
        reason: 'retreating unit despawns cleanly after reaching edge/timeout');

    // 3. Engineer welding advances buildProgress & HP durability to 100%
    final site = RtsEntity(
      id: 'res:test-site',
      canonicalKey: 'res:test-site',
      category: RtsEntityCategory.resource,
      faction: RtsFaction.neutral,
      resourceKind: RtsResourceKind.constructionSite,
      label: '待建工地',
      subtitle: 'test',
      x: 200,
      y: 200,
      radius: 20,
      teamColor: const Color(0xFF38BDF8),
      stats: RtsStats(hp: 20, maxHp: 100, buildProgress: 0.2),
    );
    final eng = RtsEntity(
      id: 'unit:test-eng',
      canonicalKey: 'unit:test-eng',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.engineer,
      label: '测试工程师',
      subtitle: 'test',
      x: 210,
      y: 200,
      radius: 12,
      teamColor: const Color(0xFF0EA5E9),
      order: RtsOrderKind.repair,
      defaultOrder: RtsOrderKind.repair,
      targetEntityId: site.id,
      isLiveActive: true,
      stats: RtsStats(hp: 100, maxHp: 100, speed: 60),
    );
    world.addEntity(site);
    world.addEntity(eng);
    for (var i = 0; i < 180; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(site.stats.buildProgress, greaterThanOrEqualTo(0.99));
    expect(site.stats.hp, closeTo(100, 1.0));
    expect(site.lifecycle, RtsEntityLifecycle.active);

    // 4. Harvester mining drains real ore vein durability & removes depleted vein
    final vein = RtsEntity(
      id: 'res:test-vein',
      canonicalKey: 'res:test-vein',
      category: RtsEntityCategory.resource,
      faction: RtsFaction.neutral,
      resourceKind: RtsResourceKind.oreIntermediate,
      label: '测试小矿脉',
      subtitle: 'test',
      x: 260,
      y: 200,
      radius: 18,
      teamColor: const Color(0xFFFBBF24),
      stats: RtsStats(hp: 50, maxHp: 50, cargo: 40, maxCargo: 40),
    );
    final harv = RtsEntity(
      id: 'unit:test-harv',
      canonicalKey: 'unit:test-harv',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.harvester,
      label: '测试采矿车',
      subtitle: 'test',
      x: 272,
      y: 200,
      radius: 14,
      teamColor: const Color(0xFFF59E0B),
      order: RtsOrderKind.harvest,
      defaultOrder: RtsOrderKind.harvest,
      targetEntityId: vein.id,
      isLiveActive: true,
      stats: RtsStats(hp: 200, maxHp: 200, speed: 60, maxCargo: 180),
    );
    world.addEntity(vein);
    world.addEntity(harv);
    for (var i = 0; i < 50; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(world.entityById(vein.id), isNull,
        reason: 'ore vein must collapse and disappear when cargo drains to 0');
    expect(harv.stats.cargo, greaterThan(0));

    // 5. Error event spawns a live hostile enemy raider drone
    final beforeEnemies = world.units.where((u) => u.isEnemy).length;
    sim.triggerThreadEvent(
      world: world,
      armyKey: snap.armies.first.key,
      armyTitle: snap.armies.first.title,
      kind: BattleEventKind.error,
      settings: settings,
    );
    expect(world.units.where((u) => u.isEnemy).length, beforeEnemies + 1);

    // 6. API spawn_enemy bunker creates hostile enemy building that deploys smoothly
    final bunkerRes = api.execute({
      'cmd': 'spawn_enemy',
      'kind': 'bunker',
      'x': 1200,
      'y': 1200,
    });
    expect(bunkerRes.ok, isTrue);
    final bunker = world.entityById(bunkerRes.entityId!)!;
    expect(bunker.isBuilding, isTrue);
    expect(bunker.isEnemy, isTrue);
    expect(bunker.lifecycle, RtsEntityLifecycle.spawning);
    for (var i = 0; i < 20; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(bunker.lifecycle, RtsEntityLifecycle.active);

    store.dispose();
  });

  test('Spacious mega-map grid, error-scaled enemy escorts & coordinated skirmish volleys', () {
    // 1. Unified mega-map places neighboring conversation units far apart
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final unified = RtsBuilder.buildUnifiedWorld(snap);
    final armyUnits = unified.units
        .where((u) => u.id.startsWith('army:'))
        .toList();
    expect(armyUnits.length, greaterThanOrEqualTo(2));
    for (var i = 0; i < armyUnits.length; i++) {
      for (var j = i + 1; j < armyUnits.length; j++) {
        final dist = (armyUnits[i].position - armyUnits[j].position).distance;
        expect(dist, greaterThanOrEqualTo(150.0),
            reason: 'neighboring conversations must keep readable separation');
      }
    }
    final minNeighborDist = armyUnits
        .map((u) => armyUnits
            .where((o) => o.id != u.id)
            .map((o) => (u.position - o.position).distance)
            .reduce((a, b) => a < b ? a : b))
        .reduce((a, b) => a < b ? a : b);
    expect(minNeighborDist, greaterThanOrEqualTo(400.0),
        reason: '+50% sparser squad spacing must give neighboring squads generous room');
    expect(minNeighborDist, lessThan(540.0),
        reason: 'sweet-spot spacing must not leave overly sparse empty fields');

    // 2. Active fighting skirmish with 5 errors scales bunker shield/HP & spawns escorts
    final fightingArmy = snap.armies.firstWhere((a) => a.stance == ArmyStance.fighting);
    final errorSnap = ThreadSnapshotData(
      threadId: fightingArmy.threadId,
      hostId: fightingArmy.hostId,
      title: fightingArmy.title,
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: [
        for (var i = 0; i < 5; i++)
          ChatItem(
            id: 'err-$i',
            kind: 'tool',
            title: 'command_execution',
            text: 'fail $i',
            detail: i == 0
                ? 'scripts/build_apk.ps1'
                : 'flutter test case_$i',
            status: 'failed',
          ),
        const ChatItem(
          id: 'diff-1',
          kind: 'tool',
          title: 'edit_file',
          text: 'fix',
          status: 'inProgress',
          changes: [
            FileDiffEntry(
              path: 'app/lib/battlefield/rts_simulation.dart',
              name: 'rts_simulation.dart',
              additions: 10,
              deletions: 2,
              diff: '',
            ),
          ],
        ),
      ],
    );
    final skirmish = RtsBuilder.buildSkirmish(army: fightingArmy, snapshot: errorSnap);
    final realEnemies = skirmish.units.where((u) => u.isEnemy).toList();
    expect(realEnemies.length, 5,
        reason: '5 distinct failed commands must map to 5 unique real causal enemies');
    expect(realEnemies.map((e) => e.canonicalKey).toSet().length, realEnemies.length);
    expect(realEnemies.every((e) => e.sourceQuote != null && e.resolutionKey != null), isTrue);

    // 3. Coordinated triggerThreadEvent choreography
    final sim = RtsSimulation();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    sim.triggerThreadEvent(
      world: skirmish,
      armyKey: fightingArmy.key,
      armyTitle: fightingArmy.title,
      kind: BattleEventKind.toolStrike,
      settings: settings,
    );
    expect(sim.projectiles.length, greaterThanOrEqualTo(2),
        reason: 'toolStrike must launch a coordinated multi-unit volley');

    sim.projectiles.clear();
    sim.triggerThreadEvent(
      world: skirmish,
      armyKey: fightingArmy.key,
      armyTitle: fightingArmy.title,
      kind: BattleEventKind.fileDiff,
      settings: settings,
    );
    expect(
      sim.projectiles.any((p) => p.kind == RtsProjectileKind.laserWeld),
      isTrue,
      reason: 'fileDiff must emit visible golden laserWeld arc to file node',
    );

    // Error escalation: #1 = +1 drone, #2 = +2 (drone + infantry)
    final beforeE = skirmish.units.where((u) => u.isEnemy).length;
    sim.triggerThreadEvent(
      world: skirmish,
      armyKey: fightingArmy.key,
      armyTitle: fightingArmy.title,
      kind: BattleEventKind.error,
      settings: settings,
    );
    expect(skirmish.units.where((u) => u.isEnemy).length, beforeE + 1);
    sim.triggerThreadEvent(
      world: skirmish,
      armyKey: fightingArmy.key,
      armyTitle: fightingArmy.title,
      kind: BattleEventKind.error,
      settings: settings,
    );
    expect(skirmish.units.where((u) => u.isEnemy).length, beforeE + 3);
  });

  testWidgets('RtsEntityInspector displays role badge, marquee title & opens Super Detail sheet', (tester) async {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final armyUnit = world.units.firstWhere((u) => u.id.startsWith('army:'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: RtsEntityInspector(
              entity: armyUnit,
              world: world,
              isFollowing: false,
              isSkirmish: false,
              commandMode: false,
              onToggleFollow: () {},
              onToggleCommandMode: () {},
              onDemoSalvo: () {},
              onClose: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('对话主车'), findsOneWidget);
    expect(find.text('详情'), findsOneWidget);
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(find.text('这是什么？ / 所属小队'), findsOneWidget);
    expect(find.text('完整属性数值'), findsOneWidget);
    expect(find.text('空间与标识元数据'), findsOneWidget);
  });

  test('Deep audit regressions: API power/shield/rename/stop, paused replay, tank shell & AI enemy routing', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    final store = RtsPersistence();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    final api = RtsCommandApi(
      getWorld: () => world,
      sim: sim,
      persistence: store,
      getSettings: () => settings,
    );

    // 1. Building power accounting reclaims on destroy_structure
    final usedBefore = world.powerUsed;
    final facRes = api.execute({'cmd': 'build_structure', 'kind': 'warFactory'});
    expect(facRes.ok, isTrue);
    expect(world.powerUsed, usedBefore + 35);
    expect(api.execute({'cmd': 'destroy_structure', 'entityId': facRes.entityId}).ok, isTrue);
    expect(world.powerUsed, usedBefore);

    // 2. damage_unit absorbs shield before HP; repair clears isFailed & sets buildProgress=1
    final eRes = api.execute({'cmd': 'spawn_enemy', 'kind': 'drone', 'x': 800, 'y': 600});
    final drone = world.entityById(eRes.entityId!)!;
    final initShield = drone.stats.shield;
    final initHp = drone.stats.hp;
    final dRes = api.execute({'cmd': 'damage_unit', 'entityId': drone.id, 'amount': 20});
    expect(dRes.ok, isTrue);
    expect(drone.stats.shield, closeTo(initShield - 20, 0.1));
    expect(drone.stats.hp, closeTo(initHp, 0.1));
    drone.isFailed = true;
    drone.stats.buildProgress = 0.5;
    api.execute({'cmd': 'repair_unit', 'entityId': drone.id});
    expect(drone.isFailed, isFalse);
    expect(drone.stats.buildProgress, closeTo(1.0, 0.01));

    // 3. rename_entity preserves dynamic motion, patrol, TTL & retreating flags
    drone.goalX = 999;
    drone.goalY = 777;
    drone.patrolRadius = 42;
    drone.isRetreating = true;
    drone.deathTimer = 0.2;
    drone.ageSeconds = 3.5;
    api.execute({'cmd': 'rename_entity', 'entityId': drone.id, 'label': '改名侦察机'});
    final renamed = world.entityById(drone.id)!;
    expect(renamed.label, '改名侦察机');
    expect(renamed.goalX, closeTo(999, 0.1));
    expect(renamed.goalY, closeTo(777, 0.1));
    expect(renamed.patrolRadius, closeTo(42, 0.1));
    expect(renamed.isRetreating, isTrue);
    expect(renamed.deathTimer, closeTo(0.2, 0.01));
    expect(renamed.ageSeconds, closeTo(3.5, 0.01));

    // 4. stop_unit(all: true) spares enemies
    api.execute({'cmd': 'stop_unit', 'all': true});
    expect(renamed.order, RtsOrderKind.attack);

    // 5. Paused replay freezes even enemies & retreating units
    sim.sessionMode = RtsSessionMode.replay;
    sim.replayPlaying = false;
    expect(sim.isEntityActing(renamed, world), isFalse);
    sim.enterLiveMode();

    // 6. Auto-formation ignores hostile enemies
    renamed.x = 1234;
    renamed.y = 987;
    RtsPersistence.applyAutoFormation(world, RtsFormationPreset.parade);
    expect(renamed.x, closeTo(1234, 0.1));
    expect(renamed.y, closeTo(987, 0.1));

    // 7. Tank fires punchy shell projectile (not rifle tracer)
    final tRes = api.execute({'cmd': 'train_unit', 'kind': 'tank', 'x': 600, 'y': 600});
    final tank = world.entityById(tRes.entityId!)!;
    sim.projectiles.clear();
    sim.triggerDemoSalvo(tank, world, settings);
    if (sim.projectiles.isNotEmpty) {
      expect(sim.projectiles.first.kind, RtsProjectileKind.shell);
    }

    // 8. Local AI routes 敌军/突袭/磁暴堡 to spawn_enemy & avoids parsing bare IDs as counts
    final enemyPlan = RtsAiDirector.parseLocalNaturalOrder('投放2辆敌军突袭');
    expect(enemyPlan.first['cmd'], 'spawn_enemy');
    expect(enemyPlan.first['count'], 2);
    final bunkerPlan = RtsAiDirector.parseLocalNaturalOrder('刷一座磁暴堡');
    expect(bunkerPlan.first['cmd'], 'spawn_enemy');
    expect(bunkerPlan.first['kind'], 'bunker');
    final targetPlan = RtsAiDirector.parseLocalNaturalOrder('投放一个演习靶堡');
    expect(targetPlan.first['cmd'], 'spawn_resource');
    final idPlan = RtsAiDirector.parseLocalNaturalOrder('造驱逐舰101');
    expect(idPlan.first['count'], 1);

    // 9. Blackbox clear() resets seq to 1
    final rec = RtsBlackboxRecorder(maxMemoryEntries: 20, flushBatchSize: 10);
    rec.record(source: 'sys', verb: 'a', summary: 'first');
    rec.record(source: 'sys', verb: 'b', summary: 'second');
    expect(rec.recentEntries().first.seq, 2);
    await rec.clear();
    rec.record(source: 'sys', verb: 'c', summary: 'after clear');
    expect(rec.recentEntries().first.seq, 1);
    rec.dispose();

    store.dispose();
  });

  test('RtsAiDirector reuses shared Jarvis Gateway (proxy, local-first, permanent cache)', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    final store = RtsPersistence();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    final api = RtsCommandApi(
      getWorld: () => world,
      sim: sim,
      persistence: store,
      getSettings: () => settings,
    );

    var proxyCalls = 0;
    final gw = Gateway()
      ..provider = 'auto'
      ..base = 'https://jarvis-proxy.local/v1'
      ..proxyBase = 'https://jarvis-proxy.local/v1'
      ..model = 'deepseek-flash'
      ..proxy = (path, body) async {
        proxyCalls++;
        expect(path, 'chat/completions');
        return {
          'usage': {
            'prompt_tokens_details': {'cached_tokens': 120},
          },
          'choices': [
            {
              'message': {
                'content': '[{"cmd":"train_unit","kind":"chopper","count":2}]',
              },
            },
          ],
        };
      };

    final director = RtsAiDirector()..attachGateway(() => gw);
    expect(director.isUsingJarvisGateway, isTrue);
    expect(director.hasActiveLlm, isTrue);
    expect(director.activeEngineLabel, contains('贾维斯'));
    expect(director.activeEngineLabel, contains('deepseek-flash'));
    expect(director.activeEngineLabel, contains('Bridge'));

    // 1. Standard order stays 0-token local (0 calls to Jarvis proxy)
    final localOut = await director.dispatchNaturalOrder('造2艘驱逐舰', api);
    expect(localOut.engine, 'local');
    expect(proxyCalls, 0);

    // 2. Ambiguous natural order escalates through shared Jarvis Gateway
    final llmOut = await director.dispatchNaturalOrder('空降两组支援力量', api);
    expect(proxyCalls, 1);
    expect(llmOut.engine, '贾维斯:deepseek-flash');
    expect(llmOut.results.first.ok, isTrue);
    expect(gw.cached, 120);

    // 3. Repeating the exact same order hits permanent cache (still 1 proxy call!)
    final cacheOut = await director.dispatchNaturalOrder('空降两组支援力量', api);
    expect(proxyCalls, 1);
    expect(cacheOut.cacheHit, isTrue);
    expect(cacheOut.engine, 'cache');

    store.dispose();
  });

  test('Repeated ops unstack into fanned sibling units & spatial grid accelerates queries', () {
    final army = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    ).armies.first;
    final snap = ThreadSnapshotData(
      threadId: army.threadId,
      hostId: army.hostId,
      title: army.title,
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'completed',
      more: false,
      before: null,
      items: [
        for (var i = 0; i < 8; i++)
          ChatItem(
            id: 'git-$i',
            kind: 'tool',
            title: 'command_execution',
            text: '',
            detail: 'git status',
            status: 'completed',
          ),
      ],
    );
    final skirmish = RtsBuilder.buildSkirmish(army: army, snapshot: snap);
    final drones = skirmish.units
        .where((u) => u.canonicalKey == 'cmd:git_inspect' || u.canonicalKey.startsWith('cmd:git_inspect#'))
        .toList();
    // 8 git status calls expand into 6 real fanned drones + lead overflow (+2)
    expect(drones.length, 6);
    final lead = drones.firstWhere((u) => u.canonicalKey == 'cmd:git_inspect');
    expect(lead.label, contains('+2'));
    expect(lead.stackCount, 3);
    // All 6 drones occupy distinct spread positions (no pileup!)
    for (var i = 0; i < drones.length; i++) {
      for (var j = i + 1; j < drones.length; j++) {
        expect((drones[i].position - drones[j].position).distance, greaterThan(18.0));
      }
    }
    // Spatial nearestMatching agrees with world enemy count
    expect(skirmish.enemyCount, 0);
    final near = skirmish.nearestMatching(
      lead.x,
      lead.y,
      (e) => e.id != lead.id && e.isUnit,
      maxDist: 220,
    );
    expect(near, isNotNull);
    expect(skirmish.spatialDirty, isFalse);
  });

  test('preserveLiveState & deployConversationOps preserve HP, pose, expandedArmyKeys & API entities', () {
    final snap1 = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap1.armies.first;
    final items = <ChatItem>[
      for (var i = 0; i < 18; i++)
        ChatItem(
          id: 't-$i',
          kind: 'tool',
          title: 'edit_file',
          text: '',
          detail: 'edit app/lib/mod_$i.dart',
          status: 'completed',
          changes: [
            FileDiffEntry(
              path: 'app/lib/mod_$i.dart',
              name: 'mod_$i.dart',
              additions: 5,
              deletions: 2,
              diff: '',
            ),
          ],
        ),
    ];
    final threadSnap = ThreadSnapshotData(
      threadId: army.threadId,
      hostId: army.hostId,
      title: army.title,
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: items,
    );

    final prev = RtsBuilder.buildUnifiedWorld(
      snap1,
      loadedSnapshots: {army.key: threadSnap},
      focusedArmyKey: army.key,
    );
    expect(prev.expandedArmyKeys, contains(army.key));

    final inlineUnits = prev.units.where((u) => u.id.startsWith('inl:${army.key}:')).toList();
    expect(inlineUnits, isNotEmpty);
    final target = inlineUnits.first;
    final savedX = target.x + 17.5;
    final savedY = target.y - 12.25;
    target.x = savedX;
    target.y = savedY;
    target.stats.hp = target.stats.maxHp * 0.4;
    target.stats.shield = 5;
    target.lastHitTime = 42.0;
    target.deployProgress = 1.0;

    // Simulate damaged shared gfile and API-spawned structure
    final shared = prev.resources.where((r) => r.id.startsWith('gfile:')).firstOrNull;
    final savedSharedHp = shared != null ? shared.stats.hp * 0.5 : 0.0;
    final savedSharedCargo = shared?.stats.cargo ?? 0.0;
    if (shared != null) {
      shared.stats.hp = savedSharedHp;
      shared.lastHitTime = 40.0;
    }
    prev.addEntity(
      RtsEntity(
        id: 'bld:api:turret:99',
        canonicalKey: 'api:turret:99',
        category: RtsEntityCategory.building,
        faction: RtsFaction.allied,
        buildingKind: RtsBuildingKind.turret,
        label: 'API炮台',
        subtitle: '测试',
        detail: '测试',
        x: 500,
        y: 500,
        radius: 21,
        teamColor: const Color(0xFF4ADE80),
        stats: RtsStats(hp: 100, maxHp: 100),
      ),
    );

    // Background deploy with compactHistorical: true MUST NOT collapse expanded army or heal!
    RtsBuilder.deployConversationOps(
      prev,
      army,
      threadSnap,
      compactHistorical: true,
    );
    final afterDeploy = prev.entityById(target.id)!;
    expect(afterDeploy.stats.hp, closeTo(target.stats.hp, 0.01));
    expect(afterDeploy.lastHitTime, 42.0);
    expect(afterDeploy.deployProgress, 1.0);
    expect(afterDeploy.x, closeTo(savedX, 0.01));
    expect(afterDeploy.y, closeTo(savedY, 0.01));
    if (shared != null) {
      final afterShared = prev.entityById(shared.id)!;
      expect(afterShared.stats.hp, closeTo(savedSharedHp, 0.01));
      expect(afterShared.stats.cargo, closeTo(savedSharedCargo, 0.01));
    }

    // preserveLiveState preserves HP, pose, expandedArmyKeys, and API entity
    final next = RtsBuilder.buildUnifiedWorld(
      snap1,
      loadedSnapshots: {army.key: threadSnap},
    );
    RtsBuilder.preserveLiveState(prev, next);
    expect(next.expandedArmyKeys, contains(army.key));
    expect(next.entityById('bld:api:turret:99'), isNotNull);
    final migrated = next.entityById(target.id)!;
    expect(migrated.stats.hp, closeTo(target.stats.hp, 0.01));
    expect(migrated.x, closeTo(savedX, 0.01));
    expect(migrated.y, closeTo(savedY, 0.01));
    expect(migrated.lastHitTime, 42.0);
  });

  test('inferConversationPhase classifies phases and guards tool headers + enemy causal causes', () {
    final army = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    ).armies.first;

    ThreadSnapshotData snapWith(List<ChatItem> items, {String status = 'active'}) =>
        ThreadSnapshotData(
          threadId: army.threadId,
          hostId: army.hostId,
          title: army.title,
          cwd: '/repos/pay',
          projectId: 'p1',
          status: status,
          more: false,
          before: null,
          items: items,
        );

    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '1', kind: 'tool', title: 'read_file', text: '', detail: 'read a.dart', status: 'completed'),
        ]),
      ).phase,
      RtsTaskPhase.recon,
    );
    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '2', kind: 'tool', title: 'edit_file', text: '', detail: 'edit a.dart', status: 'completed'),
        ]),
      ).phase,
      RtsTaskPhase.editing,
    );
    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '3', kind: 'tool', title: 'command_execution', text: '', detail: 'flutter build apk', status: 'completed'),
        ]),
      ).phase,
      RtsTaskPhase.building,
    );
    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '4', kind: 'tool', title: 'command_execution', text: '', detail: 'flutter test', status: 'completed'),
        ]),
      ).phase,
      RtsTaskPhase.testing,
    );
    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '5', kind: 'tool', title: 'command_execution', text: '', detail: 'git push origin main', status: 'completed'),
        ]),
      ).phase,
      RtsTaskPhase.shipping,
    );
    expect(
      RtsBuilder.inferConversationPhase(
        army,
        snapWith([
          ChatItem(id: '6', kind: 'tool', title: 'command_execution', text: '', detail: 'flutter analyze', status: 'failed'),
        ]),
      ).phase,
      RtsTaskPhase.debugging,
    );

    // Tool-output headers & reasoning MUST NOT become artillery (V3火箭车)!
    final messySnap = snapWith([
      ChatItem(id: 'r1', kind: 'reasoning', title: '思考', text: '分析布局', detail: '分析布局', status: 'completed'),
      ChatItem(id: 'h1', kind: 'tool', title: '[Earlier output truncated]', text: '', detail: '[Earlier output truncated]', status: 'completed'),
      ChatItem(id: 'h2', kind: 'tool', title: 'Showing lines 1-40 of 200', text: '', detail: 'Showing lines 1-40 of 200', status: 'completed'),
      ChatItem(id: 'h3', kind: 'tool', title: 'Changed file lib/a.dart', text: '', detail: 'Changed file lib/a.dart', status: 'completed'),
      ChatItem(id: 'f1', kind: 'tool', title: 'command_execution', text: '', detail: 'flutter analyze lib/battlefield/', status: 'failed'),
    ]);
    final skirmish = RtsBuilder.buildSkirmish(army: army, snapshot: messySnap);
    final bogusArtillery = skirmish.units.where((u) => !u.isEnemy && u.unitKind == RtsUnitKind.artillery);
    expect(bogusArtillery, isEmpty);

    // Real extracted causal enemies carry exact verbatim failure text (no dummy target!)
    final realEnemies = skirmish.units.where((u) => u.isEnemy).toList();
    expect(realEnemies, isNotEmpty);
    for (final e in realEnemies) {
      expect(e.subtitle, contains('flutter analyze'));
      expect(e.detail, contains('flutter analyze'));
      expect(e.sourceQuote, contains('flutter analyze'));
    }
    expect(skirmish.entityById('tgt:firing-range'), isNull);
  });

  test('Shield regen stays blocked during combat until 3.5s after lastHitTime', () {
    final sim = RtsSimulation();
    final world = RtsWorld(
      isSkirmish: false,
      title: 'Shield Test',
      bounds: const Rect.fromLTWH(0, 0, 800, 600),
      terrainSignature: 1,
      biome: BiomeType.oliveBase,
      liveState: RtsLiveState.fighting,
      buildings: [],
      units: [],
      resources: [],
      basePads: const [],
      roads: const [],
      waterBodies: const [],
      ridges: const [],
      orePatches: const [],
      trees: const [],
      powerProduced: 100,
      powerUsed: 50,
      credits: 1000,
    );
    final unit = RtsEntity(
      id: 'u1',
      canonicalKey: 'u1',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.drone,
      label: '无人机',
      subtitle: 'test',
      detail: 'test',
      x: 200,
      y: 200,
      radius: 14,
      teamColor: const Color(0xFF38BDF8),
      stats: RtsStats(hp: 100, maxHp: 100, shield: 10, maxShield: 50),
    );
    unit.lastHitTime = 10.0;
    world.addEntity(unit);
    sim.worldTime = 11.0; // only 1s since hit
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    sim.step(rawDt: 0.05, world: world, settings: settings);
    expect(unit.stats.shield, closeTo(10.0, 0.01));

    sim.worldTime = 14.0; // > 3.5s since hit
    sim.step(rawDt: 0.05, world: world, settings: settings);
    expect(unit.stats.shield, greaterThan(10.0));
  });

  test('RtsBlackboxRecorder extracts real command_execution detail and diff summary', () {
    final rec = RtsBlackboxRecorder(maxMemoryEntries: 20, flushBatchSize: 20);
    rec.handleThreadEventForTest('h1', 't1', {
      'kind': 'item.completed',
      'item': {
        'kind': 'tool',
        'title': 'command_execution',
        'detail': r'$ flutter test test/battlefield_test.dart\nAll tests passed!',
        'status': 'completed',
        'changes': [
          {'path': 'a.dart', 'additions': 12, 'deletions': 3},
          {'path': 'b.dart', 'additions': 4, 'deletions': 1},
        ],
      },
    });
    final entry = rec.recentEntries().first;
    expect(entry.summary, contains('flutter test test/battlefield_test.dart'));
    expect(entry.summary, contains('(+16/-4, 2文件)'));
    rec.dispose();
  });

  test('RtsAiDirector.scheduleLiveEvent actively orchestrates error, turnComplete & unknown tool via Jarvis Gateway', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    final store = RtsPersistence();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);
    final api = RtsCommandApi(
      getWorld: () => world,
      sim: sim,
      persistence: store,
      getSettings: () => settings,
    );

    // Put a damaged allied anchor & an idle harvester
    final anchor = world.entityById('army:${army.key}')!;
    anchor.stats.hp = anchor.stats.maxHp * 0.5;
    world.addEntity(
      RtsEntity(
        id: 'inl:${army.key}:harv1',
        canonicalKey: 'harv1',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.harvester,
        label: '采矿车',
        subtitle: '',
        detail: '',
        x: anchor.x + 40,
        y: anchor.y,
        radius: 14,
        teamColor: const Color(0xFFFBBF24),
        stats: RtsStats(hp: 200, maxHp: 200, speed: 60),
      ),
    );
    world.addEntity(
      RtsEntity(
        id: 'res:test-ore',
        canonicalKey: 'res:test-ore',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.neutral,
        resourceKind: RtsResourceKind.oreIntermediate,
        label: '测试矿脉',
        subtitle: '',
        detail: '',
        x: anchor.x + 120,
        y: anchor.y,
        radius: 18,
        teamColor: const Color(0xFFFBBF24),
        stats: RtsStats(hp: 100, maxHp: 100, cargo: 100, maxCargo: 100),
      ),
    );

    var proxyCalls = 0;
    final gw = Gateway()
      ..provider = 'auto'
      ..base = 'https://jarvis-proxy.local/v1'
      ..proxyBase = 'https://jarvis-proxy.local/v1'
      ..model = 'deepseek-flash'
      ..proxy = (path, body) async {
        proxyCalls++;
        // Deliberately try to slip in a dangerous destroy_structure command — must be blocked!
        return {
          'choices': [
            {
              'message': {
                'content': '[{"cmd":"destroy_structure","entityId":"${anchor.id}"},{"cmd":"arrange_formation","preset":"perimeter"}]',
              },
            },
          ],
        };
      };

    final director = RtsAiDirector()..attachGateway(() => gw);
    expect(director.autoScheduleEnabled, isTrue);

    // 1. Live error auto-repairs damaged unit AND executes safe allowlisted LLM command
    final hpBefore = anchor.stats.hp;
    await director.scheduleLiveEvent(
      kind: BattleEventKind.error,
      armyKey: army.key,
      armyTitle: army.title,
      api: api,
      commandSnippet: 'flutter analyze failed',
      isFailed: true,
    );
    expect(anchor.stats.hp, greaterThan(hpBefore));
    expect(proxyCalls, 1);
    expect(director.autoLocalHits, greaterThanOrEqualTo(1));
    expect(director.autoLlmCalls, 1);
    // destroy_structure was strictly blocked by allowlist!
    expect(api.eventLog.any((e) => e.verb == 'destroy_structure'), isFalse);
    expect(api.eventLog.any((e) => e.verb == 'arrange_formation'), isTrue);

    // 2. Turn complete auto-sends idle harvester back to ore
    await director.scheduleLiveEvent(
      kind: BattleEventKind.turnComplete,
      armyKey: army.key,
      armyTitle: army.title,
      api: api,
    );
    expect(world.entityById('inl:${army.key}:harv1')!.order, RtsOrderKind.harvest);

    // 3. Respects toggle off
    await director.setAutoScheduleEnabled(false);
    final beforeCount = director.totalAutoActions;
    await director.scheduleLiveEvent(
      kind: BattleEventKind.promptAlert,
      armyKey: army.key,
      armyTitle: army.title,
      api: api,
    );
    expect(director.totalAutoActions, beforeCount);

    store.dispose();
  });

  test('Dormant anomaly escorts stand down & NEVER attack completed ceasefire armies', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);

    // Completed ceasefire army placed RIGHT NEXT to an enemy escort!
    final doneAnchor = RtsEntity(
      id: 'army:${armyA.key}',
      canonicalKey: 'legion:${armyA.key}',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.mcv,
      label: '[完工] ${armyA.title}',
      subtitle: '已停火 · 完工',
      detail: '',
      x: 400,
      y: 400,
      radius: 20,
      teamColor: const Color(0xFF94A3B8),
      armyRef: armyA,
      isLiveActive: false,
      isCompleted: true,
      stats: RtsStats(hp: 624, maxHp: 624),
    );
    final dormantEscort = RtsEntity(
      id: 'inl:${armyA.key}:enemy:escort-0',
      canonicalKey: 'inl:${armyA.key}:enemy:escort:${armyA.key}:0',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: RtsUnitKind.infantry,
      label: '异常突击班',
      subtitle: '因果：历史报错',
      detail: '',
      x: 425,
      y: 400,
      radius: 13,
      teamColor: const Color(0xFFEF4444),
      armyRef: armyA,
      order: RtsOrderKind.attack,
      targetEntityId: doneAnchor.id,
      isLiveActive: false,
      isCompleted: true,
      stats: RtsStats(hp: 150, maxHp: 150, attack: 25, range: 160),
    );
    final activeNeighborEscort = RtsEntity(
      id: 'inl:${armyB.key}:enemy:escort-0',
      canonicalKey: 'inl:${armyB.key}:enemy:escort:${armyB.key}:0',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: RtsUnitKind.tank,
      label: '异常磁暴坦克',
      subtitle: '因果：实时报错',
      detail: '',
      x: 430,
      y: 410,
      radius: 17,
      teamColor: const Color(0xFFEF4444),
      armyRef: armyB,
      order: RtsOrderKind.attack,
      isLiveActive: true,
      isCompleted: false,
      stats: RtsStats(hp: 260, maxHp: 260, attack: 26, range: 180),
    );
    world.addEntity(doneAnchor);
    world.addEntity(dormantEscort);
    world.addEntity(activeNeighborEscort);

    expect(RtsSimulation.isEscortEnemy(dormantEscort), isTrue);
    expect(sim.isEntityActing(dormantEscort, world), isFalse);

    // Step combat for 1.5s — completed base MUST take ZERO damage from either escort!
    for (var i = 0; i < 30; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(doneAnchor.stats.hp, 624);
    expect(dormantEscort.targetEntityId, isNull);
    expect(activeNeighborEscort.targetEntityId, isNot(doneAnchor.id));
  });

  test('buildSkirmish spawns zero anomaly escorts when conversation is completed', () {
    final doneArmy = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    ).armies.firstWhere((a) => a.stance != ArmyStance.fighting);
    final snap = ThreadSnapshotData(
      threadId: doneArmy.threadId,
      hostId: doneArmy.hostId,
      title: doneArmy.title,
      cwd: '/repos/pay',
      projectId: 'p1',
      status: 'completed',
      more: false,
      before: null,
      items: [
        ChatItem(
          id: 'err-1',
          kind: 'tool',
          title: 'command_execution',
          text: '',
          detail: 'flutter analyze failed earlier',
          status: 'failed',
        ),
      ],
    );
    final skirmish = RtsBuilder.buildSkirmish(army: doneArmy, snapshot: snap);
    final escorts = skirmish.units.where((u) => u.id.startsWith('enemy:escort-')).toList();
    expect(escorts, isEmpty);
  });

  test('Moving an idle command vehicle rallies all attached allied squadmates in non-overlapping rings', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);

    final mcv = world.entityById('army:${army.key}')!;
    mcv.isLiveActive = false;
    mcv.isCompleted = true;

    final members = <RtsEntity>[];
    for (var i = 0; i < 8; i++) {
      final m = RtsEntity(
        id: 'inl:${army.key}:op-$i',
        canonicalKey: 'inl:${army.key}:op-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.infantry,
        label: '小队员$i',
        subtitle: '',
        detail: '',
        x: mcv.x + i * 18,
        y: mcv.y,
        radius: 12,
        teamColor: const Color(0xFF4ADE80),
        armyRef: army,
        isLiveActive: false,
        isCompleted: true,
        stats: RtsStats(hp: 100, maxHp: 100, speed: 90),
      );
      members.add(m);
      world.addEntity(m);
    }

    // Add an enemy escort that MUST NOT follow the command vehicle!
    final enemy = RtsEntity(
      id: 'inl:${army.key}:enemy:escort-0',
      canonicalKey: 'inl:${army.key}:enemy:escort:${army.key}:0',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: RtsUnitKind.drone,
      label: '敌方护卫',
      subtitle: '',
      detail: '',
      x: mcv.x + 200,
      y: mcv.y,
      radius: 12,
      teamColor: const Color(0xFFEF4444),
      armyRef: army,
      isLiveActive: false,
      isCompleted: true,
      stats: RtsStats(hp: 100, maxHp: 100, speed: 80),
    );
    world.addEntity(enemy);

    const destX = 900.0;
    const destY = 700.0;
    sim.issueMoveOrder(mcv, destX, destY, world.bounds, world: world);

    // Every allied member gets a unique concentric goal slot around (destX, destY)
    expect(mcv.order, RtsOrderKind.move);
    expect(enemy.order, isNot(RtsOrderKind.move));
    for (var i = 0; i < members.length; i++) {
      final a = members[i];
      expect(a.order, RtsOrderKind.move);
      expect(a.isPlayerOrdered, isTrue);
      expect(sim.isEntityActing(a, world), isTrue);
      final distToMcvGoal = (Offset(a.goalX!, a.goalY!) - const Offset(destX, destY)).distance;
      expect(distToMcvGoal, greaterThanOrEqualTo(50.0));
      for (var j = i + 1; j < members.length; j++) {
        final b = members[j];
        final sep = (Offset(a.goalX!, a.goalY!) - Offset(b.goalX!, b.goalY!)).distance;
        expect(sep, greaterThanOrEqualTo(28.0));
      }
    }

    // Step simulation briefly and confirm idle squadmates actually march toward the destination
    final startDist = (members.first.position - const Offset(destX, destY)).distance;
    for (var i = 0; i < 15; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    final endDist = (members.first.position - const Offset(destX, destY)).distance;
    expect(endDist, lessThan(startDist));
  });

  test('RtsViewportStreamer prioritizes focused/selected & nearest visible armies over distant ones', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final streamer = RtsViewportStreamer();

    // Place 3 clear test anchors along X: far-right selected, center visible, outer prefetch
    final armies = snap.armies;
    expect(armies.length, greaterThanOrEqualTo(3));
    final aCenter = armies[0];
    final aRing = armies[1];
    final aSelected = armies[2];

    world.entityById('army:${aCenter.key}')!
      ..x = 1000
      ..y = 1000;
    world.entityById('army:${aRing.key}')!
      ..x = 1450
      ..y = 1000;
    world.entityById('army:${aSelected.key}')!
      ..x = 2400
      ..y = 1000;
    world.rebuildSpatial();

    const visibleRect = Rect.fromLTWH(800, 800, 400, 400);
    final prefetchRect = RtsViewportStreamer.computePrefetchRect(visibleRect, 1.0);
    final ordered = streamer.collectPriorityArmies(
      world: world,
      visibleRect: visibleRect,
      prefetchRect: prefetchRect,
      selectedArmyKey: aSelected.key,
    );

    expect(ordered.first.key, aSelected.key,
        reason: 'selected army must always hydrate first');
    expect(ordered.indexWhere((a) => a.key == aCenter.key),
        lessThan(ordered.indexWhere((a) => a.key == aRing.key)),
        reason: 'in-viewport center army must precede outer prefetch-ring army');

    // Keep-warm LRU tracks recently seen armies
    streamer.touchWarm(aCenter.key);
    expect(streamer.isWarm(aCenter.key), isTrue);
    expect(streamer.isWarm('nonexistent'), isFalse);
    streamer.clear();
    expect(streamer.isWarm(aCenter.key), isFalse);
  });

  test('Smooth overscan edge fade & zoom-LOD crossfade transition monotonically with zero hard cliffs', () {
    const screen = Rect.fromLTWH(100, 100, 400, 400);
    final cull = RtsViewportStreamer.computeCullingRects(screen, 1.0);

    // Inner rect is strictly opaque (1.0); outer band fades smoothly; outside is 0.0
    expect(RtsViewportStreamer.computeEdgeFadeAlpha(300, 300, cull.inner, cull.outer), 1.0);
    expect(RtsViewportStreamer.computeEdgeFadeAlpha(cull.inner.left, 300, cull.inner, cull.outer), 1.0);
    final midX = (cull.inner.left + cull.outer.left) * 0.5;
    final midAlpha = RtsViewportStreamer.computeEdgeFadeAlpha(midX, 300, cull.inner, cull.outer);
    expect(midAlpha, greaterThan(0.1));
    expect(midAlpha, lessThan(0.9));
    expect(RtsViewportStreamer.computeEdgeFadeAlpha(cull.outer.left - 10, 300, cull.inner, cull.outer), 0.0);

    // Zoom-LOD blend curves transition continuously instead of jumping 0->1
    var prevSprite = RtsViewportStreamer.spriteLodAlpha(0.10);
    expect(prevSprite, 0.0);
    for (final z in [0.18, 0.20, 0.22, 0.24, 0.26, 0.28, 0.35]) {
      final cur = RtsViewportStreamer.spriteLodAlpha(z);
      expect(cur, greaterThanOrEqualTo(prevSprite));
      prevSprite = cur;
    }
    expect(prevSprite, 1.0);
    final crossAtOldCliff = RtsViewportStreamer.spriteLodAlpha(0.22);
    expect(crossAtOldCliff, greaterThan(0.1));
    expect(crossAtOldCliff, lessThan(0.9));

    final detailMid = RtsViewportStreamer.detailLodAlpha(0.41);
    expect(detailMid, greaterThan(0.1));
    expect(detailMid, lessThan(0.9));
    final lblMid = RtsViewportStreamer.secondaryLabelAlpha(1.02);
    expect(lblMid, greaterThan(0.1));
    expect(lblMid, lessThan(0.9));
  });

  test('Newly deployed inline squad fades in smoothly and preserves deployProgress across refreshes', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);

    final threadSnap = ThreadSnapshotData(
      threadId: army.threadId,
      hostId: army.hostId,
      title: army.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'completed',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 's-1',
          kind: 'tool',
          title: 'command_execution',
          text: 'test',
          detail: r'$ flutter test',
          status: 'completed',
        ),
      ],
    );

    RtsBuilder.deployConversationOps(world, army, threadSnap);
    final prefix = 'inl:${army.key}:';
    final squadUnit = world.units.firstWhere((u) => u.id.startsWith(prefix));
    expect(squadUnit.deployProgress, lessThan(0.2),
        reason: 'newly streamed squad unit must fade in smoothly rather than pop in');

    // Step ~0.35s — even outside active fighting, deployProgress completes cleanly!
    for (var i = 0; i < 8; i++) {
      sim.step(
        rawDt: 0.05,
        world: world,
        settings: settings,
        activeViewRect: const Rect.fromLTWH(0, 0, 10, 10),
      );
    }
    expect(squadUnit.deployProgress, 1.0);

    // Re-hydrating the same conversation must NOT reset deployProgress (zero flicker!)
    RtsBuilder.deployConversationOps(world, army, threadSnap);
    final refreshedUnit = world.units.firstWhere((u) => u.id == squadUnit.id);
    expect(refreshedUnit.deployProgress, 1.0);
  });

  test('Combined-arms mobilization activates entire squad in live combat & stays calm in ceasefire', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final fightingArmy = snap.armies.firstWhere((a) => a.stance == ArmyStance.fighting);
    final calmArmy = snap.armies.firstWhere((a) => a.stance != ArmyStance.fighting);

    final sharedItems = const [
      ChatItem(
        id: 'ca-1',
        kind: 'reasoning',
        title: 'reasoning',
        text: 'analyzing combat mapping',
        status: 'completed',
      ),
      ChatItem(
        id: 'ca-2',
        kind: 'tool',
        title: 'edit_file',
        text: 'patch',
        status: 'completed',
        changes: [
          FileDiffEntry(
            path: 'app/lib/battlefield/rts_simulation.dart',
            name: 'rts_simulation.dart',
            additions: 18,
            deletions: 2,
            diff: '',
          ),
        ],
      ),
      ChatItem(
        id: 'ca-3',
        kind: 'tool',
        title: 'command_execution',
        text: 'build',
        detail: r'scripts/build_apk.ps1',
        status: 'completed',
      ),
      ChatItem(
        id: 'ca-4',
        kind: 'tool',
        title: 'command_execution',
        text: 'fail',
        detail: r'flutter test',
        status: 'failed',
      ),
    ];

    final liveSkirmish = RtsBuilder.buildSkirmish(
      army: fightingArmy,
      snapshot: ThreadSnapshotData(
        threadId: fightingArmy.threadId,
        hostId: fightingArmy.hostId,
        title: fightingArmy.title,
        cwd: '/repos/capable',
        projectId: 'p1',
        status: 'active',
        more: false,
        before: null,
        items: sharedItems,
      ),
    );
    final liveAllies = liveSkirmish.units.where((u) => !u.isEnemy).toList();
    expect(liveAllies.length, greaterThanOrEqualTo(3));
    for (final u in liveAllies) {
      expect(u.isLiveActive, isTrue,
          reason: 'all combined-arms squadmates must mobilize during live combat (${u.label})');
      expect(u.isCompleted, isFalse);
      expect(u.order, isNot(RtsOrderKind.idle));
    }
    final reconUnit = liveAllies.firstWhere((u) => u.unitKind == RtsUnitKind.drone);
    expect(reconUnit.stats.attack, greaterThan(0),
        reason: 'recon drones deal light EMP harass damage in live battles');

    final calmSkirmish = RtsBuilder.buildSkirmish(
      army: calmArmy,
      snapshot: ThreadSnapshotData(
        threadId: calmArmy.threadId,
        hostId: calmArmy.hostId,
        title: calmArmy.title,
        cwd: '/repos/capable',
        projectId: 'p1',
        status: 'completed',
        more: false,
        before: null,
        items: sharedItems,
      ),
    );
    final calmAllies = calmSkirmish.units.where((u) => !u.isEnemy).toList();
    for (final u in calmAllies) {
      expect(u.isLiveActive, isFalse);
      expect(u.isCompleted, isTrue);
      expect(u.order, RtsOrderKind.idle);
    }
    expect(calmSkirmish.units.where((u) => u.isEnemy), isEmpty);

    // Unified mega-map fighting MCV defaults to active guard stance
    final unified = RtsBuilder.buildUnifiedWorld(snap);
    final liveMcv = unified.entityById('army:${fightingArmy.key}')!;
    expect(liveMcv.order, RtsOrderKind.guard);
  });

  test('Guard returns fire vs live enemy (ignoring dormant escorts), engineer heals injured MCV & drone deals EMP', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final fightingArmy = snap.armies.firstWhere((a) => a.stance == ArmyStance.fighting);
    final world = RtsBuilder.buildUnifiedWorld(snap);
    final sim = RtsSimulation();
    const settings = BattlefieldSettings(quality: BattleQuality.balanced);

    // 1. Guarding allied MCV returns fire at active enemy, but spares dormant escort
    final mcv = RtsEntity(
      id: 'army:test-guard-mcv',
      canonicalKey: 'legion:test-guard-mcv',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.mcv,
      label: '护卫测试主车',
      subtitle: 'guard',
      x: 4000,
      y: 4000,
      radius: 16,
      teamColor: const Color(0xFF34D399),
      order: RtsOrderKind.guard,
      defaultOrder: RtsOrderKind.guard,
      patrolCenterX: 4000,
      patrolCenterY: 4000,
      isLiveActive: true,
      armyRef: fightingArmy,
      stats: RtsStats(hp: 102, maxHp: 592, armor: 20, attack: 38, range: 180, speed: 54, fireRate: 0.6),
    );
    final dormantEscort = RtsEntity(
      id: 'inl:calm:enemy:escort-0',
      canonicalKey: 'inl:calm:enemy:escort-0',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: RtsUnitKind.infantry,
      label: '停火警戒兵',
      subtitle: 'dormant',
      x: 4070,
      y: 4000,
      radius: 13,
      teamColor: const Color(0xFFEF4444),
      isLiveActive: false,
      isCompleted: true,
      stats: RtsStats(hp: 120, maxHp: 120, speed: 0),
    );
    world.addEntity(mcv);
    world.addEntity(dormantEscort);
    for (var i = 0; i < 20; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(dormantEscort.stats.hp, 120,
        reason: 'guarding unit must NOT break ceasefire by shooting dormant escort');

    // Add live enemy escort within range -> MCV fires back AND recon drone deals EMP harass
    final liveEnemy = RtsEntity(
      id: 'inl:${fightingArmy.key}:enemy:escort-0',
      canonicalKey: 'inl:${fightingArmy.key}:enemy:escort-0',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: RtsUnitKind.infantry,
      label: '异常突击班',
      subtitle: 'live',
      x: 4100,
      y: 4020,
      radius: 13,
      teamColor: const Color(0xFFEF4444),
      isLiveActive: true,
      armyRef: fightingArmy,
      stats: RtsStats(hp: 180, maxHp: 180, speed: 0),
    );
    final engineer = RtsEntity(
      id: 'unit:test-combat-medic',
      canonicalKey: 'unit:test-combat-medic',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.engineer,
      label: '战地抢修工程师',
      subtitle: 'repair',
      x: 4018,
      y: 4010,
      radius: 12,
      teamColor: const Color(0xFF38BDF8),
      order: RtsOrderKind.repair,
      defaultOrder: RtsOrderKind.repair,
      isLiveActive: true,
      armyRef: fightingArmy,
      stats: RtsStats(hp: 150, maxHp: 150, speed: 64, fireRate: 0.8),
    );
    final drone = RtsEntity(
      id: 'unit:test-emp-drone',
      canonicalKey: 'unit:test-emp-drone',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.drone,
      label: 'EMP侦察机',
      subtitle: 'recon',
      x: 4120,
      y: 3980,
      radius: 12,
      teamColor: const Color(0xFF22D3EE),
      order: RtsOrderKind.recon,
      defaultOrder: RtsOrderKind.recon,
      isLiveActive: true,
      armyRef: fightingArmy,
      stats: RtsStats(hp: 140, maxHp: 140, attack: 12, speed: 112, fireRate: 0.8),
    );
    world.addEntity(liveEnemy);
    world.addEntity(engineer);
    world.addEntity(drone);

    for (var i = 0; i < 45; i++) {
      sim.step(rawDt: 0.05, world: world, settings: settings);
    }
    expect(liveEnemy.stats.hp, lessThan(180),
        reason: 'guarding MCV & EMP drone must damage live hostile escort');
    expect(mcv.stats.hp, greaterThan(102),
        reason: 'combat engineer must weld and heal critically injured allied MCV');
  });

  testWidgets('RtsModeStrip hotspot switcher displays active count and cycles prev/next', (tester) async {
    var nextTaps = 0;
    var prevTaps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RtsModeStrip(
            unifiedMode: true,
            isSkirmish: false,
            layoutMode: BattleLayoutMode.project,
            sessionMode: RtsSessionMode.live,
            onSelectLayout: (_) {},
            onSelectSessionMode: (_) {},
            onReturnTheater: () {},
            onOpenDetails: () {},
            onToggleCommandHint: () {},
            commandMode: false,
            activeBattleCount: 3,
            activeBattleIndex: 1,
            onJumpNextBattle: () => nextTaps++,
            onJumpPrevBattle: () => prevTaps++,
          ),
        ),
      ),
    );

    expect(find.text('激战 2/3'), findsOneWidget);
    await tester.tap(find.text('激战 2/3'));
    await tester.pump();
    expect(nextTaps, 1);

    await tester.tap(find.byIcon(Icons.chevron_left_rounded));
    await tester.pump();
    expect(prevTaps, 1);

    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pump();
    expect(nextTaps, 2);
  });

  test('Deliverable APK artifacts land permanently as upgradeable monument buildings beside base', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    expect(snap.armies.length, greaterThanOrEqualTo(2));
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];
    final world = RtsBuilder.buildUnifiedWorld(snap);

    final apkSnap = ThreadSnapshotData(
      threadId: armyA.threadId,
      hostId: armyA.hostId,
      title: armyA.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'completed',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'apk-1',
          kind: 'tool',
          title: 'command_execution',
          text: 'built vibe-hub-release.apk',
          detail: r'Built app/build/outputs/flutter-apk/vibe-hub-release.apk',
          status: 'completed',
        ),
      ],
    );

    RtsBuilder.deployConversationOps(world, armyA, apkSnap);
    final monuments = world.buildings
        .where((b) => b.buildingKind == RtsBuildingKind.monument)
        .toList();
    expect(monuments.length, 1);
    final mon = monuments.single;
    expect(mon.isCompleted, isTrue);
    expect(mon.isFinal, isTrue);
    expect(mon.stackCount, 1);
    expect(mon.deployProgress, lessThan(0.2));
    expect(mon.armyRef?.key, armyA.key);
    expect(mon.subtitle, contains('归属：'));
    expect(mon.detail, contains(armyA.key));
    final originalPos = mon.position;

    // A second conversation in the SAME project producing the same APK upgrades
    // the monument (stackCount 2) WITHOUT duplicating or moving it, and keeps
    // BOTH owning conversations listed!
    if (armyB.townId == armyA.townId) {
      RtsBuilder.deployConversationOps(world, armyB, apkSnap);
      final after = world.buildings
          .where((b) => b.buildingKind == RtsBuildingKind.monument)
          .toList();
      expect(after.length, 1);
      expect(after.single.stackCount, 2);
      expect(after.single.position, originalPos);
      expect(after.single.subtitle, contains('归属 2 对话'));
      expect(after.single.detail, contains(armyA.key));
      expect(after.single.detail, contains(armyB.key));
      expect(after.single.armyRef, isNotNull);
    }

    // Rebuilding unified world + preserveLiveState keeps the monument forever!
    final rebuilt = RtsBuilder.buildUnifiedWorld(snap);
    RtsBuilder.preserveLiveState(world, rebuilt);
    expect(
      rebuilt.buildings.any((b) => b.id == mon.id),
      isTrue,
      reason: 'deliverable monuments must persist permanently across world rebuilds',
    );
  });

  test('RtsPersistence saves and restores live enemy escort positions and HP across exit/re-enter', () async {
    SharedPreferences.setMockInitialValues({});
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final fightingArmy = snap.armies.firstWhere((a) => a.stance == ArmyStance.fighting);
    final errSnap = ThreadSnapshotData(
      threadId: fightingArmy.threadId,
      hostId: fightingArmy.hostId,
      title: fightingArmy.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'pe-1',
          kind: 'tool',
          title: 'command_execution',
          text: 'fail',
          detail: 'flutter test',
          status: 'failed',
        ),
      ],
    );

    final world1 = RtsBuilder.buildUnifiedWorld(snap);
    RtsBuilder.deployConversationOps(world1, fightingArmy, errSnap);
    final enemy1 = world1.units.firstWhere((u) => u.isEnemy);
    // Simulate enemy moving up-left during combat & taking damage
    enemy1.x = 123.4;
    enemy1.y = 234.5;
    enemy1.heading = -2.1;
    enemy1.stats.hp = 66.0;

    final store1 = RtsPersistence();
    await store1.saveWorld(world1, 'theater');

    // Re-enter from scratch in a brand-new world & persistence instance
    final store2 = RtsPersistence();
    await store2.loadScope('theater');
    final world2 = RtsBuilder.buildUnifiedWorld(snap);
    RtsBuilder.deployConversationOps(world2, fightingArmy, errSnap);
    final restored = store2.applyToArmyEntities(world2, 'theater', fightingArmy.key);
    expect(restored, greaterThanOrEqualTo(1));

    final enemy2 = world2.entityById(enemy1.id)!;
    expect(enemy2.x, closeTo(123.4, 0.2));
    expect(enemy2.y, closeTo(234.5, 0.2));
    expect(enemy2.heading, closeTo(-2.1, 0.01));
    expect(enemy2.stats.hp, closeTo(66.0, 0.2));

    store1.dispose();
    store2.dispose();
  });

  test('RtsStats formats ranks > 3 as compact N⭐ badge and levels up past rank 3', () {
    expect(RtsStats.formatRankStars(0), '');
    expect(RtsStats.formatRankStars(1), '★');
    expect(RtsStats.formatRankStars(3), '★★★');
    expect(RtsStats.formatRankStars(4), '4⭐');
    expect(RtsStats.formatRankStars(5), '5⭐');

    final stats = RtsStats(hp: 200, maxHp: 200);
    stats.gainXp(450);
    expect(stats.rank, 5);
    expect(stats.rankStars, '5⭐');
    stats.gainXp(250);
    expect(stats.rank, 6);
    expect(stats.rankStars, '6⭐');
  });

  testWidgets('Full entity name (never truncated ActiveAudioApp...) renders in Super Detail Sheet', (tester) async {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final threadSnap = ThreadSnapshotData(
      threadId: army.threadId,
      hostId: army.hostId,
      title: army.title,
      cwd: '/repos/capable',
      projectId: 'p1',
      status: 'active',
      more: false,
      before: null,
      items: const [
        ChatItem(
          id: 'edit-long-cs',
          kind: 'tool',
          title: 'edit_file',
          text: 'edit',
          detail: 'Updated ActiveAudioAppsProvider.cs',
          status: 'completed',
          changes: [
            FileDiffEntry(
              path: 'src/Context/ActiveAudioAppsProvider.cs',
              name: 'ActiveAudioAppsProvider.cs',
              additions: 45,
              deletions: 37,
              diff: '',
            ),
          ],
        ),
      ],
    );
    final world = RtsBuilder.buildUnifiedWorld(snap);
    RtsBuilder.deployConversationOps(world, army, threadSnap);
    final gfile = world.resources.firstWhere(
      (r) => r.id == 'gfile:context/activeaudioappsprovider.cs',
    );
    expect(gfile.displayFullName, 'ActiveAudioAppsProvider.cs');
    expect(gfile.resolvedFilePath, 'src/Context/ActiveAudioAppsProvider.cs');
    expect(gfile.sourceId, 'edit-long-cs');

    var openedFile = false;
    var jumpedToMsg = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showRtsEntitySuperDetailSheet(
                ctx,
                entity: gfile,
                world: world,
                onOpenFile: () => openedFile = true,
                onJumpToChatItem: () => jumpedToMsg = true,
              ),
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();

    expect(find.text('ActiveAudioAppsProvider.cs'), findsOneWidget);
    expect(find.textContaining('ActiveAudioApp...'), findsNothing);
    expect(find.text('打开文件'), findsOneWidget);
    expect(find.text('定位对话消息'), findsOneWidget);
    await tester.tap(find.text('打开文件'));
    await tester.pumpAndSettle();
    expect(openedFile, isTrue);

    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('定位对话消息'));
    await tester.pumpAndSettle();
    expect(jumpedToMsg, isTrue);
  });

  test('Phase 1 RtsEnemyExtractor maps plan checklists & concrete failures and auto-resolves them', () {
    final items = <ChatItem>[
      const ChatItem(
        id: 'plan-1',
        kind: 'plan',
        title: '实施计划',
        text: '- [ ] 修复支付回调超时\n- [ ] 补齐单元测试覆盖',
        status: 'completed',
      ),
      const ChatItem(
        id: 'err-analyze',
        kind: 'tool',
        title: 'command_execution',
        text: 'analyze failed',
        detail: r'$ flutter analyze lib/pay.dart' '\n'
            'error • Undefined name foo • lib/pay.dart:42:7',
        status: 'failed',
      ),
      const ChatItem(
        id: 'err-test',
        kind: 'tool',
        title: 'command_execution',
        text: 'test failed',
        detail: r'$ flutter test test/pay_test.dart' '\n'
            '[E] test/pay_test.dart: Expected 200 but got 500',
        status: 'failed',
      ),
    ];

    final extracted1 = RtsEnemyExtractor.extractLocalEnemies(items);
    expect(extracted1.activeEnemies.length, 4);
    expect(
      extracted1.activeEnemies.any((e) => e.sourceType == 'plan' && e.isBunker),
      isTrue,
    );
    expect(
      extracted1.activeEnemies.any((e) => e.sourceType == 'compile_error'),
      isTrue,
    );
    expect(
      extracted1.activeEnemies.any((e) => e.sourceType == 'test_fail'),
      isTrue,
    );

    // Skirmish must spawn real enemies & NOT fall back to dummy target!
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final skirmish = RtsBuilder.buildSkirmish(
      army: army,
      snapshot: ThreadSnapshotData(
        threadId: army.threadId,
        hostId: army.hostId,
        title: army.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'active',
        more: false,
        before: null,
        items: items,
      ),
    );
    expect(
      skirmish.resources.any((r) => r.label == '实弹演习靶堡'),
      isFalse,
      reason: 'dummy target must not spawn when real enemies exist',
    );
    expect(
      skirmish.resources.any((r) => r.enemySourceType == 'plan'),
      isTrue,
    );
    expect(
      skirmish.units.any((u) => u.isEnemy && u.sourceQuote != null),
      isTrue,
    );

    // Subsequent [x] plan check + passing analyze/test MUST resolve matching enemies!
    final resolvedItems = <ChatItem>[
      ...items,
      const ChatItem(
        id: 'plan-2',
        kind: 'plan',
        title: '实施计划',
        text: '- [x] 修复支付回调超时\n- [ ] 补齐单元测试覆盖',
        status: 'completed',
      ),
      const ChatItem(
        id: 'ok-analyze',
        kind: 'tool',
        title: 'command_execution',
        text: 'ok',
        detail: r'$ flutter analyze lib/pay.dart' '\nNo issues found!',
        status: 'completed',
      ),
      const ChatItem(
        id: 'ok-test',
        kind: 'tool',
        title: 'command_execution',
        text: 'ok',
        detail: r'$ flutter test test/pay_test.dart' '\nAll tests passed!',
        status: 'completed',
      ),
    ];
    final extracted2 = RtsEnemyExtractor.extractLocalEnemies(resolvedItems);
    expect(extracted2.activeEnemies.length, 1);
    expect(extracted2.activeEnemies.first.fullName, contains('补齐单元测试覆盖'));
  });

  test('Phase 2 RtsAiDirector mines reasoning blockers with strict verbatim sourceQuote verification & cache', () async {
    SharedPreferences.setMockInitialValues({});
    var llmCalls = 0;
    final director = RtsAiDirector();
    director.testLlmOverride = (system, user, maxTokens) async {
      llmCalls++;
      // Return 1 REAL verbatim-quoted blocker + 1 HALLUCINATED enemy whose quote is NOT in user digest
      return '''
[
  {
    "label": "死锁风险",
    "fullName": "共享音频锁竞争导致卡顿",
    "kind": "tank",
    "sourceQuote": "AudioSession mutex contention on resume",
    "resolutionKey": "audio-mutex"
  },
  {
    "label": "幻觉敌人",
    "fullName": "不存在的数据库崩溃",
    "kind": "bunker",
    "sourceQuote": "database exploded on shard 99",
    "resolutionKey": "fake-db"
  }
]
''';
    };

    const items = <ChatItem>[
      ChatItem(
        id: 'rsn-1',
        kind: 'reasoning',
        title: '思考',
        text: 'Investigating AudioSession mutex contention on resume after switching Bluetooth devices.',
        status: 'completed',
      ),
    ];

    final verified1 = await director.extractVerifiedEnemiesForItems(
      armyKey: 'h1::t3:cmd-1',
      armyTitle: '音频排查',
      items: items,
    );
    expect(llmCalls, 1);
    expect(verified1.length, 1, reason: 'hallucinated enemy must be strictly discarded');
    expect(verified1.first.fullName, '共享音频锁竞争导致卡顿');
    expect(verified1.first.sourceQuote, 'AudioSession mutex contention on resume');

    // Second call hits permanent itemId cache -> ZERO extra LLM calls!
    final verified2 = await director.extractVerifiedEnemiesForItems(
      armyKey: 'h1::t3:cmd-1',
      armyTitle: '音频排查',
      items: items,
      ignoreCooldown: true,
    );
    expect(llmCalls, 1);
    expect(verified2, isEmpty);
    expect(director.getCachedVerifiedEnemiesForItems(items).length, 1);

    // Passing cached verified AI enemies into buildSkirmish spawns real enemy unit with quote!
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final army = snap.armies.first;
    final skirmish = RtsBuilder.buildSkirmish(
      army: army,
      snapshot: ThreadSnapshotData(
        threadId: army.threadId,
        hostId: army.hostId,
        title: army.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'active',
        more: false,
        before: null,
        items: items,
      ),
      verifiedAiEnemies: director.getCachedVerifiedEnemiesForItems(items),
    );
    final llmEnemy = skirmish.units.firstWhere(
      (u) => u.isEnemy && u.enemySourceType == 'llm_verified',
    );
    expect(llmEnemy.displayFullName, '共享音频锁竞争导致卡顿');
    expect(llmEnemy.sourceQuote, 'AudioSession mutex contention on resume');
  });

  test('BattlefieldCamera inertial flick accelerates on hard swipe, glides, decelerates smoothly, and clamps at bounds', () {
    final cam = BattlefieldCamera()
      ..x = 1000
      ..y = 800
      ..zoom = 1.0;
    const bounds = Rect.fromLTWH(0, 0, 2000, 1600);

    // Gentle jitter does NOT trigger coasting
    cam.startFling(const Offset(30, 0));
    expect(cam.isFlinging, isFalse);

    // Fast left flick glides camera rapidly right (+X) and decays monotonically
    cam.startFling(const Offset(-2400, 0));
    expect(cam.isFlinging, isTrue);
    final v0 = cam.velocity.dx;
    expect(v0, greaterThan(2400), reason: 'hard flick receives brisk acceleration boost');

    cam.step(0.016, clampBounds: bounds);
    final x1 = cam.x;
    final v1 = cam.velocity.dx;
    expect(x1, greaterThan(1000));
    expect(v1, lessThan(v0));
    expect(v1, greaterThan(0));

    // Simulate until inertia glides smoothly to a dead stop (within bounds!)
    for (var i = 0; i < 180 && cam.isFlinging; i++) {
      cam.step(0.016, clampBounds: bounds);
    }
    expect(cam.isFlinging, isFalse);
    expect(cam.x, greaterThan(x1));
    expect(cam.x, lessThanOrEqualTo(bounds.right + 220));

    // Touching down (stopInertia) immediately halts a flying camera
    cam.startFling(const Offset(-1800, 900));
    expect(cam.isFlinging, isTrue);
    cam.stopInertia();
    expect(cam.isFlinging, isFalse);
    expect(cam.velocity, Offset.zero);
  });

  test('RtsPainter highlights the entire owning squad when ANY unit/entity in that squad is selected', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];

    RtsEntity makeEntity(
      String id, {
      RtsEntityCategory category = RtsEntityCategory.unit,
      RtsFaction faction = RtsFaction.allied,
      RtsUnitKind? unitKind = RtsUnitKind.infantry,
      RtsBuildingKind? buildingKind,
      BattleArmy? armyRef,
      String detail = '',
    }) {
      return RtsEntity(
        id: id,
        canonicalKey: id,
        category: category,
        faction: faction,
        unitKind: unitKind,
        buildingKind: buildingKind,
        label: id,
        subtitle: '',
        detail: detail,
        x: 0,
        y: 0,
        radius: 14,
        teamColor: const Color(0xFF4ADE80),
        armyRef: armyRef,
        stats: RtsStats(hp: 100, maxHp: 100),
      );
    }

    final mcvA = makeEntity('army:${armyA.key}', unitKind: RtsUnitKind.mcv, armyRef: armyA);
    final opA = makeEntity('inl:${armyA.key}:op:edit', unitKind: RtsUnitKind.tank, armyRef: armyA);
    final opANoRef = makeEntity('inl:${armyA.key}:op:read', unitKind: RtsUnitKind.drone);
    final enemyA = makeEntity('inl:${armyA.key}:enemy:bug-1', faction: RtsFaction.enemy, armyRef: armyA);
    final monA = makeEntity('mon:${armyA.key}:apk', category: RtsEntityCategory.building, buildingKind: RtsBuildingKind.monument, armyRef: armyA);
    final sharedAB = makeEntity(
      'gfile:lib/main.dart',
      category: RtsEntityCategory.resource,
      detail: '跨对话全局共享文件节点：\n• ${armyA.title} (${armyA.key})',
    );
    final mcvB = makeEntity('army:${armyB.key}', unitKind: RtsUnitKind.mcv, armyRef: armyB);
    final opB = makeEntity('inl:${armyB.key}:op:edit', unitKind: RtsUnitKind.tank, armyRef: armyB);
    final hostHq = makeEntity('hq:host1', category: RtsEntityCategory.building, buildingKind: RtsBuildingKind.hqYard);

    // Selecting the MCV highlights every element in squad A (and shared file), excludes squad B & host HQ
    expect(RtsPainter.squadKeyForEntity(mcvA), armyA.key);
    expect(RtsPainter.isEntityInSelectedSquad(mcvA, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(opA, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(opANoRef, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(enemyA, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(monA, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(sharedAB, mcvA), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(mcvB, mcvA), isFalse);
    expect(RtsPainter.isEntityInSelectedSquad(opB, mcvA), isFalse);
    expect(RtsPainter.isEntityInSelectedSquad(hostHq, mcvA), isFalse);

    // Selecting ANY unit (even an inline op unit WITHOUT armyRef, containing colons in army key)
    // highlights the exact same squad A!
    expect(RtsPainter.squadKeyForEntity(opANoRef), armyA.key);
    expect(RtsPainter.isEntityInSelectedSquad(mcvA, opANoRef), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(opA, opANoRef), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(enemyA, opANoRef), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(monA, opANoRef), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(sharedAB, opANoRef), isTrue);
    expect(RtsPainter.isEntityInSelectedSquad(mcvB, opANoRef), isFalse);

    // Selecting a host HQ does NOT trigger squad spotlight
    expect(RtsPainter.squadKeyForEntity(hostHq), isNull);
    expect(RtsPainter.isEntityInSelectedSquad(mcvA, hostHq), isFalse);
  });

  test('RtsPainter multi-select box highlights ALL touched squads across teams', () {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];

    RtsEntity mk(String id, {BattleArmy? armyRef, String detail = ''}) => RtsEntity(
          id: id,
          canonicalKey: id,
          category: RtsEntityCategory.unit,
          faction: RtsFaction.allied,
          unitKind: RtsUnitKind.tank,
          label: id,
          subtitle: '',
          detail: detail,
          x: 0,
          y: 0,
          radius: 14,
          teamColor: const Color(0xFF4ADE80),
          armyRef: armyRef,
          stats: RtsStats(hp: 100, maxHp: 100),
        );

    final opA = mk('inl:${armyA.key}:op:a', armyRef: armyA);
    final mcvA = mk('army:${armyA.key}', armyRef: armyA);
    final opB = mk('inl:${armyB.key}:op:b', armyRef: armyB);
    final mcvB = mk('army:${armyB.key}', armyRef: armyB);
    final unrelated = mk('hq:other');
    final world = RtsWorld(
      isSkirmish: false,
      title: 'test',
      bounds: const Rect.fromLTWH(0, 0, 1000, 1000),
      terrainSignature: 1,
      biome: BiomeType.values.first,
      liveState: RtsLiveState.fighting,
      buildings: const [],
      units: [opA, mcvA, opB, mcvB, unrelated],
      resources: const [],
      basePads: const [],
      roads: const [],
      waterBodies: const [],
      ridges: const [],
      orePatches: const [],
      trees: const [],
      powerProduced: 0,
      powerUsed: 0,
      credits: 0,
    );

    final multi = {opA.id, opB.id};
    final squadKeys = RtsPainter.squadKeysForSelection(world, opA.id, multi);
    expect(squadKeys, containsAll([armyA.key, armyB.key]));
    expect(
      RtsPainter.isEntityInAnySquad(mcvA, squadKeys, selectedEntityId: opA.id, multiSelectedIds: multi),
      isTrue,
    );
    expect(
      RtsPainter.isEntityInAnySquad(mcvB, squadKeys, selectedEntityId: opA.id, multiSelectedIds: multi),
      isTrue,
    );
    expect(
      RtsPainter.isEntityInAnySquad(unrelated, squadKeys, selectedEntityId: opA.id, multiSelectedIds: multi),
      isFalse,
    );
  });

  testWidgets('RtsEntityInspector shows select-leader button and multi-select badge', (tester) async {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final armyA = snap.armies.first;
    final member = RtsEntity(
      id: 'inl:${armyA.key}:op:build',
      canonicalKey: 'inl:${armyA.key}:op:build',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: RtsUnitKind.tank,
      label: '编译兵种',
      subtitle: 'test',
      detail: '',
      x: 100,
      y: 100,
      radius: 14,
      teamColor: const Color(0xFF4ADE80),
      armyRef: armyA,
      stats: RtsStats(hp: 100, maxHp: 100),
    );
    var leaderTapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RtsEntityInspector(
            entity: member,
            isFollowing: false,
            isSkirmish: false,
            commandMode: true,
            multiSelectedCount: 3,
            onToggleFollow: () {},
            onToggleCommandMode: () {},
            onDemoSalvo: () {},
            onClose: () {},
            onSelectLeader: () => leaderTapped = true,
          ),
        ),
      ),
    );
    expect(find.text('框选 3'), findsOneWidget);
    expect(find.text('选中领队'), findsOneWidget);
    await tester.tap(find.text('选中领队'));
    await tester.pump();
    expect(leaderTapped, isTrue);
  });

  test('RtsAssetIndex 4-table sync, graph traversal, search, and disk roundtrip', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final tmpDir = await Directory.systemTemp.createTemp('rts_asset_idx_test_');
    RtsAssetIndex? idx;
    RtsAssetIndex? restored;
    try {
      final snap = BattlefieldMapper.build(
        _sampleInput(),
        layoutMode: BattleLayoutMode.project,
        version: 1,
      );
      final armyA = snap.armies[0];
      final armyB = snap.armies[1];
      final world = RtsBuilder.buildUnifiedWorld(snap);

      idx = RtsAssetIndex();
      idx.rebuildFrom(world: world, armies: snap.armies);

      final sharedPath = 'lib/shared/router.dart';
      final snapA = ThreadSnapshotData(
        threadId: armyA.threadId,
        hostId: armyA.hostId,
        title: armyA.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'active',
        more: false,
        before: null,
        items: [
          ChatItem(
            id: 'a-1',
            kind: 'tool',
            text: 'edit router',
            status: 'completed',
            changes: [
              FileDiffEntry(
                path: sharedPath,
                name: 'router.dart',
                additions: 12,
                deletions: 3,
                diff: '',
              ),
            ],
          ),
          ChatItem(
            id: 'a-2',
            kind: 'error',
            text: 'Assertion failed in router test',
            status: 'failed',
          ),
        ],
      );
      final snapB = ThreadSnapshotData(
        threadId: armyB.threadId,
        hostId: armyB.hostId,
        title: armyB.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'idle',
        more: false,
        before: null,
        items: [
          ChatItem(
            id: 'b-1',
            kind: 'tool',
            title: 'read_file $sharedPath',
            text: 'read_file $sharedPath',
            status: 'completed',
          ),
        ],
      );

      idx.syncConversation(army: armyA, snapshot: snapA, world: world, persist: false);
      idx.syncConversation(army: armyB, snapshot: snapB, world: world, persist: false);

      final files = idx.listFiles(sharedOnly: true);
      expect(files.any((f) => f.displayName.contains('router.dart')), isTrue);
      final routerFile = files.firstWhere((f) => f.displayName.contains('router.dart'));
      final refs = idx.threadsForFile(routerFile.fileKey);
      expect(refs.map((r) => r.thread?.armyKey), containsAll([armyA.key, armyB.key]));
      expect(idx.filesForThread(armyA.key).map((f) => f.fileKey), contains(routerFile.fileKey));

      final search = idx.searchAll('router');
      expect(search.files, isNotEmpty);

      // Graph traversal connects t:<A> -> f:<shared> -> t:<B> in 2 hops!
      final edgesA = idx.edgesOf('t:${armyA.key}');
      expect(edgesA.any((e) => e.toId == 'f:${routerFile.fileKey}'), isTrue);
      final related = idx.relatedNodes('t:${armyA.key}', maxHops: 2);
      expect(related, contains('t:${armyB.key}'));
      final path = idx.shortestPath('t:${armyA.key}', 't:${armyB.key}', maxHops: 3);
      expect(path, isNotNull);
      expect(path!.edges.length, 2);

      // Disk persistence roundtrip via real SQLite (asset_index.db, WAL mode)
      await idx.flushToDisk(directory: tmpDir);
      expect(idx.sqliteEnabled, isTrue);
      expect(idx.sqliteSizeBytes, greaterThan(0));
      expect(File('${tmpDir.path}/asset_index.db').existsSync(), isTrue);

      // Verify materialized graph_edges & direct SQL queryability
      final edgeRows = await idx.querySqlite(
        'SELECT from_id, to_id, kind FROM graph_edges WHERE to_id = ?',
        ['f:${routerFile.fileKey}'],
      );
      expect(edgeRows.length, 2);

      // Incremental delta sync (update armyB to drop router.dart + blackbox event)
      idx.syncConversation(
        army: armyB,
        snapshot: ThreadSnapshotData(
          threadId: armyB.threadId,
          hostId: armyB.hostId,
          title: armyB.title,
          cwd: '/repos/pay',
          projectId: 'p1',
          status: 'idle',
          more: false,
          before: null,
          items: [
            ChatItem(
              id: 'b-2',
              kind: 'tool',
              title: 'read_file lib/other.dart',
              text: 'read_file lib/other.dart',
              status: 'completed',
            ),
          ],
        ),
        world: world,
        persist: false,
      );
      idx.syncBlackboxEntry(
        RtsBlackboxEntry(
          seq: 77,
          ts: DateTime.now().millisecondsSinceEpoch,
          source: 'live',
          verb: 'test_ok',
          summary: '增量黑匣子写入校验',
          hostId: armyA.hostId,
          threadId: armyA.threadId,
        ),
        notify: false,
      );
      await idx.flushToDisk(directory: tmpDir);

      final updatedEdgeRows = await idx.querySqlite(
        'SELECT COUNT(*) AS cnt FROM graph_edges WHERE to_id = ?',
        ['f:${routerFile.fileKey}'],
      );
      expect((updatedEdgeRows.first['cnt'] as num).toInt(), 1);
      await idx.closeDatabase();

      // Reload into a brand-new RtsAssetIndex instance from SQLite only
      restored = RtsAssetIndex();
      final loaded = await restored.loadFromDisk(directory: tmpDir);
      expect(loaded, isTrue);
      expect(restored.sqliteEnabled, isTrue);
      expect(restored.stats.fileCount, idx.stats.fileCount);
      expect(restored.threadsForFile(routerFile.fileKey).length, 1);
      final restoredThreadA = restored.listThreads(query: armyA.title).first;
      expect(restoredThreadA.lastEventSummary, '增量黑匣子写入校验');
    } finally {
      await idx?.closeDatabase();
      await restored?.closeDatabase();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  });

  test('RtsAssetIndex migrates legacy asset_index_v1.json into SQLite once', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final tmpDir = await Directory.systemTemp.createTemp('rts_asset_migrate_');
    RtsAssetIndex? migrated;
    RtsAssetIndex? reopened;
    try {
      final legacy = File('${tmpDir.path}/${RtsAssetIndex.fileName}');
      await legacy.writeAsString('''
{
  "v": 1,
  "syncMs": 1700000000000,
  "threads": [{
    "k": "h1::t1",
    "h": "h1",
    "t": "t1",
    "ti": "Legacy Thread",
    "pid": "p1",
    "pl": "Capable",
    "st": "idle",
    "ts": 1700000000000
  }],
  "files": [{
    "k": "lib/legacy.dart",
    "n": "legacy.dart",
    "p": "lib/legacy.dart",
    "tc": 1,
    "rc": 2,
    "wc": 1
  }],
  "links": [{
    "a": "h1::t1",
    "f": "lib/legacy.dart",
    "rc": 2,
    "wc": 1
  }],
  "artifacts": [],
  "issues": []
}
''');

      migrated = RtsAssetIndex();
      final ok = await migrated.loadFromDisk(directory: tmpDir);
      expect(ok, isTrue);
      expect(migrated.sqliteEnabled, isTrue);
      expect(File('${tmpDir.path}/asset_index.db').existsSync(), isTrue);
      final sqlRows = await migrated.querySqlite('SELECT title FROM threads');
      expect(sqlRows.single['title'], 'Legacy Thread');
      await migrated.closeDatabase();

      // Remove legacy JSON and confirm fresh instance loads straight from SQLite
      await legacy.delete();
      reopened = RtsAssetIndex();
      expect(await reopened.loadFromDisk(directory: tmpDir), isTrue);
      expect(reopened.listFiles().single.displayName, 'legacy.dart');
      expect(reopened.threadsForFile('lib/legacy.dart').length, 1);
    } finally {
      await migrated?.closeDatabase();
      await reopened?.closeDatabase();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  });

  testWidgets('RtsAssetIndexSheet switches tabs, searches, and expands file reverse refs', (tester) async {
    final snap = BattlefieldMapper.build(
      _sampleInput(),
      layoutMode: BattleLayoutMode.project,
      version: 1,
    );
    final armyA = snap.armies[0];
    final armyB = snap.armies[1];
    final idx = RtsAssetIndex();
    idx.syncConversation(
      army: armyA,
      snapshot: ThreadSnapshotData(
        threadId: armyA.threadId,
        hostId: armyA.hostId,
        title: armyA.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'active',
        more: false,
        before: null,
        items: [
          ChatItem(
            id: 'item-edit-1',
            kind: 'tool',
            text: 'edit shared',
            status: 'completed',
            changes: const [
              FileDiffEntry(
                path: 'lib/core/engine.dart',
                name: 'engine.dart',
                additions: 20,
                deletions: 4,
                diff: '',
              ),
            ],
          ),
        ],
      ),
      persist: false,
    );
    idx.syncConversation(
      army: armyB,
      snapshot: ThreadSnapshotData(
        threadId: armyB.threadId,
        hostId: armyB.hostId,
        title: armyB.title,
        cwd: '/repos/pay',
        projectId: 'p1',
        status: 'idle',
        more: false,
        before: null,
        items: [
          ChatItem(
            id: 'item-read-1',
            kind: 'tool',
            title: 'read_file lib/core/engine.dart',
            text: 'read_file lib/core/engine.dart',
            status: 'completed',
          ),
        ],
      ),
      persist: false,
    );

    String? openedFile;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RtsAssetIndexSheet(
            index: idx,
            onOpenFile: (path, _) => openedFile = path,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('资产总览与全局检索'), findsOneWidget);
    expect(find.textContaining('engine.dart'), findsWidgets);
    await tester.tap(find.textContaining('文件').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('engine.dart').first);
    await tester.pumpAndSettle();
    if (find.text('打开文件').evaluate().isNotEmpty) {
      await tester.tap(find.text('打开文件').first);
      await tester.pump();
      expect(openedFile, contains('engine.dart'));
    }
  });

  test('AutomationRule.nextTriggerAtMs computes exact ETA for time and quota triggers', () {
    final base = AutomationRule.fromJson({
      'id': 'r1',
      'name': '5h reset',
      'trigger': {
        'type': 'quota.primary_reset',
        'config': {'bufferSeconds': 30},
      },
      'runtime': {'lastResetPrimaryMs': 1798900760000},
      'createdAtMs': 1798897294000,
    });
    expect(base.nextTriggerAtMs, 1798900790000);

    final delayRule = AutomationRule.fromJson({
      'id': 'r2',
      'name': 'delay',
      'trigger': {
        'type': 'time.delay',
        'config': {'delaySeconds': 120},
      },
      'createdAtMs': 1000000,
    });
    expect(delayRule.nextTriggerAtMs, 1120000);

    final atRule = AutomationRule.fromJson({
      'id': 'r3',
      'name': 'at',
      'trigger': {
        'type': 'time.at',
        'config': {'runAt': 2000000, 'bufferSeconds': 5},
      },
      'createdAtMs': 1000000,
    });
    expect(atRule.nextTriggerAtMs, 2005000);
  });

  group('Extreme perf & battery optimizations', () {
    RtsWorld makeWorld({
      Rect bounds = const Rect.fromLTWH(0, 0, 2000, 2000),
      List<RtsEntity>? units,
      List<RtsEntity>? resources,
    }) {
      return RtsWorld(
        isSkirmish: false,
        title: 'perf-test',
        bounds: bounds,
        terrainSignature: 1,
        biome: BiomeType.values.first,
        liveState: RtsLiveState.waiting,
        buildings: <RtsEntity>[],
        units: units ?? <RtsEntity>[],
        resources: resources ?? <RtsEntity>[],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 100,
        powerUsed: 20,
        credits: 1000,
      );
    }

    RtsEntity makeUnit({
      required String id,
      double x = 100,
      double y = 100,
      bool isEnemy = false,
      bool active = false,
      double hp = 100,
      double maxHp = 100,
      double deployProgress = 1.0,
      RtsStats? stats,
      String detail = '',
    }) {
      return RtsEntity(
        id: id,
        canonicalKey: id,
        category: RtsEntityCategory.unit,
        unitKind: RtsUnitKind.values.first,
        faction: isEnemy ? RtsFaction.enemy : RtsFaction.allied,
        label: id,
        subtitle: '',
        detail: detail,
        x: x,
        y: y,
        radius: 14,
        teamColor: isEnemy ? const Color(0xFFF43F5E) : const Color(0xFF4ADE80),
        seed: id.hashCode,
        isLiveActive: active,
        deployProgress: deployProgress,
        stats: stats ?? RtsStats(hp: hp, maxHp: maxHp, speed: 60),
      );
    }

    test('RtsEntity.cachedSquadKey and gfileMentionsSquad avoid regex cleanly', () {
      expect(makeUnit(id: 'army:h1::t1').cachedSquadKey, 'h1::t1');
      expect(makeUnit(id: 'inl:h1::t1:op:42').cachedSquadKey, 'h1::t1');
      expect(makeUnit(id: 'inl:h1::t1:enemy:9').cachedSquadKey, 'h1::t1');
      expect(makeUnit(id: 'inl:h1::t1:extra').cachedSquadKey, 'h1::t1');
      expect(makeUnit(id: 'plain-unit').cachedSquadKey, isNull);

      final gf = RtsEntity(
        id: 'gfile:app/main.dart',
        canonicalKey: 'gfile:app/main.dart',
        category: RtsEntityCategory.resource,
        resourceKind: RtsResourceKind.values.first,
        faction: RtsFaction.neutral,
        label: 'main.dart',
        subtitle: '',
        detail: '关联对话: h1::t1, h2::t9',
        x: 200,
        y: 200,
        radius: 20,
        teamColor: const Color(0xFF38BDF8),
        seed: 7,
        stats: RtsStats(hp: 200, maxHp: 200),
      );
      expect(gf.gfileMentionsSquad('h1::t1'), isTrue);
      expect(gf.gfileMentionsSquad('h9::missing'), isFalse);
      expect(makeUnit(id: 'army:h1::t1', detail: 'h1::t1').gfileMentionsSquad('h1::t1'), isFalse);
    });

    test('RtsWorld spatial grid moves entities in O(1) and keeps counters synced', () {
      final grid = RtsSpatialGrid(cellSize: 120);
      final enemy = makeUnit(id: 'e1', x: 100, y: 100, isEnemy: true);
      final gfile = RtsEntity(
        id: 'gfile:src/a.dart',
        canonicalKey: 'gfile:src/a.dart',
        category: RtsEntityCategory.resource,
        resourceKind: RtsResourceKind.values.first,
        faction: RtsFaction.neutral,
        label: 'a.dart',
        subtitle: '',
        x: 150,
        y: 150,
        radius: 20,
        teamColor: const Color(0xFF38BDF8),
        seed: 1,
        stackCount: 2,
        stats: RtsStats(hp: 100, maxHp: 100),
      );

      // Direct grid O(1) move verification
      grid.insert(enemy);
      enemy.x = 110;
      enemy.y = 110;
      expect(grid.moveEntity(enemy), isFalse);
      enemy.x = 1400;
      enemy.y = 1400;
      expect(grid.moveEntity(enemy), isTrue);
      expect(
        grid.nearestMatching(100, 100, (e) => e.id == 'e1', maxDist: 200),
        isNull,
      );
      expect(
        grid.nearestMatching(1400, 1400, (e) => e.id == 'e1', maxDist: 100)?.id,
        'e1',
      );

      // World O(1) add/move/remove + counters verification (rebuild: true uses O(1) path)
      final world = makeWorld();
      final worldEnemy = makeUnit(id: 'e2', x: 100, y: 100, isEnemy: true);
      world.rebuildSpatial();
      world.addEntity(worldEnemy);
      world.addEntity(gfile);
      expect(world.enemyCount, 1);
      expect(world.sharedFileCount, 1);

      worldEnemy.x = 110;
      worldEnemy.y = 110;
      expect(world.moveEntityInSpatial(worldEnemy), isFalse);

      worldEnemy.x = 1400;
      worldEnemy.y = 1400;
      expect(world.moveEntityInSpatial(worldEnemy), isTrue);
      expect(world.hitTest(100, 100, extraPadding: 20), isNull);
      expect(world.hitTest(1400, 1400, extraPadding: 20)?.id, 'e2');

      world.removeEntity('e2');
      world.removeEntity('gfile:src/a.dart');
      expect(world.enemyCount, 0);
      expect(world.sharedFileCount, 0);
      expect(world.units, isEmpty);
      expect(world.resources, isEmpty);
    });

    test('RtsSimulation returns false when settled idle, sleeps off-screen, and removes dying units safely', () {
      final settledVisible = makeUnit(id: 'u_vis', x: 200, y: 200, active: false);
      final settledOffscreen = makeUnit(id: 'u_off', x: 2500, y: 2500, active: false);
      final world = makeWorld(
        bounds: const Rect.fromLTWH(0, 0, 3000, 3000),
        units: [settledVisible, settledOffscreen],
      );

      final sim = RtsSimulation();
      const settings = BattlefieldSettings();
      const view = Rect.fromLTWH(0, 0, 600, 600);

      final changed = sim.step(
        rawDt: 0.016,
        world: world,
        settings: settings,
        activeViewRect: view,
      );
      expect(changed, isFalse);
      expect(sim.lastStepVisibleChanged, isFalse);
      expect(sim.lastVisibleHasCombat, isFalse);
      expect(sim.lastHasGlobalActive, isFalse);
      expect(settledOffscreen.x, 2500);
      expect(settledOffscreen.y, 2500);

      // Dying unit completes death cleanly via deferred removal (no concurrent mod).
      final dying = makeUnit(id: 'u_dying', x: 240, y: 240, hp: 0);
      dying.deathTimer = 0.5;
      world.addEntity(dying, rebuild: false);
      world.rebuildSpatial();
      for (var i = 0; i < 12; i++) {
        sim.step(rawDt: 0.05, world: world, settings: settings, activeViewRect: view);
      }
      expect(world.entityById('u_dying'), isNull);
    });

    test('RtsPainter paints cleanly with bounded LRU label cache and zero saveLayer crashes', () {
      final vet = makeUnit(
        id: 'u_vet',
        x: 300,
        y: 300,
        stats: RtsStats(hp: 100, maxHp: 100, rank: 5),
      );
      final units = <RtsEntity>[vet];
      for (var i = 0; i < 60; i++) {
        units.add(
          makeUnit(id: 'u_$i', x: 100 + (i % 10) * 60.0, y: 100 + (i ~/ 10) * 60.0),
        );
      }
      final world = makeWorld(units: units);

      final sim = RtsSimulation();
      final cam = BattlefieldCamera();
      cam.focusOn(300, 300, targetZoom: 1.0);
      final cache = <int, TextPainter>{};
      // Pre-seed past old 260-entry wipe threshold to confirm bounded LRU holds up to 512.
      for (var i = 0; i < 300; i++) {
        cache[10000 + i] = TextPainter(
          text: TextSpan(text: 'L$i', style: const TextStyle(fontSize: 10)),
          textDirection: TextDirection.ltr,
        )..layout();
      }
      final painter = RtsPainter(
        world: world,
        sim: sim,
        camera: cam,
        terrain: RtsTerrainCache(),
        settings: const BattlefieldSettings(),
        selectedEntityId: vet.id,
        followEntityId: null,
        labelCache: cache,
        repaint: ValueNotifier<int>(0),
      );
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      painter.paint(canvas, const Size(420, 800));
      final pic = recorder.endRecording();
      expect(cache.length, greaterThan(300));
      expect(cache.length, lessThanOrEqualTo(512));
      pic.dispose();
      for (final tp in cache.values) {
        tp.dispose();
      }
      RtsPainter.clearTransientTextCache();
    });

    testWidgets('RtsMinimapWidget renders batched points and accepts cacheKey updates', (tester) async {
      final world = makeWorld(
        units: [
          makeUnit(id: 'u1', x: 300, y: 400, active: true),
          makeUnit(id: 'e1', x: 800, y: 600, isEnemy: true),
        ],
      );
      final cam = BattlefieldCamera();
      final tick = ValueNotifier<int>(0);
      addTearDown(tick.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RtsMinimapWidget(
              world: world,
              camera: cam,
              viewportSize: const Size(400, 800),
              selectedEntityId: 'u1',
              cacheKey: 1,
              repaint: tick,
              onJumpToWorld: (_, __) {},
            ),
          ),
        ),
      );
      expect(find.byType(RtsMinimapWidget), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RtsMinimapWidget(
              world: world,
              camera: cam,
              viewportSize: const Size(400, 800),
              selectedEntityId: 'u1',
              cacheKey: 2,
              repaint: tick,
              onJumpToWorld: (_, __) {},
            ),
          ),
        ),
      );
      expect(find.byType(RtsMinimapWidget), findsOneWidget);
    });
  });

  group('Full names, long-press deselect & persistence/sim scaling', () {
    test('BattleTown.fullLabel & displayFullName preserve full names for infix-ellipsis buildings & ops', () {
      const longProject = 'bilibili-export-assistant-pro';
      const longSatellite = '查找2020年前的QQ聊天记录归档任务';
      final input = BattlefieldInput(
        hosts: [
          CodexHost(
            id: 'h1',
            name: 'kiruen-pc',
            online: true,
            projects: const [
              CodexProject(id: 'p1', name: longProject, path: '/repos/$longProject'),
            ],
            threads: {
              't3:main': const CodexThread(
                id: 't3:main',
                hostId: 'h1',
                title: '长标题会话：修复 bilibili 导出工具全部名字截断与性能抖动问题',
                preview: '',
                cwd: '/repos/$longProject',
                projectId: 'p1',
                status: 'completed',
                createdAt: 1700000000,
                updatedAt: 1700000100,
                pinned: false,
                nativeThreadIds: ['nat-1'],
              ),
              'nat-1': const CodexThread(
                id: 'nat-1',
                hostId: 'h1',
                title: longSatellite,
                preview: '',
                cwd: '/repos/$longProject',
                projectId: 'p1',
                status: 'completed',
                createdAt: 1700000000,
                updatedAt: 1700000050,
                pinned: false,
              ),
            },
          ),
        ],
        threadMeta: (_, __) => const ThreadMeta(),
        projectMeta: (_, __) => const ProjectMeta(),
        hostMeta: (_) => null,
        isHostAvailable: (_) => true,
        isThreadUnread: (_) => false,
        getCachedSnapshot: (_, __) => null,
        favoriteKeys: const {},
        draftKeys: const {},
        noteKeys: const {},
        hostShortLabel: (_) => 'kiruen-pc',
        hostColor: (_) => const Color(0xFF38BDF8),
        transportKindForHost: (_) => 'direct',
      );

      final snap = BattlefieldMapper.build(
        input,
        layoutMode: BattleLayoutMode.project,
        version: 1,
      );
      final town = snap.towns.single;
      expect(town.label.contains('…'), isTrue,
          reason: 'compact map label remains clipped for readability');
      expect(town.displayFullLabel, longProject);

      final sat = snap.armies.single.satellites.single;
      expect(sat.displayFullLabel, longSatellite);

      final world = RtsBuilder.buildUnifiedWorld(snap);
      final pwr = world.buildings.firstWhere((b) => b.id.startsWith('pwr:'));
      expect(pwr.label, contains('…'));
      expect(pwr.displayFullName, '$longProject 电厂');

      // Fallback recovery when fullName is absent but townRef carries fullLabel
      final fallbackPwr = RtsEntity(
        id: 'pwr:fallback',
        canonicalKey: 'pwr:fallback',
        category: RtsEntityCategory.building,
        faction: RtsFaction.allied,
        buildingKind: RtsBuildingKind.powerPlant,
        label: '${town.label} 电厂',
        subtitle: '基地电力保障',
        x: 100,
        y: 100,
        radius: 22,
        teamColor: const Color(0xFF38BDF8),
        townRef: town,
        stats: RtsStats(hp: 520, maxHp: 520),
      );
      expect(fallbackPwr.displayFullName, '$longProject 电厂');

      // Inline op full names preserve full filenames even when canvas label is clipped
      final sk = RtsBuilder.buildSkirmish(
        army: snap.armies.single,
        snapshot: ThreadSnapshotData(
          threadId: 't3:main',
          hostId: 'h1',
          title: 'op-test',
          cwd: '/repos/$longProject',
          projectId: 'p1',
          status: 'completed',
          more: false,
          before: null,
          items: [
            const ChatItem(
              id: 'it-edit',
              kind: 'tool',
              title: 'edit_file',
              text: 'edit',
              status: 'completed',
              changes: [
                FileDiffEntry(
                  path: 'src/ActiveAudioAppsProviderService.cs',
                  name: 'ActiveAudioAppsProviderService.cs',
                  additions: 12,
                  deletions: 2,
                  diff: '',
                ),
              ],
            ),
          ],
        ),
      );
      final editUnit = sk.units.firstWhere((u) => u.label.startsWith('改:'));
      expect(editUnit.displayFullName, '改:ActiveAudioAppsProviderService.cs');
      expect(editUnit.displayFullName.contains('…'), isFalse);
    });

    test('RtsPersistence offloads >256 entity encode to Isolate and coalesces concurrent flushes', () async {
      SharedPreferences.setMockInitialValues({});
      final store = RtsPersistence();
      addTearDown(store.dispose);
      const scope = 'test_large_scope';
      final units = List.generate(
        320,
        (i) => RtsEntity(
          id: 'u_$i',
          canonicalKey: 'ck_$i',
          category: RtsEntityCategory.unit,
          faction: RtsFaction.allied,
          unitKind: RtsUnitKind.tank,
          label: 'U$i',
          subtitle: 's',
          x: 100.0 + i * 2,
          y: 200.0 + i,
          radius: 14,
          teamColor: const Color(0xFF34D399),
          stats: RtsStats(hp: 100, maxHp: 100),
        ),
      );
      final world = RtsWorld(
        isSkirmish: false,
        title: 'large',
        bounds: const Rect.fromLTWH(0, 0, 4000, 4000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.ceasefire,
        buildings: const [],
        units: units,
        resources: const [],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 200,
        powerUsed: 0,
        credits: 0,
      );
      await store.saveWorld(world, scope);
      units[42].x = 777.0;
      units[42].y = 888.0;
      store.saveEntity(world, scope, units[42], immediate: true);
      await store.saveWorld(world, scope);

      final reloaded = RtsPersistence();
      addTearDown(reloaded.dispose);
      final loaded = await reloaded.loadScope(scope);
      expect(loaded.length, 320);
      expect(loaded['ck_42']?.x, 777.0);
      expect(loaded['ck_42']?.y, 888.0);
    });

    testWidgets('Long-press on empty space clears selection and hides RtsEntityInspector',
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
            title: '长按取消选中测试',
            preview: '',
            cwd: '/repos/capable',
            projectId: 'p1',
            status: 'completed',
            createdAt: 1700000000,
            updatedAt: 1700000100,
            pinned: false,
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Verify entity inspector is visible for the initially focused unit (or tap center to select)
      if (find.byType(RtsEntityInspector).evaluate().isEmpty) {
        await tester.tapAt(const Offset(200, 360));
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(RtsEntityInspector), findsOneWidget);

      // Long-press empty left corner inside the 800x600 test viewport (far from base/units & HUD)
      await tester.longPressAt(const Offset(24, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(RtsEntityInspector), findsNothing,
          reason: 'long-press on empty space must deselect and hide the unit detail panel');
    });

    test('RtsSimulation pure-field sleep gate skips settled off-screen units while advancing live ones', () {
      final sim = RtsSimulation();
      final settled = RtsEntity(
        id: 'u_off',
        canonicalKey: 'u_off',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.tank,
        label: 'Off',
        subtitle: 'calm',
        x: 3200,
        y: 3200,
        radius: 14,
        teamColor: const Color(0xFF34D399),
        isCompleted: true,
        isLiveActive: false,
        deployProgress: 1.0,
        stats: RtsStats(hp: 100, maxHp: 100, shield: 0, maxShield: 0),
      );
      final live = RtsEntity(
        id: 'u_live',
        canonicalKey: 'u_live',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.tank,
        label: 'Live',
        subtitle: 'active',
        x: 3300,
        y: 3300,
        radius: 14,
        teamColor: const Color(0xFF34D399),
        isCompleted: false,
        isLiveActive: true,
        deployProgress: 0.2,
        stats: RtsStats(hp: 100, maxHp: 100, shield: 0, maxShield: 0),
      );
      final world = RtsWorld(
        isSkirmish: false,
        title: 'sleep',
        bounds: const Rect.fromLTWH(0, 0, 4000, 4000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.fighting,
        buildings: const [],
        units: [settled, live],
        resources: const [],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 200,
        powerUsed: 0,
        credits: 0,
      );
      sim.step(
        rawDt: 0.05,
        world: world,
        settings: const BattlefieldSettings(),
        activeViewRect: const Rect.fromLTWH(0, 0, 500, 500),
      );
      expect(settled.x, 3200);
      expect(live.deployProgress, greaterThan(0.2));
    });

    test('RtsWorld expanding-ring nearestMatching matches brute force for maxDist > 900', () {
      final units = <RtsEntity>[
        // Close match slightly outside first ring (360) diagonally -> (310, 310) d=438.4
        RtsEntity(
          id: 'diag_far',
          canonicalKey: 'diag_far',
          category: RtsEntityCategory.unit,
          faction: RtsFaction.enemy,
          unitKind: RtsUnitKind.tank,
          label: 'Diag',
          subtitle: '',
          x: 2310,
          y: 2310,
          radius: 14,
          teamColor: const Color(0xFFF43F5E),
          stats: RtsStats(hp: 100, maxHp: 100),
        ),
        // Truly closest match along axis at d=410 (outside ring 1=360, inside ring 2=438.4)
        RtsEntity(
          id: 'axis_near',
          canonicalKey: 'axis_near',
          category: RtsEntityCategory.unit,
          faction: RtsFaction.enemy,
          unitKind: RtsUnitKind.tank,
          label: 'Axis',
          subtitle: '',
          x: 2410,
          y: 2000,
          radius: 14,
          teamColor: const Color(0xFFF43F5E),
          stats: RtsStats(hp: 100, maxHp: 100),
        ),
        // Distant target at d=1500 (found only by >900 radius)
        RtsEntity(
          id: 'far_only',
          canonicalKey: 'far_only',
          category: RtsEntityCategory.resource,
          faction: RtsFaction.neutral,
          resourceKind: RtsResourceKind.oreIntermediate,
          label: 'Ore',
          subtitle: '',
          x: 3500,
          y: 2000,
          radius: 18,
          teamColor: const Color(0xFFFBBF24),
          stats: RtsStats(hp: 100, maxHp: 100, cargo: 100, maxCargo: 100),
        ),
      ];
      final world = RtsWorld(
        isSkirmish: false,
        title: 'spatial',
        bounds: const Rect.fromLTWH(0, 0, 5000, 5000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.fighting,
        buildings: const [],
        units: units.where((e) => e.isUnit).toList(),
        resources: units.where((e) => e.isResource).toList(),
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 100,
        powerUsed: 0,
        credits: 0,
      );

      final hitEnemy = world.nearestMatching(
        2000,
        2000,
        (e) => e.isEnemy,
        maxDist: 1600,
      );
      expect(hitEnemy?.id, 'axis_near');

      final hitOre = world.nearestMatching(
        2000,
        2000,
        (e) => e.resourceKind == RtsResourceKind.oreIntermediate,
        maxDist: 1600,
      );
      expect(hitOre?.id, 'far_only');

      final missOre = world.nearestMatching(
        2000,
        2000,
        (e) => e.resourceKind == RtsResourceKind.oreIntermediate,
        maxDist: 1400,
      );
      expect(missOre, isNull);
    });

    test('RtsWorld inline, squad, enemyUnitCount & batch removeEntities indexes stay exact', () {
      final army = BattlefieldMapper.build(
        _sampleInput(),
        layoutMode: BattleLayoutMode.project,
        version: 1,
      ).armies.first;
      final world = RtsWorld(
        isSkirmish: false,
        title: 'idx',
        bounds: const Rect.fromLTWH(0, 0, 2000, 2000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.fighting,
        buildings: [],
        units: [],
        resources: [],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 100,
        powerUsed: 0,
        credits: 0,
      );

      final leader = RtsEntity(
        id: 'army:${army.key}',
        canonicalKey: 'legion:${army.key}',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.tank,
        label: 'Leader',
        subtitle: '',
        x: 100,
        y: 100,
        radius: 16,
        teamColor: const Color(0xFF4ADE80),
        armyRef: army,
        stats: RtsStats(hp: 200, maxHp: 200),
      );
      final u1 = RtsEntity(
        id: 'inl:${army.key}:u1',
        canonicalKey: 'u1',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.infantry,
        label: 'U1',
        subtitle: '',
        x: 130,
        y: 100,
        radius: 10,
        teamColor: const Color(0xFF4ADE80),
        armyRef: army,
        stats: RtsStats(hp: 80, maxHp: 80),
      );
      final r1 = RtsEntity(
        id: 'inl:${army.key}:r1',
        canonicalKey: 'r1',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.neutral,
        resourceKind: RtsResourceKind.oreIntermediate,
        label: 'R1',
        subtitle: '',
        x: 160,
        y: 100,
        radius: 14,
        teamColor: const Color(0xFFFBBF24),
        armyRef: army,
        stats: RtsStats(hp: 100, maxHp: 100),
      );
      final enemyBld = RtsEntity(
        id: 'enemy:bld1',
        canonicalKey: 'eb1',
        category: RtsEntityCategory.building,
        faction: RtsFaction.enemy,
        buildingKind: RtsBuildingKind.turret,
        label: 'Turret',
        subtitle: '',
        x: 500,
        y: 500,
        radius: 18,
        teamColor: const Color(0xFFF43F5E),
        stats: RtsStats(hp: 200, maxHp: 200),
      );
      final enemyUnit = RtsEntity(
        id: 'enemy:u1',
        canonicalKey: 'eu1',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.enemy,
        unitKind: RtsUnitKind.drone,
        label: 'Drone',
        subtitle: '',
        x: 520,
        y: 520,
        radius: 12,
        teamColor: const Color(0xFFF43F5E),
        stats: RtsStats(hp: 90, maxHp: 90),
      );

      world
        ..addEntity(leader)
        ..addEntity(u1)
        ..addEntity(r1)
        ..addEntity(enemyBld)
        ..addEntity(enemyUnit);

      expect(world.inlineEntitiesOf(army.key).length, 2);
      expect(world.inlineUnitCountOf(army.key), 1);
      expect(world.squadUnitsOf(army.key).map((e) => e.id).toSet(),
          {'army:${army.key}', 'inl:${army.key}:u1'});
      expect(world.enemyCount, 2);
      expect(world.enemyUnitCount, 1);

      // Replace existing enemy unit without setting spatialDirty or double-counting
      world.addEntity(
        RtsEntity(
          id: 'enemy:u1',
          canonicalKey: 'eu1',
          category: RtsEntityCategory.unit,
          faction: RtsFaction.enemy,
          unitKind: RtsUnitKind.tank,
          label: 'Tank',
          subtitle: '',
          x: 530,
          y: 520,
          radius: 14,
          teamColor: const Color(0xFFF43F5E),
          stats: RtsStats(hp: 150, maxHp: 150),
        ),
      );
      expect(world.spatialDirty, isFalse);
      expect(world.enemyCount, 2);
      expect(world.enemyUnitCount, 1);

      final removed = world.removeEntities({'inl:${army.key}:u1', 'inl:${army.key}:r1', 'enemy:u1'});
      expect(removed, 3);
      expect(world.inlineEntitiesOf(army.key), isEmpty);
      expect(world.inlineUnitCountOf(army.key), 0);
      expect(world.squadUnitsOf(army.key).map((e) => e.id).toList(), ['army:${army.key}']);
      expect(world.enemyCount, 1);
      expect(world.enemyUnitCount, 0);
      expect(world.spatialDirty, isFalse);
    });

    testWidgets('RtsTopHudBar fits full counters cleanly on narrow 360px screen', (tester) async {
      final world = RtsWorld(
        isSkirmish: false,
        title: 'hud',
        bounds: const Rect.fromLTWH(0, 0, 2000, 2000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.fighting,
        buildings: const [],
        units: const [],
        resources: const [],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 13856,
        powerUsed: 5147,
        credits: 200800,
        totalProjectCount: 41,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: RtsTopHudBar(
                world: world,
                isSkirmish: false,
                sfxEnabled: true,
                sessionMode: RtsSessionMode.live,
                replayStep: 0,
                onBack: () {},
                onToggleSfx: () {},
                onCycleTime: () {},
                onFitWorld: () {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('41基地'), findsOneWidget);
      expect(find.byType(FittedBox), findsOneWidget);
    });

    test('Friendly fire is strictly blocked across target orders, AI, weapons, projectiles, and API', () {
      final sim = RtsSimulation();
      final allyA = RtsEntity(
        id: 'ally_a',
        canonicalKey: 'ally_a',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.tank,
        label: 'AllyA',
        subtitle: '',
        x: 200,
        y: 200,
        radius: 14,
        teamColor: const Color(0xFF4ADE80),
        isLiveActive: true,
        stats: RtsStats(hp: 200, maxHp: 200, shield: 50, maxShield: 50, attack: 60, range: 200, speed: 60),
      );
      final allyB = RtsEntity(
        id: 'ally_b',
        canonicalKey: 'ally_b',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.tank,
        label: 'AllyB',
        subtitle: '',
        x: 240,
        y: 200,
        radius: 14,
        teamColor: const Color(0xFF4ADE80),
        stats: RtsStats(hp: 200, maxHp: 200, shield: 50, maxShield: 50, attack: 60, range: 200, speed: 60),
      );
      final ore = RtsEntity(
        id: 'gfile:test.dart',
        canonicalKey: 'gfile:test.dart',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.neutral,
        resourceKind: RtsResourceKind.oreIntermediate,
        label: 'test.dart',
        subtitle: '',
        x: 280,
        y: 200,
        radius: 16,
        teamColor: const Color(0xFFFBBF24),
        stats: RtsStats(hp: 150, maxHp: 150),
      );
      final enemyA = RtsEntity(
        id: 'enemy:a',
        canonicalKey: 'enemy:a',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.enemy,
        unitKind: RtsUnitKind.drone,
        label: 'EnemyA',
        subtitle: '',
        x: 320,
        y: 200,
        radius: 12,
        teamColor: const Color(0xFFF43F5E),
        isLiveActive: true,
        stats: RtsStats(hp: 100, maxHp: 100, attack: 30, range: 180, speed: 60),
      );
      final enemyB = RtsEntity(
        id: 'enemy:b',
        canonicalKey: 'enemy:b',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.enemy,
        unitKind: RtsUnitKind.drone,
        label: 'EnemyB',
        subtitle: '',
        x: 350,
        y: 200,
        radius: 12,
        teamColor: const Color(0xFFF43F5E),
        isLiveActive: true,
        stats: RtsStats(hp: 100, maxHp: 100, attack: 30, range: 180, speed: 60),
      );
      final world = RtsWorld(
        isSkirmish: false,
        title: 'ff',
        bounds: const Rect.fromLTWH(0, 0, 1000, 1000),
        terrainSignature: 1,
        biome: BiomeType.oliveBase,
        liveState: RtsLiveState.fighting,
        buildings: const [],
        units: [allyA, allyB, enemyA, enemyB],
        resources: [ore],
        basePads: const [],
        roads: const [],
        waterBodies: const [],
        ridges: const [],
        orePatches: const [],
        trees: const [],
        powerProduced: 200,
        powerUsed: 0,
        credits: 0,
      );

      expect(RtsSimulation.canDamageTarget(allyA, allyB), isFalse);
      expect(RtsSimulation.canDamageTarget(enemyA, enemyB), isFalse);
      expect(RtsSimulation.canDamageTarget(allyA, ore), isFalse);
      expect(RtsSimulation.canDamageTarget(allyA, enemyA), isTrue);

      // UI target order on same-faction ally converts to rally move, never attack!
      sim.issueTargetOrder(allyA, allyB, world: world);
      expect(allyA.order, RtsOrderKind.move);
      expect(allyA.targetEntityId, isNull);

      // Forced attack order on same-faction ally gets cleared cleanly by AI step
      allyA
        ..order = RtsOrderKind.attack
        ..targetEntityId = allyB.id;
      // Inject an in-flight friendly projectile too
      sim.projectiles.add(RtsProjectile(
        kind: RtsProjectileKind.shell,
        x: allyB.x,
        y: allyB.y,
        startX: allyA.x,
        startY: allyA.y,
        tx: allyB.x,
        ty: allyB.y,
        speed: 10,
        color: const Color(0xFFFBBF24),
        damage: 80,
        sourceId: allyA.id,
        targetId: allyB.id,
      ));
      sim.step(rawDt: 0.2, world: world, settings: const BattlefieldSettings());
      expect(allyB.stats.hp, 200);
      expect(allyB.stats.shield, 50);
      expect(ore.stats.hp, 150);

      // Command API strictly rejects attack_target against same-faction or non-hostile file nodes
      final api = RtsCommandApi(
        getWorld: () => world,
        sim: sim,
        persistence: RtsPersistence(),
        getSettings: () => const BattlefieldSettings(),
      );
      final ffRes = api.execute({'cmd': 'attack_target', 'entityId': allyA.id, 'targetId': allyB.id});
      expect(ffRes.ok, isFalse);
      final fileRes = api.execute({'cmd': 'attack_target', 'entityId': allyA.id, 'targetId': ore.id});
      expect(fileRes.ok, isFalse);
      final enemyRes = api.execute({'cmd': 'attack_target', 'entityId': allyA.id, 'targetId': enemyA.id});
      expect(enemyRes.ok, isTrue);
    });
  });
}
