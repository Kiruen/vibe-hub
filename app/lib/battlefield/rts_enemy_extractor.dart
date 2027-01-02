import '../models/codex_models.dart';
import 'battlefield_artifacts.dart';
import 'rts_models.dart';

/// A concrete, evidence-grounded enemy unit or stronghold extracted from real
/// conversation artifacts (`plan` checklists, test/compiler failures, runtime
/// errors, or source-verified LLM analysis of `reasoning`/messy command output).
class RealEnemySpec {
  const RealEnemySpec({
    required this.id,
    required this.label,
    required this.fullName,
    required this.sourceType,
    required this.sourceQuote,
    required this.resolutionKey,
    required this.causeDetail,
    this.isBunker = false,
    this.unitKind = RtsUnitKind.drone,
    this.squadSize = 1,
    this.hp = 180,
    this.shield = 40,
    this.attack = 16,
    this.armor = 14,
    this.resolved = false,
    this.resolvedByQuote,
    this.sourceItemId,
  });

  /// Deterministic per-enemy identifier (e.g. `plan:1a2b3c4d`, `fail:9f8e7d6c`).
  final String id;

  /// Compact canvas label (keeps map readable).
  final String label;

  /// Untruncated full display name shown in inspector marquee & super detail.
  final String fullName;

  /// `'plan' | 'test_fail' | 'compile_error' | 'runtime_error' | 'llm_verified'`
  final String sourceType;

  /// Verbatim substring copied from the real source item text/detail.
  final String sourceQuote;

  /// Canonical resolution key matched by subsequent `[x]` checks or passing
  /// test/analyze/build runs to destroy/clear this enemy automatically.
  final String resolutionKey;

  /// Full explanation shown inside the entity detail sheet.
  final String causeDetail;

  /// True for objective strongholds/bunkers (e.g. unfinished plan items or
  /// build failure bastions); false for mobile enemy defenders.
  final bool isBunker;

  final RtsUnitKind unitKind;
  final int squadSize;
  final double hp;
  final double shield;
  final int attack;
  final int armor;

  /// True once a later `[x]` checklist item or passing test/analyze/build cleared
  /// this enemy's [resolutionKey].
  final bool resolved;

  /// Verbatim line/command that resolved this enemy, if any.
  final String? resolvedByQuote;

  /// Exact [ChatItem.id] that produced this real enemy (used to jump straight
  /// to the message inside the conversation).
  final String? sourceItemId;

  RealEnemySpec copyWith({
    bool? resolved,
    String? resolvedByQuote,
    String? sourceItemId,
  }) =>
      RealEnemySpec(
        id: id,
        label: label,
        fullName: fullName,
        sourceType: sourceType,
        sourceQuote: sourceQuote,
        resolutionKey: resolutionKey,
        causeDetail: causeDetail,
        isBunker: isBunker,
        unitKind: unitKind,
        squadSize: squadSize,
        hp: hp,
        shield: shield,
        attack: attack,
        armor: armor,
        resolved: resolved ?? this.resolved,
        resolvedByQuote: resolvedByQuote ?? this.resolvedByQuote,
        sourceItemId: sourceItemId ?? this.sourceItemId,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'fullName': fullName,
        'sourceType': sourceType,
        'sourceQuote': sourceQuote,
        'resolutionKey': resolutionKey,
        'causeDetail': causeDetail,
        'isBunker': isBunker,
        'unitKind': unitKind.name,
        'squadSize': squadSize,
        'hp': hp,
        'shield': shield,
        'attack': attack,
        'armor': armor,
        'resolved': resolved,
        if (resolvedByQuote != null) 'resolvedByQuote': resolvedByQuote,
        if (sourceItemId != null) 'sourceItemId': sourceItemId,
      };

  static RealEnemySpec? fromJson(Map<String, dynamic> j) {
    final id = j['id']?.toString() ?? '';
    final fullName = j['fullName']?.toString() ?? '';
    final quote = j['sourceQuote']?.toString() ?? '';
    final resKey = j['resolutionKey']?.toString() ?? '';
    if (id.isEmpty || fullName.isEmpty || quote.isEmpty || resKey.isEmpty) {
      return null;
    }
    final kindName = j['unitKind']?.toString() ?? '';
    final unitKind = RtsUnitKind.values
            .where((k) => k.name == kindName)
            .firstOrNull ??
        RtsUnitKind.drone;
    return RealEnemySpec(
      id: id,
      label: j['label']?.toString() ?? BattlefieldArtifacts.shortLabel(fullName, 14),
      fullName: fullName,
      sourceType: j['sourceType']?.toString() ?? 'llm_verified',
      sourceQuote: quote,
      resolutionKey: resKey,
      causeDetail: j['causeDetail']?.toString() ?? '来源原文：$quote',
      isBunker: j['isBunker'] == true,
      unitKind: unitKind,
      squadSize: (j['squadSize'] as num?)?.toInt() ?? 1,
      hp: (j['hp'] as num?)?.toDouble() ?? 180,
      shield: (j['shield'] as num?)?.toDouble() ?? 40,
      attack: (j['attack'] as num?)?.toInt() ?? 16,
      armor: (j['armor'] as num?)?.toInt() ?? 14,
      resolved: j['resolved'] == true,
      resolvedByQuote: j['resolvedByQuote']?.toString(),
      sourceItemId: j['sourceItemId']?.toString(),
    );
  }
}

/// Output of Phase 1 local 0-token real-enemy extraction.
class LocalEnemyExtraction {
  const LocalEnemyExtraction({
    required this.enemies,
    required this.resolvedKeys,
  });

  final List<RealEnemySpec> enemies;
  final Set<String> resolvedKeys;

  List<RealEnemySpec> get activeEnemies =>
      enemies.where((e) => !e.resolved).toList();
}

/// Pure, 0-token local extractor + anti-hallucination verifier for mapping real
/// conversation blockers (`plan` checklists, test/compiler failures, runtime
/// errors, and verified LLM `reasoning`/stdout quotes) to battlefield enemies.
class RtsEnemyExtractor {
  static final RegExp _checklistRx = RegExp(
    r'^\s*(?:[-*+]|\d+\.)\s*\[([ xX✓✔])\]\s+(.+?)\s*$',
    multiLine: true,
  );
  static final RegExp _fileRefRx = RegExp(
    r'([A-Za-z0-9_.\-\\/:]+\.(?:dart|kt|java|ts|tsx|js|jsx|cs|py|rs|go|cpp|c|h|yaml|yml|json|gradle|xml))',
    caseSensitive: false,
  );
  static final RegExp _dartAnalyzeErrRx = RegExp(
    r'^\s*error\s*[•·\-]\s*(.+?)\s*[•·]\s*([^\s:]+:\d+:\d+)',
    caseSensitive: false,
  );
  static final RegExp _compilerErrRx = RegExp(
    r'(?:FAILURE:\s*Build failed|error\s+(?:TS|CS)\d+\s*:|SyntaxError:|TypeError:|CompileError:|:\d+:\d+:\s*Error:|Undefined name|Target of URI doesn)',
    caseSensitive: false,
  );
  static final RegExp _testFailLineRx = RegExp(
    r'(?:\[E\]\s+.+|FAILED\s+[^\s]+|AssertionError|Expected:|Some tests failed|Test failed|FAIL\s+\S+)',
    caseSensitive: false,
  );
  static final RegExp _runtimeErrRx = RegExp(
    r'(?:Unhandled exception|Exception:|Null check operator|RangeError|StateError|TimeoutException|SocketException|Traceback \(most recent call last\)|FATAL)',
    caseSensitive: false,
  );

  static const Set<String> _bannedGenericNames = {
    '敌军',
    '敌人',
    '异常',
    '未知',
    '未知异常',
    '假想敌',
    '靶子',
    '靶堡',
    '错误',
    '问题',
    '阻断',
    'enemy',
    'unknown',
    'error',
    'issue',
    'bug',
    'blocker',
  };

  /// Phase 1 (0-token, <1ms): extracts concrete enemies from `plan` checklists
  /// and failed `tool`/`error` items, then auto-resolves enemies cleared by
  /// subsequent `[x]` checklist entries or passing test/analyze/build commands.
  static LocalEnemyExtraction extractLocalEnemies(
    List<ChatItem> orderedItems, {
    int maxActiveEnemies = 8,
  }) {
    final byResKey = <String, RealEnemySpec>{};
    final resolvedKeys = <String>{};

    void resolveByKey(String resKey, String quote) {
      resolvedKeys.add(resKey);
      final cur = byResKey[resKey];
      if (cur != null && !cur.resolved) {
        byResKey[resKey] = cur.copyWith(
          resolved: true,
          resolvedByQuote: quote,
        );
      }
    }

    void resolveMatching(bool Function(RealEnemySpec e) pred, String quote) {
      final matches = byResKey.values.where((e) => !e.resolved && pred(e)).toList();
      for (final m in matches) {
        resolveByKey(m.resolutionKey, quote);
      }
    }

    for (final it in orderedItems) {
      final combined = _combineItemText(it);
      if (combined.isEmpty) continue;

      // 1. Parse `plan` checklists (both unchecked -> stronghold & checked -> resolved)
      if (it.kind == 'plan') {
        final matches = _checklistRx.allMatches(combined).toList();
        for (final m in matches) {
          final mark = (m.group(1) ?? '').trim().toLowerCase();
          final body = (m.group(2) ?? '').trim();
          if (body.length < 2) continue;
          final norm = _normToken(body);
          final resKey = 'plan:$norm';
          final quote = m.group(0)!.trim();
          if (mark == 'x' || mark == '✓' || mark == '✔') {
            resolveByKey(resKey, quote);
          } else {
            final cleanName = body.replaceAll(RegExp(r'[*`#]+'), '').trim();
            final label = BattlefieldArtifacts.shortLabel(cleanName, 14);
            byResKey[resKey] = RealEnemySpec(
              id: 'plan:${_shortHash(resKey)}',
              label: label,
              fullName: '待攻克任务：$cleanName',
              sourceType: 'plan',
              sourceQuote: quote,
              resolutionKey: resKey,
              causeDetail:
                  '【任务规划据点 · 未完成清单项】\n来源：plan 规划条目\n原文：$quote\n\n当后续规划将其标记为 [x] 时，该据点将自动摧毁结算。',
              isBunker: true,
              unitKind: RtsUnitKind.tank,
              hp: 260,
              shield: 50,
              attack: 0,
              armor: 22,
              sourceItemId: it.id,
            );
          }
        }
        continue;
      }

      // 2. Subsequent PASSING analyze/test/build runs resolve earlier failures!
      final isFail = it.status == 'failed' || it.kind == 'error';
      if (!isFail && it.kind == 'tool') {
        final cmdLower = _extractCommandLine(it).toLowerCase();
        if (cmdLower.isNotEmpty) {
          final fileMatches = _fileRefRx
              .allMatches(cmdLower)
              .map((m) => _basenameLower(m.group(1)!))
              .toSet();
          final isAnalyzePass = cmdLower.contains('analyze') &&
              !combined.toLowerCase().contains('error •');
          final isTestPass = (cmdLower.contains('flutter test') ||
                  cmdLower.contains('dart test') ||
                  cmdLower.contains('pytest') ||
                  cmdLower.contains('npm test')) &&
              !combined.toLowerCase().contains('some tests failed');
          final isBuildPass = cmdLower.contains('assemblerelease') ||
              cmdLower.contains('build apk') ||
              cmdLower.contains('flutter build') ||
              cmdLower.contains('build_apk');

          if (isAnalyzePass) {
            resolveMatching((e) {
              if (e.sourceType != 'compile_error') return false;
              if (fileMatches.isEmpty) return true;
              return fileMatches.any((f) => e.resolutionKey.contains(f));
            }, _extractCommandLine(it));
          }
          if (isTestPass) {
            resolveMatching((e) {
              if (e.sourceType != 'test_fail') return false;
              if (fileMatches.isEmpty) return true;
              return fileMatches.any((f) => e.resolutionKey.contains(f));
            }, _extractCommandLine(it));
          }
          if (isBuildPass) {
            resolveMatching(
              (e) =>
                  e.sourceType == 'compile_error' ||
                  e.resolutionKey.startsWith('build:'),
              _extractCommandLine(it),
            );
          }
        }
        continue;
      }

      // 3. Extract concrete causal enemies from failed tool/error outputs!
      // Prefer real tool `detail` lines first so terse summaries like
      // `text: 'test failed'` don't double-count beside the real `[E]` line.
      if (!isFail) continue;
      final detText = it.detail?.trim() ?? '';
      final primaryBody = detText.isNotEmpty ? detText : combined;
      final lines = primaryBody
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final cmdLine = _extractCommandLine(it);
      var extractedFromItem = 0;

      for (final line in lines) {
        if (extractedFromItem >= 2) break;
        if (line.startsWith(r'$ ')) continue;

        final analyzeMatch = _dartAnalyzeErrRx.firstMatch(line);
        if (analyzeMatch != null) {
          final msg = analyzeMatch.group(1)!.trim();
          final loc = analyzeMatch.group(2)!.trim();
          final fileBase = _basenameLower(loc.split(':').first);
          final resKey = 'compile:$fileBase:${_shortHash(msg)}';
          byResKey[resKey] = RealEnemySpec(
            id: 'fail:${_shortHash(resKey)}',
            label: '编译:${BattlefieldArtifacts.shortLabel(fileBase, 10)}',
            fullName: '编译错误 ($loc): $msg',
            sourceType: 'compile_error',
            sourceQuote: line,
            resolutionKey: resKey,
            causeDetail:
                '【真实编译/静态检查敌军】\n命令：${cmdLine.isEmpty ? "静态检查" : cmdLine}\n原文：$line\n\n当后续分析/构建通过后自动消解。',
            unitKind: RtsUnitKind.tank,
            hp: 210,
            shield: 55,
            attack: 20,
            armor: 18,
            sourceItemId: it.id,
          );
          extractedFromItem++;
          continue;
        }

        if (_testFailLineRx.hasMatch(line)) {
          final cleaned = line
              .replaceFirst(RegExp(r'^\[E\]\s*'), '')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          final fileRef = _fileRefRx.firstMatch(cleaned)?.group(1);
          final fileBase = fileRef != null ? _basenameLower(fileRef) : '';
          final keySeed = fileBase.isNotEmpty ? fileBase : _normToken(cleaned);
          final resKey = 'test:$keySeed';
          final full = fileBase.isNotEmpty
              ? '测试失败 ($fileBase): $cleaned'
              : '测试失败: $cleaned';
          byResKey[resKey] = RealEnemySpec(
            id: 'fail:${_shortHash(resKey)}',
            label: '测试:${BattlefieldArtifacts.shortLabel(fileBase.isNotEmpty ? fileBase : cleaned, 10)}',
            fullName: full,
            sourceType: 'test_fail',
            sourceQuote: line,
            resolutionKey: resKey,
            causeDetail:
                '【真实测试失败敌军】\n命令：${cmdLine.isEmpty ? "测试执行" : cmdLine}\n原文：$line\n\n当后续测试通过后自动消解。',
            unitKind: RtsUnitKind.infantry,
            squadSize: 3,
            hp: 165,
            shield: 36,
            attack: 16,
            armor: 12,
            sourceItemId: it.id,
          );
          extractedFromItem++;
          continue;
        }

        if (_compilerErrRx.hasMatch(line)) {
          final fileRef = _fileRefRx.firstMatch(line)?.group(1);
          final fileBase = fileRef != null ? _basenameLower(fileRef) : '';
          final isBuild = line.toLowerCase().contains('build failed');
          final resKey = isBuild
              ? 'build:${_shortHash(cmdLine.isNotEmpty ? cmdLine : line)}'
              : 'compile:${fileBase.isNotEmpty ? fileBase : _shortHash(line)}';
          byResKey[resKey] = RealEnemySpec(
            id: 'fail:${_shortHash(resKey)}',
            label: isBuild
                ? '构建阻断'
                : '错误:${BattlefieldArtifacts.shortLabel(fileBase.isNotEmpty ? fileBase : line, 10)}',
            fullName: isBuild ? '构建失败: $line' : '编译阻断: $line',
            sourceType: 'compile_error',
            sourceQuote: line,
            resolutionKey: resKey,
            causeDetail:
                '【真实构建/编译阻断】\n命令：${cmdLine.isEmpty ? "构建任务" : cmdLine}\n原文：$line\n\n当后续构建/分析通过后自动消解。',
            isBunker: isBuild,
            unitKind: RtsUnitKind.tank,
            hp: isBuild ? 320 : 210,
            shield: isBuild ? 80 : 48,
            attack: isBuild ? 14 : 18,
            armor: isBuild ? 24 : 16,
            sourceItemId: it.id,
          );
          extractedFromItem++;
          continue;
        }

        if (_runtimeErrRx.hasMatch(line)) {
          final resKey = 'err:${_shortHash(_normToken(line))}';
          byResKey[resKey] = RealEnemySpec(
            id: 'fail:${_shortHash(resKey)}',
            label: '异常:${BattlefieldArtifacts.shortLabel(line, 10)}',
            fullName: '运行时异常: $line',
            sourceType: 'runtime_error',
            sourceQuote: line,
            resolutionKey: resKey,
            causeDetail:
                '【真实运行时异常敌军】\n命令：${cmdLine.isEmpty ? (it.title ?? it.kind) : cmdLine}\n原文：$line',
            unitKind: RtsUnitKind.drone,
            hp: 140,
            shield: 32,
            attack: 14,
            armor: 10,
            sourceItemId: it.id,
          );
          extractedFromItem++;
        }
      }

      // Fallback for a failed command whose output had no standard error line
      if (extractedFromItem == 0) {
        final fallbackQuote = cmdLine.isNotEmpty
            ? cmdLine
            : (lines.isNotEmpty ? lines.first : (it.title ?? it.kind));
        if (fallbackQuote.trim().length >= 3) {
          final resKey = 'err:${_shortHash(_normToken(fallbackQuote))}';
          byResKey[resKey] = RealEnemySpec(
            id: 'fail:${_shortHash(resKey)}',
            label: '阻断:${BattlefieldArtifacts.shortLabel(fallbackQuote, 10)}',
            fullName: '失败命令: $fallbackQuote',
            sourceType: 'runtime_error',
            sourceQuote: fallbackQuote,
            resolutionKey: resKey,
            causeDetail:
                '【真实失败指令阻断】\n原文：$fallbackQuote\n\n未检测到标准堆栈行，按失败命令原文生成因果敌军。',
            unitKind: RtsUnitKind.drone,
            hp: 150,
            shield: 30,
            attack: 14,
            armor: 10,
            sourceItemId: it.id,
          );
        }
      }
    }

    // Prioritize unresolved real enemies first, then cap active count so map stays crisp.
    final active = byResKey.values.where((e) => !e.resolved).toList();
    final resolved = byResKey.values.where((e) => e.resolved).toList();
    final keptActive = active.length > maxActiveEnemies
        ? active.sublist(active.length - maxActiveEnemies)
        : active;
    return LocalEnemyExtraction(
      enemies: [...keptActive, ...resolved],
      resolvedKeys: resolvedKeys,
    );
  }

  /// Strict anti-hallucination verifier for Phase 2 Jarvis LLM candidates.
  /// Discards ANY candidate whose `sourceQuote` is missing, too short, generic,
  /// or NOT a verbatim substring of [sourceDigest].
  static RealEnemySpec? verifyLlmEnemyCandidate(
    Map<String, dynamic> raw,
    String sourceDigest, {
    String itemId = '',
  }) {
    final quote = (raw['sourceQuote'] ?? raw['quote'] ?? '').toString().trim();
    final normQuote = quote.replaceAll(RegExp(r'\s+'), ' ').trim();
    final normDigest = sourceDigest.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normQuote.length < 4) return null;
    if (!normDigest.contains(normQuote)) {
      // Allow case-insensitive match ONLY if exact characters still exist verbatim
      if (!normDigest.toLowerCase().contains(normQuote.toLowerCase())) {
        return null;
      }
    }

    final rawFull = (raw['fullName'] ?? raw['name'] ?? raw['label'] ?? '')
        .toString()
        .trim();
    final rawLabel = (raw['label'] ?? rawFull).toString().trim();
    if (rawFull.length < 2) return null;
    if (_bannedGenericNames.contains(rawFull.toLowerCase()) ||
        _bannedGenericNames.contains(rawLabel.toLowerCase())) {
      return null;
    }

    final kindStr = (raw['kind'] ?? '').toString().toLowerCase().trim();
    final isBunker = kindStr == 'bunker' || kindStr == 'fortress' || kindStr == 'building';
    final unitKind = switch (kindStr) {
      'tank' => RtsUnitKind.tank,
      'infantry' => RtsUnitKind.infantry,
      _ => RtsUnitKind.drone,
    };
    final rawResKey = (raw['resolutionKey'] ?? raw['key'] ?? '').toString().trim();
    final cleanKey = _normToken(rawResKey.isNotEmpty ? rawResKey : rawFull);
    final resKey = 'llm:$cleanKey';
    final idSeed = itemId.isNotEmpty ? '$itemId::$resKey' : resKey;

    return RealEnemySpec(
      id: 'llm:${_shortHash(idSeed)}',
      label: BattlefieldArtifacts.shortLabel(rawLabel, 12),
      fullName: rawFull,
      sourceType: 'llm_verified',
      sourceQuote: quote,
      resolutionKey: resKey,
      causeDetail:
          '【AI 深度提取 · 已通过原文核验】\n阻断/敌军：$rawFull\n原文引证：「$quote」\n消解键：$resKey',
      isBunker: isBunker,
      unitKind: unitKind,
      squadSize: unitKind == RtsUnitKind.infantry ? 2 : 1,
      hp: isBunker ? 240 : (unitKind == RtsUnitKind.tank ? 220 : 145),
      shield: isBunker ? 55 : 35,
      attack: isBunker ? 12 : (unitKind == RtsUnitKind.tank ? 18 : 14),
      armor: isBunker ? 20 : 12,
      sourceItemId: itemId.isNotEmpty ? itemId : null,
    );
  }

  /// Build a compact `<= 300`-token digest (~520 chars) for Phase 2 LLM mining.
  static String buildCompactDigest(List<ChatItem> items, {int maxChars = 520}) {
    final buf = StringBuffer();
    for (final it in items) {
      final raw = _combineItemText(it).trim();
      if (raw.isEmpty) continue;
      final chunk = '[${it.kind}${it.status == 'failed' ? ':FAIL' : ''}] '
          '${raw.replaceAll(RegExp(r'\s+'), ' ')}';
      if (buf.isNotEmpty) buf.write('\n');
      final remain = maxChars - buf.length;
      if (remain <= 20) break;
      buf.write(chunk.length > remain ? chunk.substring(0, remain) : chunk);
    }
    return buf.toString();
  }

  static String _combineItemText(ChatItem it) {
    final parts = <String>[
      if (it.title != null && it.title!.trim().isNotEmpty) it.title!.trim(),
      if (it.text.trim().isNotEmpty) it.text.trim(),
      if (it.detail != null && it.detail!.trim().isNotEmpty) it.detail!.trim(),
    ];
    return parts.join('\n');
  }

  static String _extractCommandLine(ChatItem it) {
    final det = it.detail?.trim() ?? '';
    if (det.isNotEmpty) {
      final first = det
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      if (first.startsWith(r'$ ')) return first.substring(2).trim();
      if (first.isNotEmpty && first.length <= 160) return first;
    }
    final t = it.title?.trim() ?? '';
    if (t.isNotEmpty && t != 'command_execution' && t != 'dynamic_tool') {
      return t;
    }
    return '';
  }

  static String _basenameLower(String raw) {
    final norm = raw.replaceAll('\\', '/').trim().toLowerCase();
    final parts = norm.split('/').where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? norm : parts.last;
  }

  static String _normToken(String raw) => raw
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5._-]+'), '-')
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');

  static String _shortHash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }
}
