import 'dart:math' as math;
import 'dart:ui';
import '../models/codex_models.dart';
import 'battlefield_artifacts.dart';
import 'battlefield_mapper.dart';
import 'battlefield_models.dart';
import 'rts_enemy_extractor.dart';
import 'rts_models.dart';

/// Deterministic PRNG for organic open-map Red Alert placement.
class _RtsRng {
  _RtsRng(int seed) : _s = (seed ^ 0x5f3759df) & 0xffffffff;
  int _s;

  double next() {
    _s = (_s + 0x6d2b79f5) & 0xffffffff;
    var t = _s;
    t = (((t ^ (t >> 15)) * (t | 1)) & 0xffffffff);
    t = (t ^ (t + (((t ^ (t >> 7)) * (t | 61)) & 0xffffffff))) & 0xffffffff;
    return ((t ^ (t >> 14)) & 0x7fffffff) / 0x7fffffff;
  }

  double range(double a, double b) => a + (b - a) * next();
}

/// Semantic mapping result transforming a raw tool/command/item into a
/// clever, human-readable Red Alert 2 entity with zero `pwsh.exe -Co...` noise.
class _OpSemantics {
  const _OpSemantics({
    required this.label,
    required this.canonicalKey,
    required this.unitKind,
    required this.roleDesc,
    this.fullLabel,
    this.preferResourceKind,
  });

  final String label;
  final String? fullLabel;
  final String canonicalKey;
  final RtsUnitKind unitKind;
  final String roleDesc;
  final RtsResourceKind? preferResourceKind;

  String get displayFullLabel =>
      (fullLabel != null && fullLabel!.trim().isNotEmpty) ? fullLabel! : label;
}

class _MergedOp {
  _MergedOp({
    required this.id,
    required this.sem,
    required this.opKind,
    required this.rawCommand,
    required this.detail,
    required this.firstOrder,
    required this.lastOrder,
    required this.primaryTargetPath,
    this.lastItemId,
  });

  final String id;
  final _OpSemantics sem;
  final TacticalOpKind opKind;
  String rawCommand;
  String detail;
  final int firstOrder;
  int lastOrder;
  String? lastItemId;
  int count = 1;
  int additions = 0;
  int deletions = 0;
  bool anyRunning = false;
  bool lastFailed = false;
  int failCount = 0;
  String? primaryTargetPath;
}

class _MergedArtifact {
  _MergedArtifact({
    required this.canonicalKey,
    required this.label,
    required this.fullLabel,
    required this.path,
    required this.tier,
    required this.firstOrder,
    this.lastItemId,
  });

  final String canonicalKey;
  final String label;
  final String fullLabel;
  final String path;
  ArtifactTier tier;
  final int firstOrder;
  String? lastItemId;
  bool isRead = false;
  bool isWrite = false;
  bool anyRunning = false;
  int readHits = 0;
  int writeHits = 0;
  int additions = 0;
  int deletions = 0;
  int lastOrder = 0;
}

/// Compiles VibeHub domain state into a unified **Red Alert 2** open-map RTS
/// world with **strict real-time sync**, **chronological replay timeline**,
/// **clever semantic mapping**, and **zero duplicate/clone entities**.
class RtsBuilder {
  /// Cleverly classify any raw [ChatItem] into a unique Red Alert role & name.
  /// Eliminates ugly repeated `pwsh.exe" -Command '$...` strings!
  static _OpSemantics _classifyOpSemantics(ChatItem it, TacticalOpKind opKind) {
    final raw = _extractCleanCommand(it);
    final lower = raw.toLowerCase();
    final titleLower = (it.title ?? '').toLowerCase();

    // 1. Specific high-value developer operations mapped to iconic RA2 roles!
    if (lower.contains('build_apk') ||
        lower.contains('assemblerelease') ||
        lower.contains('flutter build')) {
      return const _OpSemantics(
        label: '总装 APK 打包',
        canonicalKey: 'cmd:build_apk',
        unitKind: RtsUnitKind.apocalypse,
        roleDesc: '战车工厂重型总装任务',
        preferResourceKind: RtsResourceKind.gemFinal,
      );
    }
    if (lower.contains('adb') && lower.contains('install')) {
      return const _OpSemantics(
        label: '超时空真机部署',
        canonicalKey: 'cmd:adb_install',
        unitKind: RtsUnitKind.chopper,
        roleDesc: '空降安装 APK 到目标设备',
        preferResourceKind: RtsResourceKind.gemFinal,
      );
    }
    if (lower.contains('monkey') || lower.contains('am start')) {
      return const _OpSemantics(
        label: '前线启动检阅',
        canonicalKey: 'cmd:app_launch',
        unitKind: RtsUnitKind.chopper,
        roleDesc: '唤醒客户端进行实机检阅',
      );
    }
    if (lower.contains('apksigner') || lower.contains('jarsigner')) {
      return const _OpSemantics(
        label: '军徽签名认证',
        canonicalKey: 'cmd:sign_apk',
        unitKind: RtsUnitKind.samVehicle,
        roleDesc: '安装包签名与完整性校验',
      );
    }
    if (lower.contains('flutter test') || lower.contains('npm test') || lower.contains('pytest')) {
      return const _OpSemantics(
        label: '实弹演习测试',
        canonicalKey: 'cmd:run_tests',
        unitKind: RtsUnitKind.artillery,
        roleDesc: '自动化测试火力验收',
        preferResourceKind: RtsResourceKind.oreIntermediate,
      );
    }
    if (lower.contains('flutter analyze') || lower.contains('eslint') || lower.contains('tsc')) {
      return const _OpSemantics(
        label: '雷达静态检查',
        canonicalKey: 'cmd:static_analyze',
        unitKind: RtsUnitKind.drone,
        roleDesc: '全线代码规范与类型扫描',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (lower.contains('git commit')) {
      return const _OpSemantics(
        label: '封存代码提交',
        canonicalKey: 'cmd:git_commit',
        unitKind: RtsUnitKind.harvester,
        roleDesc: '将战果装车封存写入版本库',
        preferResourceKind: RtsResourceKind.gemFinal,
      );
    }
    if (lower.contains('git push')) {
      return const _OpSemantics(
        label: '远端战报推送',
        canonicalKey: 'cmd:git_push',
        unitKind: RtsUnitKind.chopper,
        roleDesc: '空运提交至远端仓库',
        preferResourceKind: RtsResourceKind.gemFinal,
      );
    }
    if (lower.contains('git status') || lower.contains('git diff') || lower.contains('git log')) {
      return const _OpSemantics(
        label: '战区态势检视',
        canonicalKey: 'cmd:git_inspect',
        unitKind: RtsUnitKind.drone,
        roleDesc: '查看 Git 变更与分支态势',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (lower.contains('remove-item') || lower.contains('rm ') || lower.contains('del ')) {
      return const _OpSemantics(
        label: '工兵清障排雷',
        canonicalKey: 'cmd:cleanup',
        unitKind: RtsUnitKind.engineer,
        roleDesc: '清理旧文件与废弃产物',
      );
    }
    if (lower.contains('select-string') || lower.contains('grep') || lower.contains('rg ')) {
      return const _OpSemantics(
        label: '情报检索雷达',
        canonicalKey: 'cmd:search_code',
        unitKind: RtsUnitKind.drone,
        roleDesc: '跨文件正则/符号检索',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (lower.contains('get-childitem') || lower.contains('ls ') || lower.contains('dir ')) {
      return const _OpSemantics(
        label: '地形目录测绘',
        canonicalKey: 'cmd:list_dir',
        unitKind: RtsUnitKind.drone,
        roleDesc: '测绘工程目录与文件分布',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }

    // 2. Semantic handling for structured item kinds & file changes
    if (lower.contains('flutter') || lower.contains('gradle') || lower.contains('dart ')) {
      if (lower.contains('analyze')) {
        return const _OpSemantics(
          label: '雷达静态检查',
          canonicalKey: 'cmd:static_analyze',
          unitKind: RtsUnitKind.drone,
          roleDesc: '全线代码规范与类型扫描',
          preferResourceKind: RtsResourceKind.intelBeacon,
        );
      }
      if (lower.contains('test')) {
        return const _OpSemantics(
          label: '实弹演习测试',
          canonicalKey: 'cmd:run_tests',
          unitKind: RtsUnitKind.artillery,
          roleDesc: '自动化测试火力验收',
          preferResourceKind: RtsResourceKind.oreIntermediate,
        );
      }
    }
    if (lower.contains('python') || lower.contains('pytest')) {
      return const _OpSemantics(
        label: '脚本演算兵团',
        canonicalKey: 'cmd:python_exec',
        unitKind: RtsUnitKind.artillery,
        roleDesc: 'Python 自动化脚本执行',
      );
    }
    if (lower.contains('curl ') || lower.contains('ssh ')) {
      return _OpSemantics(
        label: lower.contains('ssh ') ? '远端桥接突击' : '接口信标探测',
        canonicalKey: lower.contains('ssh ') ? 'cmd:ssh_remote' : 'cmd:http_probe',
        unitKind: lower.contains('ssh ') ? RtsUnitKind.chopper : RtsUnitKind.drone,
        roleDesc: lower.contains('ssh ') ? '跨主机远端指令调度' : 'HTTP/API 连通性探测',
        preferResourceKind: lower.contains('ssh ') ? null : RtsResourceKind.intelBeacon,
      );
    }
    if (titleLower.contains('mcp_')) {
      final rawMcp = it.title!.replaceFirst('mcp_', '');
      final shortMcp = BattlefieldArtifacts.shortLabel(rawMcp, 12);
      return _OpSemantics(
        label: '外联:$shortMcp',
        fullLabel: '外联:$rawMcp',
        canonicalKey: 'cmd:mcp:${shortMcp.toLowerCase()}',
        unitKind: RtsUnitKind.drone,
        roleDesc: '外部 MCP 工具协同调度',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (it.kind == 'reasoning') {
      return const _OpSemantics(
        label: '参谋部推演',
        canonicalKey: 'op:reasoning',
        unitKind: RtsUnitKind.drone,
        roleDesc: '模型思考分析与情报推演',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (it.kind == 'plan') {
      return const _OpSemantics(
        label: '作战路线图',
        canonicalKey: 'op:plan',
        unitKind: RtsUnitKind.infantry,
        roleDesc: '步骤分解与任务规划',
      );
    }
    if (it.kind == 'subagent') {
      final rawSub = it.title?.isNotEmpty == true ? it.title! : '特种空降';
      final lbl = BattlefieldArtifacts.shortLabel(rawSub, 12);
      return _OpSemantics(
        label: '空降:$lbl',
        fullLabel: '空降:$rawSub',
        canonicalKey: 'op:subagent:${lbl.toLowerCase()}',
        unitKind: RtsUnitKind.chopper,
        roleDesc: '并行子代理协同作战',
      );
    }

    if (it.changes.isNotEmpty) {
      final first = it.changes.first;
      final rawFile = first.name.isNotEmpty
          ? first.name
          : (first.path.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).lastOrNull ??
              first.path);
      final base = BattlefieldArtifacts.shortLabel(rawFile, 14);
      final totalDiff = it.changes.fold<int>(
        0,
        (acc, c) => acc + c.additions + c.deletions,
      );
      final isHuge = totalDiff >= 80;
      return _OpSemantics(
        label: '改:$base',
        fullLabel: '改:$rawFile',
        canonicalKey: 'edit:${base.toLowerCase()}',
        unitKind: isHuge ? RtsUnitKind.apocalypse : RtsUnitKind.engineer,
        roleDesc: isHuge ? '大规模核心重构施工' : '代码修改焊接施工',
        preferResourceKind: RtsResourceKind.constructionSite,
      );
    }

    if (opKind == TacticalOpKind.read || titleLower.contains('read_file')) {
      final m = RegExp(r'([A-Za-z0-9_.\-]+\.[A-Za-z0-9]+)').firstMatch(raw);
      final rawTarget = m != null ? m.group(1)! : '代码文件';
      final target = m != null ? BattlefieldArtifacts.shortLabel(rawTarget, 14) : '代码文件';
      return _OpSemantics(
        label: '读:$target',
        fullLabel: '读:$rawTarget',
        canonicalKey: 'read:${target.toLowerCase()}',
        unitKind: RtsUnitKind.drone,
        roleDesc: '单文件侦察读取',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }

    if (opKind == TacticalOpKind.write ||
        titleLower.contains('write_file') ||
        titleLower.contains('edit_file')) {
      final m = RegExp(r'([A-Za-z0-9_.\-]+\.[A-Za-z0-9]+)').firstMatch(raw);
      final rawTarget = m != null ? m.group(1)! : '新文件';
      final target = m != null ? BattlefieldArtifacts.shortLabel(rawTarget, 14) : '新文件';
      return _OpSemantics(
        label: '写:$target',
        fullLabel: '写:$rawTarget',
        canonicalKey: 'write:${target.toLowerCase()}',
        unitKind: RtsUnitKind.engineer,
        roleDesc: '创建/修改文件目标',
        preferResourceKind: RtsResourceKind.constructionSite,
      );
    }

    // Guard against tool-output headers accidentally falling through as V3 artillery!
    if (lower.startsWith('[earlier output') ||
        lower.startsWith('earlier output') ||
        lower.startsWith('showing lines') ||
        lower.startsWith('showing ')) {
      return const _OpSemantics(
        label: '档案切片侦察',
        canonicalKey: 'read:output_slice',
        unitKind: RtsUnitKind.drone,
        roleDesc: '读取/查看工具输出切片',
        preferResourceKind: RtsResourceKind.intelBeacon,
      );
    }
    if (lower.startsWith('changed file') ||
        lower.startsWith('applied ') ||
        lower.startsWith('made ') && lower.contains('replacement')) {
      return const _OpSemantics(
        label: '代码差异施工',
        canonicalKey: 'edit:diff_summary',
        unitKind: RtsUnitKind.engineer,
        roleDesc: '代码文件变更与补丁应用',
        preferResourceKind: RtsResourceKind.constructionSite,
      );
    }

    if (opKind == TacticalOpKind.error || it.status == 'failed') {
      final errSrc = strippedOrFallback(it, raw);
      final shortErr = BattlefieldArtifacts.shortLabel(errSrc, 10);
      return _OpSemantics(
        label: shortErr.isNotEmpty ? '排障:$shortErr' : '异常排障单位',
        fullLabel: errSrc.isNotEmpty ? '排障:$errSrc' : '异常排障单位',
        canonicalKey: 'op:error_check:${shortErr.toLowerCase()}',
        unitKind: RtsUnitKind.samVehicle,
        roleDesc: '真实失败/异常触发的排障单位',
      );
    }

    // 3. Fallback: strip pwsh/powershell wrapper noise cleanly!
    final stripped = raw
        .replaceFirst(
          RegExp(r'^(?:"?C:[^"]*pwsh\.exe"?|pwsh(?:\.exe)?|powershell(?:\.exe)?|cmd(?:\.exe)?)\s*(?:-[A-Za-z]+\s+)*', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp("^[\"'\\s]+|[\"'\\s]+\$"), '')
        .trim();
    final fullFallback = stripped.isNotEmpty ? stripped : (it.title ?? '战术指令');
    final short = BattlefieldArtifacts.shortLabel(fullFallback, 12);
    return _OpSemantics(
      label: short,
      fullLabel: fullFallback,
      canonicalKey: 'cmd:misc:${short.toLowerCase()}',
      unitKind: RtsUnitKind.artillery,
      roleDesc: '终端指令执行',
    );
  }

  static String strippedOrFallback(ChatItem it, String raw) {
    final t = (it.title ?? '').trim();
    if (t.isNotEmpty && t != 'command_execution' && t != 'dynamic_tool') {
      return t;
    }
    final cleaned = raw
        .replaceFirst(
          RegExp(r'^(?:"?C:[^"]*pwsh\.exe"?|pwsh(?:\.exe)?|powershell(?:\.exe)?|cmd(?:\.exe)?)\s*(?:-[A-Za-z]+\s+)*', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp("^[\"'\\s]+|[\"'\\s]+\$"), '')
        .trim();
    if (cleaned.isNotEmpty) return cleaned;
    return it.kind == 'error' ? '错误' : '异常';
  }

  static String _extractCleanCommand(ChatItem it) {
    final det = it.detail?.trim() ?? '';
    if (det.isNotEmpty) {
      final first = det
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      if (first.startsWith(r'$ ')) {
        return first.substring(2).trim();
      }
      if (first.isNotEmpty) return first;
    }
    final t = it.title?.trim() ?? '';
    if (t.isNotEmpty && t != 'command_execution' && t != 'dynamic_tool') {
      return t;
    }
    return it.text.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  static String _normalizePathKey(String raw) {
    final norm = raw.trim().replaceAll('\\', '/').toLowerCase();
    final parts = norm.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.length >= 2) {
      return '${parts[parts.length - 2]}/${parts.last}';
    }
    return parts.isEmpty ? norm : parts.last;
  }

  /// Build a strictly synchronized, zero-clone **Red Alert 2 Skirmish World**
  /// for a single conversation with chronological [RtsReplayEvent] timeline.
  static String _fullBaseName(String raw) {
    final norm = raw.trim().replaceAll('\\', '/');
    if (norm.isEmpty) return raw.trim();
    final parts = norm.split('/').where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? norm : parts.last;
  }

  static RtsWorld buildSkirmish({
    required BattleArmy army,
    required ThreadSnapshotData? snapshot,
    List<({String label, ThreadSnapshotData snapshot})> childSnapshots =
        const [],
    BattleArenaSnapshot? prebuiltArena,
    List<RealEnemySpec> verifiedAiEnemies = const [],
  }) {
    final arena = prebuiltArena ??
        BattlefieldArtifacts.buildArena(
          army: army,
          snapshot: snapshot,
          childSnapshots: childSnapshots,
        );

    const bounds = Rect.fromLTWH(0, 0, 1800, 1200);
    final rng = _RtsRng(stableHash32('ra2::${army.key}'));
    final sum = arena.summary;

    final buildings = <RtsEntity>[];
    final units = <RtsEntity>[];
    final resources = <RtsEntity>[];
    final orePatches = <RtsOrePatch>[];
    final roads = <RtsRoad>[];
    final waterBodies = <RtsWaterBody>[];
    final ridges = <RtsRidge>[];
    final trees = <RtsTreeProp>[];
    final replayTimeline = <RtsReplayEvent>[];

    // ---- 1. Deduplicate ALL real items chronologically (strict 1:1 identity!) ----
    final mergedOps = <String, _MergedOp>{};
    final mergedArtifacts = <String, _MergedArtifact>{};
    final orderedItems = <ChatItem>[];
    final seenItemIds = <String>{};

    final sources = <ThreadSnapshotData>[
      if (snapshot != null) snapshot,
      for (final c in childSnapshots) c.snapshot,
    ];
    for (final src in sources) {
      for (final it in src.items) {
        if (!seenItemIds.add(it.id)) continue;
        if (it.kind != 'tool' &&
            it.kind != 'reasoning' &&
            it.kind != 'plan' &&
            it.kind != 'subagent' &&
            it.kind != 'error' &&
            it.changes.isEmpty) {
          continue;
        }
        orderedItems.add(it);
      }
    }

    var stepIdx = 1; // step 0 = HQ Construction Yard deployed!
    var liveRunningCount = 0;
    var failedOpCount = 0;
    final failedCauses = <String>[];
    var totalAdd = 0;
    var totalDel = 0;

    final filePathRx = RegExp(
      r'([A-Za-z]:[\\/][^\s"\x27<>|\r\n]+|/(?:[\w.\-]+/)+[\w.\-]+|(?:[\w.\-]+[\\/])+[\w.\-]+\.[\w]+)',
    );

    for (final it in orderedItems) {
      final opKind = BattlefieldArtifacts.classifyItem(it);
      final sem = _classifyOpSemantics(it, opKind);
      final isRun = it.isRunning;
      final isFail = it.status == 'failed' || it.kind == 'error';
      if (isRun) liveRunningCount++;
      if (isFail) {
        failedOpCount++;
        final cmdRaw = _extractCleanCommand(it)
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final errTitle = (it.title ?? it.kind).trim();
        final isGenericErrTitle = errTitle.isEmpty ||
            errTitle == 'command_execution' ||
            errTitle == 'dynamic_tool' ||
            errTitle == 'tool';
        final cause = cmdRaw.isNotEmpty && (isGenericErrTitle || cmdRaw == errTitle)
            ? (cmdRaw.length > 48 ? '${cmdRaw.substring(0, 48)}…' : cmdRaw)
            : (cmdRaw.isNotEmpty
                ? '$errTitle: ${cmdRaw.length > 48 ? '${cmdRaw.substring(0, 48)}…' : cmdRaw}'
                : errTitle);
        if (failedCauses.length < 12 && !failedCauses.contains(cause)) {
          failedCauses.add(cause);
        }
      }

      // Deduplicate artifacts by normalized path (NEVER duplicate the same file!)
      String? primaryArtKey;
      var itemAdd = 0;
      var itemDel = 0;

      for (final ch in it.changes) {
        itemAdd += ch.additions;
        itemDel += ch.deletions;
        totalAdd += ch.additions;
        totalDel += ch.deletions;
        final fullPath = ch.path.isNotEmpty ? ch.path : ch.name;
        final aKey = _normalizePathKey(fullPath);
        primaryArtKey ??= aKey;
        final tier = BattlefieldArtifacts.classifyArtifactTier(fullPath);
        final art = mergedArtifacts.putIfAbsent(
          aKey,
          () => _MergedArtifact(
            canonicalKey: 'art:$aKey',
            label: BattlefieldArtifacts.shortLabel(
              ch.name.isNotEmpty ? ch.name : fullPath,
              15,
            ),
            fullLabel: _fullBaseName(ch.name.isNotEmpty ? ch.name : fullPath),
            path: fullPath,
            tier: tier,
            firstOrder: stepIdx,
            lastItemId: it.id,
          ),
        );
        art.isWrite = true;
        art.writeHits++;
        art.additions += ch.additions;
        art.deletions += ch.deletions;
        art.lastOrder = stepIdx;
        art.lastItemId = it.id;
        if (tier == ArtifactTier.finalProduct) art.tier = ArtifactTier.finalProduct;
        if (isRun) art.anyRunning = true;
      }

      if (it.changes.isEmpty) {
        final rawCmd = _extractCleanCommand(it);
        final m = filePathRx.firstMatch(rawCmd);
        if (m != null) {
          final p = m.group(1) ?? '';
          // Only treat REAL files (with an extension, not bare dirs like `app`/`vibe-hub`) as artifacts!
          final baseName = p.split(RegExp(r'[\\/]')).last;
          final looksLikeFile = RegExp(r'^[^.\s]+\.[A-Za-z0-9]{1,8}$').hasMatch(baseName) ||
              baseName.toLowerCase() == 'dockerfile' ||
              baseName.toLowerCase() == 'makefile';
          if (looksLikeFile) {
            final aKey = _normalizePathKey(p);
            primaryArtKey ??= aKey;
            final isWrite = opKind == TacticalOpKind.write || opKind == TacticalOpKind.edit;
            final tier = BattlefieldArtifacts.classifyArtifactTier(p);
            final art = mergedArtifacts.putIfAbsent(
              aKey,
              () => _MergedArtifact(
                canonicalKey: 'art:$aKey',
                label: BattlefieldArtifacts.shortLabel(p, 15),
                fullLabel: _fullBaseName(p),
                path: p,
                tier: tier,
                firstOrder: stepIdx,
                lastItemId: it.id,
              ),
            );
            if (isWrite) {
              art.isWrite = true;
              art.writeHits++;
            } else {
              art.isRead = true;
              art.readHits++;
            }
            art.lastOrder = stepIdx;
            art.lastItemId = it.id;
            if (isRun) art.anyRunning = true;
          }
        }
      }

      // Deduplicate repeated operations into a SINGLE unique veteran unit!
      final existing = mergedOps[sem.canonicalKey];
      if (existing != null) {
        existing.count++;
        existing.lastOrder = stepIdx;
        existing.lastItemId = it.id;
        existing.additions += itemAdd;
        existing.deletions += itemDel;
        existing.rawCommand = _extractCleanCommand(it);
        existing.anyRunning = existing.anyRunning || isRun;
        existing.lastFailed = isFail;
        if (isFail) existing.failCount++;
        if (primaryArtKey != null) existing.primaryTargetPath ??= primaryArtKey;
      } else {
        mergedOps[sem.canonicalKey] = _MergedOp(
          id: 'op:${sem.canonicalKey}',
          sem: sem,
          opKind: opKind,
          rawCommand: _extractCleanCommand(it),
          detail: it.detail ?? it.text,
          firstOrder: stepIdx,
          lastOrder: stepIdx,
          lastItemId: it.id,
          primaryTargetPath: primaryArtKey,
        )
          ..additions = itemAdd
          ..deletions = itemDel
          ..anyRunning = isRun
          ..lastFailed = isFail
          ..failCount = isFail ? 1 : 0;
      }

      replayTimeline.add(RtsReplayEvent(
        step: stepIdx,
        entityId: 'op:${sem.canonicalKey}',
        label: sem.label,
        kindLabel: sem.unitKind.label,
        accent: isFail ? const Color(0xFFEF4444) : sem.unitKind.accent,
        failed: isFail,
      ));
      stepIdx++;
    }

    // ---- 2. Determine TRUE Real-Time Sync State (NO fake combat when done!) ----
    final bool isConversationLiveFighting =
        liveRunningCount > 0 || army.isFighting;
    final RtsLiveState liveState;
    if (isConversationLiveFighting) {
      liveState = RtsLiveState.fighting;
    } else if (army.hasPendingPrompt) {
      liveState = RtsLiveState.waiting;
    } else if (failedOpCount > 0) {
      liveState = RtsLiveState.errorAlert;
    } else {
      liveState = RtsLiveState.ceasefire;
    }

    // ---- 3. Organic Open-Map Base Pad with RA2 Perimeter Sandbags/Walls ----
    const baseRect = Rect.fromLTWH(130, 410, 500, 470);
    final basePads = <RtsBasePad>[
      RtsBasePad(
        rect: baseRect,
        accent: army.hostColor,
        biome: BiomeType.oliveBase,
        label: '${army.projectLabel} 基地',
        online: army.stance != ArmyStance.offline,
        drawPerimeterWalls: true,
      ),
    ];

    final hasBattleLab = sum.reasoningOps >= 3 || army.cachedTurns >= 6 || totalAdd >= 80;

    // Realistic Red Alert Power Gauge: healthy surplus unless context window nears exhaustion (>=80%)!
    final ctxUsed = army.cachedContextPct.clamp(5, 99);
    final buildingDrain = 40 + (hasBattleLab ? 20 : 0);
    final powerProduced = ctxUsed >= 85
        ? buildingDrain + 20
        : (ctxUsed >= 75 ? buildingDrain + 60 : 220 + (100 - ctxUsed) * 2 + (army.pinned ? 40 : 0));
    final powerUsed = ctxUsed >= 80
        ? powerProduced + (ctxUsed - 75) * 4
        : math.min(powerProduced - 40, 80 + ctxUsed + mergedOps.length * 2);

    final maxHpBase = 1000.0 + army.powerLevel * 280.0 + army.cachedTurns * 15.0;
    final dmgPenalty = math.min(0.45, failedOpCount * 0.08);
    final hqHp = maxHpBase * (1.0 - dmgPenalty);

    // HQ Construction Yard (step 0 — foundation of every conversation!)
    buildings.add(RtsEntity(
      id: 'bld:hq',
      canonicalKey: 'bld:hq',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.hqYard,
      label: army.title,
      subtitle: '${liveState.label} · ${army.projectLabel}',
      detail: '建造厂：对话「${army.rawTitle}」\n轮次 ${army.cachedTurns} · 唯一操作 ${mergedOps.length} · 原始步数 ${orderedItems.length}\nDiff +$totalAdd / -$totalDel',
      x: 270,
      y: 625,
      radius: 44,
      teamColor: army.hostColor,
      isLiveActive: liveState == RtsLiveState.fighting,
      isCompleted: liveState == RtsLiveState.ceasefire,
      isFailed: failedOpCount > 0,
      spawnOrder: 0,
      pinned: army.pinned,
      hasPendingPrompt: army.hasPendingPrompt,
      showLabel: true,
      labelPriority: 100,
      armyRef: army,
      seed: army.seed,
      stats: RtsStats(
        hp: hqHp,
        maxHp: maxHpBase,
        armor: 48,
        powerDelta: 40,
        rank: (army.powerLevel - 1).clamp(0, 3),
        kills: orderedItems.length,
        additions: totalAdd,
        deletions: totalDel,
      ),
    ));

    // Power Plant = Context Window Headroom!
    buildings.add(RtsEntity(
      id: 'bld:power',
      canonicalKey: 'bld:power',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.powerPlant,
      label: '磁能发电厂',
      subtitle: '上下文已用 $ctxUsed%',
      detail: '上下文剩余越多电力越充沛；低电时雷达罩自动关闭、防御射速降低。',
      x: 195,
      y: 505,
      radius: 30,
      teamColor: army.hostColor,
      isLiveActive: powerProduced >= powerUsed,
      isCompleted: true,
      spawnOrder: 0,
      stats: RtsStats(
        hp: 520,
        maxHp: 520,
        armor: 22,
        powerDelta: powerProduced,
        kills: ctxUsed,
      ),
    ));

    // Radar Dome = Thinking & Search hub (spins ONLY when live active or standby low speed!)
    buildings.add(RtsEntity(
      id: 'bld:radar',
      canonicalKey: 'bld:radar',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.radarDome,
      label: '雷达站',
      subtitle: '推演 ${sum.reasoningOps} · 侦察 ${sum.readOps}',
      detail: '映射思考与检索操作；对话已停火时转入低功耗静默警戒。',
      x: 345,
      y: 485,
      radius: 30,
      teamColor: army.hostColor,
      isLiveActive: liveState == RtsLiveState.fighting && (sum.reasoningOps > 0 || sum.readOps > 0),
      isCompleted: true,
      spawnOrder: math.min(1, math.max(0, stepIdx - 1)),
      showLabel: true,
      labelPriority: 70,
      stats: RtsStats(
        hp: 480,
        maxHp: 480,
        armor: 20,
        range: 340,
        powerDelta: -30,
        kills: sum.reasoningOps + sum.readOps,
      ),
    ));

    // Ore Refinery = Cumulative Artifact / Diff Settlement
    buildings.add(RtsEntity(
      id: 'bld:refinery',
      canonicalKey: 'bld:refinery',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.refinery,
      label: '矿石精炼厂',
      subtitle: '中间 ${sum.intermediateCount} · 最终 ${sum.finalCount}',
      detail: '汇总所有唯一产物与 Diff 收益（+$totalAdd / -$totalDel）。',
      x: 480,
      y: 525,
      radius: 36,
      teamColor: army.hostColor,
      isLiveActive: liveState == RtsLiveState.fighting,
      isCompleted: true,
      spawnOrder: math.min(2, math.max(0, stepIdx - 1)),
      showLabel: true,
      labelPriority: 72,
      stats: RtsStats(
        hp: 760,
        maxHp: 760,
        armor: 32,
        cargo: (sum.intermediateCount * 40 + sum.finalCount * 120 + totalAdd).toDouble(),
        maxCargo: math.max(400, (sum.intermediateCount * 60 + sum.finalCount * 160 + totalAdd + 100)).toDouble(),
        powerDelta: -35,
        kills: mergedArtifacts.length,
        additions: totalAdd,
        deletions: totalDel,
      ),
    ));

    // War Factory = Active Tool Execution Bay
    buildings.add(RtsEntity(
      id: 'bld:factory',
      canonicalKey: 'bld:factory',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.warFactory,
      label: '战车工厂',
      subtitle: '唯一工具 ${mergedOps.length} · 运行中 $liveRunningCount',
      detail: '工具/命令调用时亮灯出车；对话完成后大门闭合待命。',
      x: 485,
      y: 695,
      radius: 38,
      teamColor: army.hostColor,
      isLiveActive: liveRunningCount > 0,
      isCompleted: liveRunningCount == 0,
      spawnOrder: math.min(2, math.max(0, stepIdx - 1)),
      showLabel: true,
      labelPriority: 68,
      stats: RtsStats(
        hp: 820,
        maxHp: 820,
        armor: 36,
        powerDelta: -40,
        kills: mergedOps.length,
      ),
    ));

    // Barracks = Infantry / Plan / Subagent hub
    buildings.add(RtsEntity(
      id: 'bld:barracks',
      canonicalKey: 'bld:barracks',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.barracks,
      label: '兵营',
      subtitle: '计划与特种编队',
      detail: '训练计划路线、工兵与协同子代理单元。',
      x: 205,
      y: 745,
      radius: 30,
      teamColor: army.hostColor,
      isLiveActive: liveRunningCount > 0,
      isCompleted: true,
      spawnOrder: 0,
      stats: RtsStats(
        hp: 540,
        maxHp: 540,
        armor: 24,
        powerDelta: -20,
        kills: army.satellites.length + 1,
      ),
    ));

    // Battle Lab = High-tier reasoning / complex architecture unlock!
    if (hasBattleLab) {
      buildings.add(RtsEntity(
        id: 'bld:lab',
        canonicalKey: 'bld:lab',
        category: RtsEntityCategory.building,
        faction: RtsFaction.allied,
        buildingKind: RtsBuildingKind.battleLab,
        label: '作战实验室',
        subtitle: '高阶推演科技解锁',
        detail: '因本场对话包含深度思考/多轮规划/大规模改动，已解锁高阶科技实验室。',
        x: 345,
        y: 635,
        radius: 26,
        teamColor: const Color(0xFFE879F9),
        isLiveActive: liveState == RtsLiveState.fighting,
        isCompleted: true,
        spawnOrder: math.min(3, math.max(0, stepIdx - 1)),
        showLabel: true,
        labelPriority: 65,
        stats: RtsStats(
          hp: 600,
          maxHp: 600,
          armor: 26,
          powerDelta: -45,
          rank: 2,
          kills: sum.reasoningOps,
        ),
      ));
    }

    // Helipad = Final Deliverables Extraction Pad
    buildings.add(RtsEntity(
      id: 'bld:helipad',
      canonicalKey: 'bld:helipad',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.helipad,
      label: '空军停机坪',
      subtitle: '最终交付 ${sum.finalCount} 件',
      detail: '最终交付产物（APK、核心代码、文档报告）空运停放区。',
      x: 345,
      y: 795,
      radius: 34,
      teamColor: army.hostColor,
      isLiveActive: liveRunningCount > 0,
      isCompleted: true,
      spawnOrder: math.min(3, math.max(0, stepIdx - 1)),
      showLabel: true,
      labelPriority: 66,
      stats: RtsStats(
        hp: 560,
        maxHp: 560,
        armor: 24,
        powerDelta: -20,
        kills: sum.finalCount,
      ),
    ));

    // Sentry Turret & SAM Site (honestly reflect errors / pending prompts!)
    buildings.add(RtsEntity(
      id: 'bld:turret-n',
      canonicalKey: 'bld:turret-n',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.turret,
      label: '哨戒炮',
      subtitle: failedOpCount > 0 ? '拦截异常 $failedOpCount 次' : '阵地安全',
      detail: '监控构建/命令错误；有异常时亮红灯警戒。',
      x: 575,
      y: 445,
      radius: 20,
      teamColor: failedOpCount > 0 ? const Color(0xFFEF4444) : army.hostColor,
      isLiveActive: liveState == RtsLiveState.fighting,
      isFailed: failedOpCount > 0,
      spawnOrder: 0,
      stats: RtsStats(
        hp: 380,
        maxHp: 380,
        armor: 28,
        attack: 36,
        range: 240,
        powerDelta: -15,
        kills: failedOpCount,
      ),
    ));
    buildings.add(RtsEntity(
      id: 'bld:sam-s',
      canonicalKey: 'bld:sam-s',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.samSite,
      label: '防空阵地',
      subtitle: army.hasPendingPrompt ? '待令警戒' : '空域静默',
      detail: '当会话等待你决策/确认时亮起黄色警戒信标。',
      x: 585,
      y: 835,
      radius: 21,
      teamColor: army.hasPendingPrompt ? const Color(0xFFFBBF24) : army.hostColor,
      isLiveActive: army.hasPendingPrompt || liveState == RtsLiveState.fighting,
      hasPendingPrompt: army.hasPendingPrompt,
      spawnOrder: 0,
      stats: RtsStats(
        hp: 400,
        maxHp: 400,
        armor: 30,
        attack: 52,
        range: 270,
        powerDelta: -20,
      ),
    ));

    // ---- 4. Open Terrain: Water, Ridges, Curving Dirt Roads ----
    waterBodies.addAll([
      const RtsWaterBody(center: Offset(1040, 1080), rx: 220, ry: 95, rotation: -0.14),
      const RtsWaterBody(center: Offset(1640, 130), rx: 170, ry: 110, rotation: 0.25),
      const RtsWaterBody(center: Offset(140, 1080), rx: 150, ry: 90, rotation: 0.1),
    ]);
    ridges.addAll([
      const RtsRidge(rect: Rect.fromLTWH(760, 115, 210, 82), seed: 11),
      const RtsRidge(rect: Rect.fromLTWH(1420, 630, 220, 90), seed: 23),
      const RtsRidge(rect: Rect.fromLTWH(690, 935, 190, 74), seed: 37),
    ]);
    roads.addAll([
      const RtsRoad(
        width: 34,
        points: [
          Offset(520, 665),
          Offset(730, 640),
          Offset(980, 580),
          Offset(1240, 520),
          Offset(1460, 420),
        ],
      ),
      const RtsRoad(
        width: 26,
        points: [
          Offset(520, 540),
          Offset(700, 405),
          Offset(930, 315),
          Offset(1230, 285),
        ],
      ),
      const RtsRoad(
        width: 26,
        points: [
          Offset(530, 745),
          Offset(760, 780),
          Offset(1030, 830),
          Offset(1310, 860),
        ],
      ),
    ]);

    // ---- 5. Place STRICTLY UNIQUE Deduplicated Artifacts on the Open Map ----
    final usedPos = <Offset>[for (final b in buildings) b.position];
    Offset pickSpot(double minX, double maxX, double minY, double maxY, double minDist) {
      for (var attempt = 0; attempt < 45; attempt++) {
        final px = rng.range(minX, maxX);
        final py = rng.range(minY, maxY);
        final c = Offset(px, py);
        if (baseRect.inflate(42).contains(c)) continue;
        var ok = true;
        for (final w in waterBodies) {
          final dx = (px - w.center.dx) / (w.rx + 30);
          final dy = (py - w.center.dy) / (w.ry + 30);
          if (dx * dx + dy * dy < 1.0) {
            ok = false;
            break;
          }
        }
        if (!ok) continue;
        for (final p in usedPos) {
          if ((p - c).distance < minDist) {
            ok = false;
            break;
          }
        }
        if (ok) {
          usedPos.add(c);
          return c;
        }
      }
      final fallback = Offset(rng.range(minX, maxX), rng.range(minY, maxY));
      usedPos.add(fallback);
      return fallback;
    }

    final artEntityIdByKey = <String, String>{};
    final sortedArts = mergedArtifacts.values.toList()
      ..sort((a, b) => a.firstOrder.compareTo(b.firstOrder));

    // Take up to 22 most meaningful unique artifacts (never duplicate a file!)
    for (var i = 0; i < sortedArts.length && i < 22; i++) {
      final a = sortedArts[i];
      final RtsResourceKind rk;
      final Offset p;
      if (a.isWrite && a.tier == ArtifactTier.finalProduct) {
        rk = RtsResourceKind.gemFinal;
        p = pickSpot(1200, 1620, 260, 860, 106);
        if (i < 6) orePatches.add(RtsOrePatch(center: p, radius: 58, isGem: true, seed: i + 17));
      } else if (a.isWrite) {
        rk = RtsResourceKind.constructionSite;
        p = pickSpot(760, 1220, 400, 740, 108);
      } else if (a.tier == ArtifactTier.intermediate) {
        rk = RtsResourceKind.oreIntermediate;
        p = pickSpot(720, 1220, 580, 940, 102);
        if (i < 6) orePatches.add(RtsOrePatch(center: p, radius: 56, isGem: false, seed: i + 5));
      } else {
        rk = RtsResourceKind.intelBeacon;
        p = pickSpot(720, 1440, 180, 440, 108);
      }

      final eId = 'art:${a.canonicalKey}';
      artEntityIdByKey[a.canonicalKey.replaceFirst('art:', '')] = eId;
      final val = 260.0 + (a.readHits + a.writeHits) * 80.0 + a.additions * 3.0;
      final isDone = !a.anyRunning && !isConversationLiveFighting;
      final buildProg = rk == RtsResourceKind.constructionSite
          ? (a.anyRunning ? 0.52 : 1.0)
          : 1.0;

      resources.add(RtsEntity(
        id: eId,
        canonicalKey: a.canonicalKey,
        category: RtsEntityCategory.resource,
        faction: rk == RtsResourceKind.oreIntermediate
            ? RtsFaction.neutral
            : RtsFaction.objective,
        resourceKind: rk,
        label: a.label,
        fullName: a.fullLabel,
        filePath: a.path,
        sourceId: a.lastItemId,
        subtitle: '读${a.readHits} · 写${a.writeHits} · +${a.additions}/-${a.deletions}',
        detail: '${a.path}\n读取 ${a.readHits} 次 · 写入 ${a.writeHits} 次\n代码差异 +${a.additions}/-${a.deletions}',
        x: p.dx,
        y: p.dy,
        radius: rk == RtsResourceKind.gemFinal ? 25 : 23,
        teamColor: rk.accent,
        isLiveActive: a.anyRunning,
        isCompleted: isDone,
        stackCount: a.readHits + a.writeHits,
        spawnOrder: a.firstOrder,
        isFinal: rk == RtsResourceKind.gemFinal,
        showLabel: i < 8 || a.anyRunning || rk == RtsResourceKind.gemFinal,
        labelPriority: a.anyRunning ? 85 : (rk == RtsResourceKind.gemFinal ? 66 : 42),
        stats: RtsStats(
          hp: val * buildProg,
          maxHp: val,
          armor: 18,
          cargo: val,
          maxCargo: val,
          buildProgress: buildProg,
          kills: a.readHits + a.writeHits,
          additions: a.additions,
          deletions: a.deletions,
        ),
      ));
    }

    // Ensure at least one objective ore/gem spot exists on an empty conversation
    if (resources.isEmpty) {
      final p = const Offset(980, 560);
      orePatches.add(const RtsOrePatch(center: Offset(980, 560), radius: 64, isGem: false, seed: 1));
      resources.add(RtsEntity(
        id: 'art:empty-field',
        canonicalKey: 'art:empty-field',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.neutral,
        resourceKind: RtsResourceKind.oreIntermediate,
        label: '待开发矿区',
        subtitle: '尚无文件或产物',
        x: p.dx,
        y: p.dy,
        radius: 24,
        teamColor: const Color(0xFFFBBF24),
        isCompleted: true,
        spawnOrder: 0,
        stats: RtsStats(hp: 300, maxHp: 300, cargo: 300, maxCargo: 300),
      ));
    }

    // Extract REAL causal enemies from `plan` checklists, test/compiler/runtime
    // failures, and verified Jarvis LLM quotes — replacing dummy targets!
    final localExtraction = RtsEnemyExtractor.extractLocalEnemies(orderedItems);
    final mergedRealEnemies = <RealEnemySpec>[];
    final seenEnemyResKeys = <String>{};
    for (final e in localExtraction.activeEnemies) {
      if (seenEnemyResKeys.add(e.resolutionKey)) {
        mergedRealEnemies.add(e);
      }
    }
    for (final aiE in verifiedAiEnemies) {
      if (aiE.resolved || localExtraction.resolvedKeys.contains(aiE.resolutionKey)) {
        continue;
      }
      if (seenEnemyResKeys.add(aiE.resolutionKey)) {
        mergedRealEnemies.add(aiE);
      }
    }
    final hasRealEnemies = mergedRealEnemies.isNotEmpty;
    final hasCombatUnits = mergedOps.values.any((op) =>
        op.sem.unitKind == RtsUnitKind.artillery ||
        op.sem.unitKind == RtsUnitKind.samVehicle ||
        op.sem.unitKind == RtsUnitKind.tank ||
        op.sem.unitKind == RtsUnitKind.apocalypse ||
        op.lastFailed);
    String? hostileTargetId;

    if (hasRealEnemies) {
      final bunkerSpecs = mergedRealEnemies.where((e) => e.isBunker).toList();
      final mobileSpecs = mergedRealEnemies.where((e) => !e.isBunker).toList();
      final primaryAnchor = pickSpot(1310, 1590, 410, 740, 108);
      final isLiveBattle =
          liveState == RtsLiveState.fighting || isConversationLiveFighting;

      // Spawn real checklist / build-blocker strongholds as objective bunkers
      for (var bi = 0; bi < bunkerSpecs.length; bi++) {
        final spec = bunkerSpecs[bi];
        final bp = bi == 0
            ? primaryAnchor
            : pickSpot(1250, 1640, 260, 880, 104);
        final resId = 'tgt:${spec.id}';
        hostileTargetId ??= resId;
        resources.add(RtsEntity(
          id: resId,
          canonicalKey: 'tgt:${army.key}:${spec.resolutionKey}',
          category: RtsEntityCategory.resource,
          faction: RtsFaction.objective,
          resourceKind: RtsResourceKind.hostileTarget,
          label: spec.label,
          fullName: spec.fullName,
          sourceId: spec.sourceItemId,
          resolutionKey: spec.resolutionKey,
          sourceQuote: spec.sourceQuote,
          enemySourceType: spec.sourceType,
          subtitle: '原文：${BattlefieldArtifacts.shortLabel(spec.sourceQuote, 22)}',
          detail: spec.causeDetail,
          x: bp.dx,
          y: bp.dy,
          radius: 27,
          teamColor: spec.sourceType == 'plan'
              ? const Color(0xFFF59E0B)
              : const Color(0xFFEF4444),
          isLiveActive: isLiveBattle,
          isFailed: spec.sourceType != 'plan',
          isCompleted: false,
          spawnOrder: 0,
          showLabel: true,
          labelPriority: spec.sourceType == 'plan' ? 84 : 94,
          stats: RtsStats(
            hp: spec.hp,
            maxHp: spec.hp,
            shield: spec.shield,
            maxShield: spec.shield,
            armor: spec.armor,
            kills: 1,
          ),
        ));
      }

      // Spawn real named causal mobile enemies (test failures, compiler errors,
      // LLM-verified blockers) ONLY during live combat — zero mobile enemies
      // spawn to harass completed/ceasefire conversations!
      if (isLiveBattle) {
        for (var mi = 0; mi < mobileSpecs.length; mi++) {
          final spec = mobileSpecs[mi];
          final ang = -math.pi * 0.72 + mi * 0.92;
          final dist = 74.0 + (mi % 2) * 34.0;
          final ex = (primaryAnchor.dx + math.cos(ang) * dist).clamp(680.0, 1700.0);
          final ey = (primaryAnchor.dy + math.sin(ang) * (dist * 0.85)).clamp(160.0, 1040.0);
          final enemyId = 'enemy:${spec.id}';
          // Only point artillery/tanks at a bunker if one exists; otherwise aim
          // directly at the first real causal enemy unit!
          hostileTargetId ??= enemyId;
          units.add(RtsEntity(
            id: enemyId,
            canonicalKey: 'enemy:real:${army.key}:${spec.resolutionKey}',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.enemy,
            unitKind: spec.unitKind,
            label: spec.label,
            fullName: spec.fullName,
            sourceId: spec.sourceItemId,
            resolutionKey: spec.resolutionKey,
            sourceQuote: spec.sourceQuote,
            enemySourceType: spec.sourceType,
            subtitle: '原文：${BattlefieldArtifacts.shortLabel(spec.sourceQuote, 22)}',
            detail: spec.causeDetail,
            x: ex,
            y: ey,
            heading: math.atan2(560 - ey, 720 - ex),
            turretAngle: math.atan2(560 - ey, 720 - ex),
            radius: spec.unitKind == RtsUnitKind.tank ? 17 : 13,
            teamColor: spec.sourceType == 'llm_verified'
                ? const Color(0xFFF97316)
                : const Color(0xFFEF4444),
            order: RtsOrderKind.attack,
            defaultOrder: RtsOrderKind.attack,
            patrolCenterX: primaryAnchor.dx,
            patrolCenterY: primaryAnchor.dy,
            patrolRadius: 96,
            isLiveActive: true,
            isCompleted: false,
            showLabel: true,
            labelPriority: spec.sourceType == 'llm_verified' ? 92 : 90,
            squadSize: spec.squadSize,
            deployProgress: 0.35,
            seed: stableHash32('enemy:real:${army.key}:${spec.id}'),
            stats: RtsStats(
              hp: spec.hp,
              maxHp: spec.hp,
              shield: spec.shield,
              maxShield: spec.shield,
              armor: spec.armor,
              attack: spec.attack,
              range: spec.unitKind == RtsUnitKind.tank ? 210 : 165,
              speed: spec.unitKind == RtsUnitKind.drone ? 88 : 54,
              fireRate: spec.unitKind == RtsUnitKind.tank ? 2.0 : 1.55,
            ),
          ));
        }
      }
    } else if (hasCombatUnits || failedOpCount > 0) {
      hostileTargetId = 'tgt:firing-range';
      final tp = pickSpot(1320, 1620, 420, 740, 110);
      final causeSummary = failedCauses.isEmpty
          ? '累计发生 $failedOpCount 次失败/异常。'
          : '触发因果依据（共 $failedOpCount 次真实失败/异常，列出前 ${failedCauses.length} 条）：\n${[for (var idx = 0; idx < failedCauses.length; idx++) '${idx + 1}. ${failedCauses[idx]}'].join('\n')}';
      resources.add(RtsEntity(
        id: hostileTargetId,
        canonicalKey: 'tgt:firing-range',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.objective,
        resourceKind: RtsResourceKind.hostileTarget,
        label: failedOpCount > 0 ? '异常告警堡垒 ($failedOpCount)' : '实弹演习靶堡',
        fullName: failedOpCount > 0 ? '异常告警堡垒（累计 $failedOpCount 次失败）' : '实弹演习靶堡',
        subtitle: failedOpCount > 0
            ? '由 $failedOpCount 次真实失败触发${failedCauses.isNotEmpty ? ' · ${BattlefieldArtifacts.shortLabel(failedCauses.first, 22)}' : ''}'
            : '测试与构建验证目标',
        detail: failedOpCount > 0
            ? '$causeSummary\n\n按真实失败次数强化堡垒护盾并伴随护卫编队，主力炮火与防空单位正在锁定压制。'
            : '无真实失败/未完清单项时保留的演习验证靶堡（不会攻击己方代码文件）。',
        x: tp.dx,
        y: tp.dy,
        radius: 28,
        teamColor: const Color(0xFFEF4444),
        isLiveActive: liveState == RtsLiveState.fighting,
        isFailed: failedOpCount > 0,
        isCompleted: failedOpCount == 0 && !isConversationLiveFighting,
        spawnOrder: 0,
        showLabel: true,
        labelPriority: failedOpCount > 0 ? 92 : 64,
        stats: RtsStats(
          hp: failedOpCount > 0 ? 380.0 + failedOpCount * 110.0 : 480.0,
          maxHp: failedOpCount > 0 ? 380.0 + failedOpCount * 110.0 : 480.0,
          shield: failedOpCount > 0 ? 80.0 + failedOpCount * 25.0 : 0.0,
          maxShield: failedOpCount > 0 ? 80.0 + failedOpCount * 25.0 : 0.0,
          armor: failedOpCount > 0 ? (28 + failedOpCount * 4).clamp(28, 48) : 36,
          kills: failedOpCount,
        ),
      ));

      // Fallback escort defenders only when failedOpCount > 0 without specific extracted lines
      if (failedOpCount > 0 &&
          (liveState == RtsLiveState.fighting || isConversationLiveFighting)) {
        final escorts = <({RtsUnitKind kind, String label, int squad, double hp, double shield, int atk})>[
          (
            kind: RtsUnitKind.drone,
            label: '异常警戒无人机',
            squad: 1,
            hp: 110 + failedOpCount * 18.0,
            shield: 36 + failedOpCount * 8.0,
            atk: 14,
          ),
          if (failedOpCount >= 3)
            (
              kind: RtsUnitKind.infantry,
              label: '异常突击班',
              squad: 3,
              hp: 135 + failedOpCount * 16.0,
              shield: 24 + failedOpCount * 6.0,
              atk: 16,
            ),
          if (failedOpCount >= 5)
            (
              kind: RtsUnitKind.tank,
              label: '异常磁暴坦克',
              squad: 1,
              hp: 260 + failedOpCount * 22.0,
              shield: 65 + failedOpCount * 10.0,
              atk: 26,
            ),
        ];
        for (var k = 0; k < escorts.length; k++) {
          final eSpec = escorts[k];
          final specificCause = failedCauses.isNotEmpty
              ? failedCauses[k % failedCauses.length]
              : '未记录具体错误明细（累计失败 $failedOpCount 次）';
          final ang = -math.pi * 0.65 + k * 1.15;
          final ex = (tp.dx + math.cos(ang) * 76.0).clamp(660.0, 1710.0);
          final ey = (tp.dy + math.sin(ang) * 62.0).clamp(150.0, 1060.0);
          units.add(RtsEntity(
            id: 'enemy:escort-$k',
            canonicalKey: 'enemy:escort:${army.key}:$k',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.enemy,
            unitKind: eSpec.kind,
            label: eSpec.label,
            subtitle: '因果：${BattlefieldArtifacts.shortLabel(specificCause, 24)}',
            detail: '【敌方异常威胁 · 生成依据】\n因本对话发生真实失败/异常（累计 $failedOpCount 次）而生成，用于可视化待解决的错误阻力：\n• $specificCause\n\n完整失败清单：\n${failedCauses.map((c) => '• $c').join('\n')}',
            x: ex,
            y: ey,
            heading: math.atan2(560 - ey, 720 - ex),
            turretAngle: math.atan2(560 - ey, 720 - ex),
            radius: eSpec.kind == RtsUnitKind.tank ? 17 : 13,
            teamColor: const Color(0xFFEF4444),
            order: liveState == RtsLiveState.fighting
                ? RtsOrderKind.attack
                : RtsOrderKind.patrol,
            defaultOrder: liveState == RtsLiveState.fighting
                ? RtsOrderKind.attack
                : RtsOrderKind.patrol,
            patrolCenterX: tp.dx,
            patrolCenterY: tp.dy,
            patrolRadius: 92,
            isLiveActive: liveState == RtsLiveState.fighting,
            isCompleted: liveState != RtsLiveState.fighting,
            showLabel: true,
            labelPriority: 88,
            squadSize: eSpec.squad,
            deployProgress: 0.35,
            seed: stableHash32('enemy:escort:${army.key}:$k'),
            stats: RtsStats(
              hp: eSpec.hp,
              maxHp: eSpec.hp,
              shield: eSpec.shield,
              maxShield: eSpec.shield,
              armor: eSpec.kind == RtsUnitKind.tank ? 22 : 10,
              attack: eSpec.atk,
              range: eSpec.kind == RtsUnitKind.tank ? 210 : 165,
              speed: eSpec.kind == RtsUnitKind.drone ? 88 : 54,
              fireRate: eSpec.kind == RtsUnitKind.tank ? 2.0 : 1.55,
            ),
          ));
        }
      }
    }

    // ---- 6. Place Lively Expanded Squads (unstack repeated ops into real sibling units!) ----
    final sortedOps = mergedOps.values.toList()
      ..sort((a, b) => a.firstOrder.compareTo(b.firstOrder));
    var mergedDuplicateCount = 0;
    const maxUnitsPerOp = 6;
    const maxTotalSkirmishUnits = 48;

    for (var i = 0; i < sortedOps.length && i < 20; i++) {
      final op = sortedOps[i];
      if (units.length >= maxTotalSkirmishUnits) {
        mergedDuplicateCount += op.count;
        continue;
      }

      // Semantically match unit class to the RIGHT target type!
      // - Combat/Test/Error units -> Red Hostile Target (NEVER our own code files!)
      // - Engineers / Edit units -> Construction Site (welding, NOT shooting!)
      // - Recon Drones -> Intel Beacons (blue scan pings, NOT shooting!)
      // - Harvesters -> Ore/Gem Mines (gathering, NOT shooting!)
      String? targetId;
      final kind = op.sem.unitKind;
      final isReasoningOp = op.sem.canonicalKey == 'op:reasoning';
      final isEditOp = op.sem.preferResourceKind == RtsResourceKind.constructionSite ||
          kind == RtsUnitKind.engineer;
      final isReconOp = isReasoningOp || kind == RtsUnitKind.drone;
      final isHarvestOp = kind == RtsUnitKind.harvester;

      if (isEditOp) {
        targetId = (op.primaryTargetPath != null ? artEntityIdByKey[op.primaryTargetPath!] : null) ??
            resources
                .where((r) =>
                    r.resourceKind == RtsResourceKind.constructionSite ||
                    r.resourceKind == RtsResourceKind.gemFinal)
                .map((r) => r.id)
                .firstOrNull;
      } else if (isReconOp) {
        targetId = (op.primaryTargetPath != null ? artEntityIdByKey[op.primaryTargetPath!] : null) ??
            resources
                .where((r) => r.resourceKind == RtsResourceKind.intelBeacon)
                .map((r) => r.id)
                .firstOrNull;
      } else if (isHarvestOp) {
        targetId = resources
                .where((r) =>
                    r.resourceKind == RtsResourceKind.gemFinal ||
                    r.resourceKind == RtsResourceKind.oreIntermediate)
                .map((r) => r.id)
                .firstOrNull;
      } else {
        targetId = hostileTargetId ??
            resources
                .where((r) => r.resourceKind == RtsResourceKind.hostileTarget)
                .map((r) => r.id)
                .firstOrNull;
      }

      final targetEnt = targetId != null
          ? resources.where((r) => r.id == targetId).firstOrNull
          : null;

      // Expand repeated identical ops into a lively multi-unit wing/platoon!
      // Only fold excess beyond `maxUnitsPerOp` (or global cap) into the lead unit.
      final remainingSlots = maxTotalSkirmishUnits - units.length;
      final expandCount = math.min(
        math.min(op.count, maxUnitsPerOp),
        remainingSlots,
      );
      final overflowCount = op.count - expandCount;
      if (overflowCount > 0) mergedDuplicateCount += overflowCount;

      final isFightingNow =
          liveState == RtsLiveState.fighting || isConversationLiveFighting;
      final squadActive = op.anyRunning || isFightingNow;

      final activeOrder = switch (kind) {
        RtsUnitKind.harvester => RtsOrderKind.harvest,
        RtsUnitKind.engineer => RtsOrderKind.repair,
        RtsUnitKind.drone => RtsOrderKind.recon,
        RtsUnitKind.chopper =>
          hostileTargetId != null ? RtsOrderKind.attack : RtsOrderKind.patrol,
        RtsUnitKind.infantry =>
          hostileTargetId != null ? RtsOrderKind.attack : RtsOrderKind.guard,
        RtsUnitKind.mcv => RtsOrderKind.guard,
        _ => isReasoningOp
            ? RtsOrderKind.recon
            : (isEditOp && !isFightingNow
                ? RtsOrderKind.repair
                : (targetEnt?.resourceKind == RtsResourceKind.hostileTarget ||
                        (isFightingNow && hostileTargetId != null)
                    ? RtsOrderKind.attack
                    : (isEditOp ? RtsOrderKind.repair : RtsOrderKind.guard))),
      };

      final baseHp = switch (op.sem.unitKind) {
        RtsUnitKind.apocalypse || RtsUnitKind.mcv => 520.0,
        RtsUnitKind.tank || RtsUnitKind.harvester => 320.0,
        RtsUnitKind.artillery || RtsUnitKind.chopper => 240.0,
        _ => 150.0,
      };
      final rank = op.count >= 6
          ? 3
          : op.count >= 3
              ? 2
              : op.count >= 2
                  ? 1
                  : 0;

      // Combined-arms Red Alert tactical arcs (replaces static left-side columns!)
      final Offset basePos;
      if (op.anyRunning && targetEnt != null) {
        final ang = (i * 1.15) % (math.pi * 2);
        basePos = Offset(
          (targetEnt.x + math.cos(ang) * 95).clamp(660, 1650),
          (targetEnt.y + math.sin(ang) * 76).clamp(180, 1020),
        );
      } else {
        final ringJitter = (i % 3) * 26.0;
        switch (kind) {
          case RtsUnitKind.engineer:
            // Combat medics hug MCV in inner repair ring
            final ang = -math.pi * 0.78 + (i * 0.85) % (math.pi * 1.56);
            basePos = Offset(
              (865.0 + math.cos(ang) * (68.0 + ringJitter * 0.5)).clamp(650.0, 1280.0),
              (585.0 + math.sin(ang) * (64.0 + ringJitter * 0.45)).clamp(240.0, 940.0),
            );
          case RtsUnitKind.artillery:
            // Rear fire-support battery shelling east across frontline
            final lane = (i % 4) - 1.5;
            basePos = Offset(
              745.0 + (i % 2) * 38.0,
              (585.0 + lane * 96.0).clamp(260.0, 900.0),
            );
          case RtsUnitKind.tank:
          case RtsUnitKind.apocalypse:
            // Mid armored spearhead arc facing eastern threat
            final ang = -0.85 + ((i % 5) / 4.0) * 1.70;
            basePos = Offset(
              (960.0 + math.cos(ang) * (88.0 + ringJitter)).clamp(760.0, 1340.0),
              (575.0 + math.sin(ang) * (150.0 + ringJitter * 0.6)).clamp(240.0, 920.0),
            );
          case RtsUnitKind.infantry:
            // Frontline assault screen shielding artillery & MCV
            final ang = -1.0 + ((i % 6) / 5.0) * 2.0;
            basePos = Offset(
              (1035.0 + math.cos(ang) * (96.0 + ringJitter)).clamp(840.0, 1460.0),
              (575.0 + math.sin(ang) * (168.0 + ringJitter * 0.5)).clamp(220.0, 940.0),
            );
          case RtsUnitKind.samVehicle:
            // Upper & lower anti-air flank batteries
            final isTop = i.isEven;
            basePos = Offset(
              950.0 + (i % 3) * 44.0,
              isTop ? 360.0 : 805.0,
            );
          case RtsUnitKind.harvester:
            // Southern ore logistics lane
            basePos = Offset(
              835.0 + (i % 3) * 72.0,
              745.0 + (i % 2) * 42.0,
            );
          case RtsUnitKind.drone:
          case RtsUnitKind.chopper:
            // Wide airborne flanking & EMP recon orbit
            final ang = (i * 1.27) % (math.pi * 2);
            basePos = Offset(
              (1070.0 + math.cos(ang) * (175.0 + ringJitter)).clamp(670.0, 1660.0),
              (565.0 + math.sin(ang) * (152.0 + ringJitter * 0.7)).clamp(175.0, 985.0),
            );
          default:
            final ang = (i * 1.08) % (math.pi * 2);
            basePos = Offset(
              (915.0 + math.cos(ang) * (96.0 + ringJitter)).clamp(660.0, 1480.0),
              (585.0 + math.sin(ang) * (88.0 + ringJitter)).clamp(220.0, 940.0),
            );
        }
      }

      for (var k = 0; k < expandCount; k++) {
        final isLead = k == 0;
        final leadOverflowStack = isLead && overflowCount > 0 ? overflowCount + 1 : 1;
        // Spread sibling units in a crisp echelon/chevron arc so zero overlap!
        final fanAngle = ((i * 0.7) + (k - (expandCount - 1) * 0.5) * 0.92);
        final fanDist = isLead
            ? 0.0
            : (op.sem.unitKind.isAir ? 42.0 + (k ~/ 3) * 24.0 : 36.0 + (k ~/ 3) * 22.0);
        final pos = Offset(
          (basePos.dx + math.cos(fanAngle) * fanDist).clamp(640.0, 1710.0),
          (basePos.dy + math.sin(fanAngle) * fanDist * 0.85).clamp(140.0, 1080.0),
        );

        final maxHp = baseHp + (leadOverflowStack - 1) * 55.0 + op.additions * 1.2;
        final hp = op.lastFailed ? maxHp * 0.62 : maxHp;
        final aim = targetEnt != null
            ? math.atan2(targetEnt.y - pos.dy, targetEnt.x - pos.dx)
            : 0.0;
        final squadTag = expandCount > 1 ? ' · 编队 ${k + 1}/$expandCount' : '';
        final displayLabel = isLead && overflowCount > 0
            ? '${op.sem.label} +$overflowCount'
            : op.sem.label;
        final fullDisplayLabel = isLead && overflowCount > 0
            ? '${op.sem.displayFullLabel} +$overflowCount'
            : op.sem.displayFullLabel;
        final statusSuffix = op.anyRunning
            ? ' · 正在执行'
            : (squadActive ? ' · 协同作战' : ' · 已驻防');
        final effectiveAttack = (op.sem.unitKind == RtsUnitKind.harvester ||
                op.sem.unitKind == RtsUnitKind.engineer ||
                op.sem.unitKind == RtsUnitKind.mcv)
            ? 0
            : (isReasoningOp ? 8 + rank * 4 : 28 + rank * 14);
        final effectiveRange = switch (op.sem.unitKind) {
          RtsUnitKind.artillery => 300.0,
          RtsUnitKind.samVehicle => 250.0,
          _ => op.sem.unitKind.isAir ? 195.0 : 175.0,
        };
        final effectiveFireRate = op.sem.unitKind == RtsUnitKind.artillery
            ? 2.1
            : (isReasoningOp ? 1.85 : 1.25);

        units.add(RtsEntity(
          id: isLead ? op.id : '${op.id}#$k',
          canonicalKey: isLead ? op.sem.canonicalKey : '${op.sem.canonicalKey}#$k',
          category: RtsEntityCategory.unit,
          faction: RtsFaction.allied,
          unitKind: op.sem.unitKind,
          label: displayLabel,
          fullName: fullDisplayLabel,
          sourceId: op.lastItemId,
          subtitle: '${op.sem.roleDesc}$squadTag$statusSuffix',
          detail: '最新指令：${op.rawCommand}\n累计执行：${op.count} 次（已展开 $expandCount 个实装单位${overflowCount > 0 ? '，领队折叠 +$overflowCount 次' : ''}）${op.failCount > 0 ? '（失败 ${op.failCount} 次）' : ''}\n${op.detail.length > 180 ? '${op.detail.substring(0, 180)}…' : op.detail}',
          x: pos.dx,
          y: pos.dy,
          heading: aim,
          turretAngle: aim,
          radius: op.sem.unitKind == RtsUnitKind.apocalypse ? 18 : 15,
          teamColor: op.lastFailed ? const Color(0xFFEF4444) : army.hostColor,
          homeEntityId: op.sem.unitKind.isAir
              ? 'bld:helipad'
              : (op.sem.unitKind == RtsUnitKind.harvester ? 'bld:refinery' : 'bld:factory'),
          targetEntityId: targetId,
          order: squadActive ? activeOrder : RtsOrderKind.idle,
          defaultOrder: activeOrder,
          patrolCenterX: pos.dx,
          patrolCenterY: pos.dy,
          patrolRadius: 68,
          isLiveActive: squadActive,
          isCompleted: !squadActive,
          isFailed: op.lastFailed,
          stackCount: isLead ? (overflowCount > 0 ? overflowCount + 1 : 1) : 1,
          spawnOrder: op.firstOrder,
          showLabel: isLead && (op.anyRunning || op.count >= 2 || op.lastFailed || i < 6),
          labelPriority: isLead ? (op.anyRunning ? 96 : (op.lastFailed ? 84 : 50)) : 20,
          seed: stableHash32('${op.sem.canonicalKey}::$k'),
          stats: RtsStats(
            hp: hp,
            maxHp: maxHp,
            armor: 14 + rank * 8,
            attack: effectiveAttack,
            range: effectiveRange,
            speed: op.sem.unitKind.isAir ? 112 : 64,
            ammo: 40 + op.count * 4,
            maxAmmo: 40 + op.count * 4,
            cargo: op.sem.unitKind == RtsUnitKind.harvester ? 120 : 0,
            maxCargo: op.sem.unitKind == RtsUnitKind.harvester ? 160 : 0,
            rank: isLead ? rank : (rank > 0 ? rank - 1 : 0),
            kills: isLead ? op.count : 1,
            additions: isLead ? op.additions : 0,
            deletions: isLead ? op.deletions : 0,
            fireRate: effectiveFireRate,
          ),
        ));
      }
    }

    // If a conversation has zero snapshot items yet, put its single unique MCV lead unit!
    if (units.isEmpty) {
      units.add(RtsEntity(
        id: 'unit:lead-mcv',
        canonicalKey: 'legion:${army.key}',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.fromUnitClass(army.unitClass),
        label: army.title,
        fullName: army.rawTitle.trim().isNotEmpty ? army.rawTitle.trim() : army.title,
        subtitle: '${army.unitClass.className} · ${liveState.label}',
        detail: '当前对话暂无可解析的操作明细，点击进入对话或等待同步。',
        x: 690,
        y: 625,
        radius: 18,
        teamColor: army.hostColor,
        homeEntityId: 'bld:hq',
        order: liveState == RtsLiveState.fighting ? RtsOrderKind.patrol : RtsOrderKind.idle,
        defaultOrder: RtsOrderKind.patrol,
        isLiveActive: liveState == RtsLiveState.fighting,
        isCompleted: liveState == RtsLiveState.ceasefire,
        spawnOrder: 0,
        armyRef: army,
        showLabel: true,
        labelPriority: 90,
        stats: RtsStats(
          hp: 400 + army.powerLevel * 80.0,
          maxHp: 400 + army.powerLevel * 80.0,
          armor: 32,
          attack: 48,
          range: 180,
          speed: 62,
          rank: (army.powerLevel - 1).clamp(0, 3),
          kills: army.cachedTools,
        ),
      ));
    }

    // Organic pine groves around edges
    for (var i = 0; i < 62; i++) {
      final p = pickSpot(55, 1745, 65, 1140, 42);
      if ((p - const Offset(520, 650)).distance < 210) continue;
      trees.add(RtsTreeProp(
        x: p.dx,
        y: p.dy,
        scale: rng.range(0.85, 1.45),
        seed: i,
      ));
    }

    final totalCredits = 1000 +
        sum.intermediateCount * 100 +
        sum.finalCount * 350 +
        totalAdd * 4;

    final world = RtsWorld(
      isSkirmish: true,
      title: army.title,
      bounds: bounds,
      terrainSignature: Object.hash(army.key, mergedOps.length, mergedArtifacts.length),
      biome: BiomeType.oliveBase,
      liveState: liveState,
      buildings: buildings,
      units: units,
      resources: resources,
      basePads: basePads,
      roads: roads,
      waterBodies: waterBodies,
      ridges: ridges,
      orePatches: orePatches,
      trees: trees,
      powerProduced: powerProduced,
      powerUsed: powerUsed,
      credits: totalCredits,
      replayTimeline: replayTimeline,
      focusArmy: army,
      arenaSnapshot: arena,
      mergedOpCount: mergedDuplicateCount,
      totalProjectCount: 1,
      totalLegionCount: 1,
      activeRunningCount: liveRunningCount,
      failedCount: failedOpCount,
    );
    world.phaseByArmyKey[army.key] = inferConversationPhase(army, snapshot);
    return world;
  }

  /// Build the **Global Unified Red Alert Theater** where EVERY project is a
  /// unique base complex and EVERY canonical conversation is STRICTLY ONE unique
  /// unit (no duplicate cloned escort units!).
  static RtsWorld buildTheater(BattleWorldSnapshot snapshot) {
    final rng = _RtsRng(snapshot.terrainSignature ^ 0x2468ace);
    final buildings = <RtsEntity>[];
    final units = <RtsEntity>[];
    final resources = <RtsEntity>[];
    final basePads = <RtsBasePad>[];
    final roads = <RtsRoad>[];
    final waterBodies = <RtsWaterBody>[];
    final ridges = <RtsRidge>[];
    final orePatches = <RtsOrePatch>[];
    final trees = <RtsTreeProp>[];

    final bounds = snapshot.worldBounds.inflate(140);
    var powerProduced = 0;
    var powerUsed = 0;
    var totalCredits = 0;
    var liveFightingCount = 0;
    var waitingCount = 0;

    final hqByTownId = <String, String>{};

    for (final island in snapshot.islands) {
      final islandTowns = snapshot.towns
          .where((t) => t.islandId == island.id)
          .toList()
        ..sort((a, b) => b.armyCount.compareTo(a.armyCount));

      waterBodies.add(RtsWaterBody(
        center: Offset(island.bounds.left + 95, island.bounds.bottom - 95),
        rx: 110,
        ry: 64,
        rotation: -0.2,
      ));
      ridges.add(RtsRidge(
        rect: Rect.fromLTWH(island.bounds.right - 210, island.bounds.top + 60, 160, 62),
        seed: stableHash32(island.id),
      ));

      for (var i = 0; i + 1 < islandTowns.length && i < 16; i++) {
        final a = Offset(islandTowns[i].x, islandTowns[i].y);
        final b = Offset(islandTowns[i + 1].x, islandTowns[i + 1].y);
        final mid = Offset(
          (a.dx + b.dx) * 0.5 + rng.range(-40, 40),
          (a.dy + b.dy) * 0.5 + rng.range(-40, 40),
        );
        roads.add(RtsRoad(points: [a, mid, b], width: 22));
      }

      for (final town in islandTowns) {
        final isMajor = town.armyCount >= 6 || town.activeCount > 0 || town.pinned;
        final padW = math.min(town.bayRect.width * 0.88, isMajor ? 280.0 : 185.0);
        final padH = math.min(town.bayRect.height * 0.84, isMajor ? 210.0 : 145.0);
        final cx = town.bayRect.center.dx;
        final cy = town.bayRect.center.dy;
        basePads.add(RtsBasePad(
          rect: Rect.fromCenter(center: Offset(cx, cy), width: padW, height: padH),
          accent: town.accent,
          biome: town.biome,
          label: town.label,
          online: island.online,
          drawPerimeterWalls: isMajor,
        ));

        final hqId = 'hq:${town.id}';
        hqByTownId[town.id] = hqId;
        final maxHp = 1000.0 + town.armyCount * 45.0;
        buildings.add(RtsEntity(
          id: hqId,
          canonicalKey: 'base:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.hqYard,
          label: town.label,
          subtitle: '集团军基地 · ${town.armyCount} 个唯一对话',
          detail: '项目集团军：${town.label}\n活跃激战 ${town.activeCount} · 未读 ${town.unreadCount}',
          x: cx - 18,
          y: cy - 6,
          radius: 34,
          teamColor: town.accent,
          isLiveActive: town.activeCount > 0,
          isCompleted: town.activeCount == 0,
          pinned: town.pinned,
          showLabel: true,
          labelPriority: town.activeCount > 0 ? 96 : (town.armyCount >= 5 ? 78 : 52),
          townRef: town,
          seed: stableHash32(town.id),
          stats: RtsStats(
            hp: maxHp,
            maxHp: maxHp,
            armor: 45,
            powerDelta: 60 + town.armyCount * 4,
            rank: (town.armyCount ~/ 12).clamp(0, 3),
            kills: town.armyCount,
          ),
        ));
        powerProduced += 80 + town.armyCount * 5;
        powerUsed += 20 + town.activeCount * 18 + town.armyCount * 2;
        totalCredits += town.armyCount * 180;

        if (isMajor) {
          buildings.add(RtsEntity(
            id: 'rad:${town.id}',
            canonicalKey: 'rad:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.radarDome,
            label: '${town.label} 雷达',
          fullName: '${town.displayFullLabel} 雷达',
            subtitle: '战区态势监控',
            x: cx - padW * 0.28,
            y: cy - padH * 0.24,
            radius: 21,
            teamColor: town.accent,
            isLiveActive: town.activeCount > 0,
            isCompleted: true,
            townRef: town,
            stats: RtsStats(hp: 420, maxHp: 420, armor: 18, range: 240, powerDelta: -15),
          ));
        }
      }

      for (var i = 0; i < 16; i++) {
        final onEdge = i % 4;
        final tx = onEdge == 0
            ? island.bounds.left + rng.range(18, 65)
            : (onEdge == 1
                ? island.bounds.right - rng.range(18, 65)
                : rng.range(island.bounds.left + 40, island.bounds.right - 40));
        final ty = onEdge == 2
            ? island.bounds.top + rng.range(18, 65)
            : (onEdge == 3
                ? island.bounds.bottom - rng.range(18, 65)
                : rng.range(island.bounds.top + 40, island.bounds.bottom - 40));
        trees.add(RtsTreeProp(x: tx, y: ty, scale: rng.range(0.85, 1.35), seed: i));
      }
    }

    // STRICTLY 1 UNIQUE ENTITY per canonical conversation (ZERO cloned escorts!)
    for (final army in snapshot.armies) {
      final isLive = army.stance == ArmyStance.fighting;
      final isWait = army.hasPendingPrompt || army.stance == ArmyStance.waiting;
      if (isLive) liveFightingCount++;
      if (isWait) waitingCount++;

      final baseKind = RtsUnitKind.fromUnitClass(army.unitClass);
      final leadKind = army.powerLevel >= 4 && baseKind == RtsUnitKind.tank
          ? RtsUnitKind.apocalypse
          : baseKind;

      final leadHp = 220.0 + army.powerLevel * 85.0 + army.cachedTurns * 8.0;
      final leadAtk = 28 + army.powerLevel * 12 + army.cachedTools ~/ 3;

      units.add(RtsEntity(
        id: 'army:${army.key}',
        canonicalKey: 'legion:${army.key}',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: leadKind,
        label: army.title,
        subtitle: '${army.projectLabel} · ${army.stance.label}',
        detail: '${army.rawTitle}\n兵种 ${army.unitClass.className} · 绑定子任务 ${army.satellites.length}\n战果 ${army.cachedTools} · +${army.cachedDiffAdd}/-${army.cachedDiffDel}',
        x: army.x,
        y: army.y,
        radius: isLive || isWait ? 16 : 13,
        teamColor: army.hostColor,
        homeEntityId: hqByTownId[army.townId],
        order: isLive
            ? RtsOrderKind.patrol
            : (isWait ? RtsOrderKind.guard : RtsOrderKind.idle),
        defaultOrder: isLive ? RtsOrderKind.patrol : RtsOrderKind.idle,
        patrolCenterX: army.x,
        patrolCenterY: army.y,
        patrolRadius: isLive ? 82 : 36,
        isLiveActive: isLive,
        isCompleted: !isLive && !isWait,
        isFailed: army.stance == ArmyStance.offline,
        pinned: army.pinned,
        unread: army.unread,
        hasPendingPrompt: isWait,
        showLabel: isLive || isWait || army.pinned || army.unread || army.powerLevel >= 3,
        labelPriority: isLive ? 94 : (isWait ? 88 : (army.unread ? 76 : (army.pinned ? 68 : 28))),
        armyRef: army,
        // Visual richness of wrapped T3/Codex children without cloning entity identities!
        squadSize: (1 + army.satellites.length).clamp(1, 5),
        seed: army.seed,
        stats: RtsStats(
          hp: leadHp,
          maxHp: leadHp,
          armor: 16 + army.powerLevel * 6,
          attack: leadAtk,
          range: leadKind.isAir ? 155 : 135,
          speed: leadKind.isAir ? 78 : 52,
          ammo: 60,
          maxAmmo: 60,
          rank: (army.powerLevel - 1).clamp(0, 3),
          kills: army.cachedTools + army.cachedTurns,
          additions: army.cachedDiffAdd,
          deletions: army.cachedDiffDel,
        ),
      ));
    }

    final liveState = liveFightingCount > 0
        ? RtsLiveState.fighting
        : (waitingCount > 0 ? RtsLiveState.waiting : RtsLiveState.ceasefire);

    return RtsWorld(
      isSkirmish: false,
      title: '全局战区',
      bounds: bounds,
      terrainSignature: snapshot.terrainSignature,
      biome: BiomeType.oliveBase,
      liveState: liveState,
      buildings: buildings,
      units: units,
      resources: resources,
      basePads: basePads,
      roads: roads,
      waterBodies: waterBodies,
      ridges: ridges,
      orePatches: orePatches,
      trees: trees,
      powerProduced: math.max(100, powerProduced),
      powerUsed: powerUsed,
      credits: totalCredits,
      deduplicatedCount: snapshot.stats.deduplicatedCount,
      totalProjectCount: snapshot.stats.towns,
      totalLegionCount: snapshot.stats.armies,
      activeRunningCount: liveFightingCount,
    );
  }

  /// Build **ONE GIGANTIC, ULTRA-SPACIOUS UNIFIED RED ALERT WORLD** containing
  /// every Host continent, coastal ocean bay (`navalYard` + `destroyer` +
  /// `submarine`), walled Project base complex, non-overlapping exterior
  /// staging lanes for EVERY canonical conversation unit (`>= 64px` spacing,
  /// NEVER overlapping HQ pads even for 330+ threads!), clean Prim's MST
  /// supply roads, and ore/gem fields.
  static RtsWorld buildUnifiedWorld(
    BattleWorldSnapshot snapshot, {
    Map<String, ThreadSnapshotData>? loadedSnapshots,
    String? focusedArmyKey,
    Set<String>? expandedArmyKeys,
  }) {
    final rng = _RtsRng(snapshot.terrainSignature ^ 0x9e3779b9);
    final buildings = <RtsEntity>[];
    final units = <RtsEntity>[];
    final resources = <RtsEntity>[];
    final basePads = <RtsBasePad>[];
    final roads = <RtsRoad>[];
    final waterBodies = <RtsWaterBody>[];
    final ridges = <RtsRidge>[];
    final orePatches = <RtsOrePatch>[];
    final trees = <RtsTreeProp>[];

    var powerProduced = 0;
    var powerUsed = 0;
    var totalCredits = 0;
    var liveFightingCount = 0;
    var waitingCount = 0;
    var failedCount = 0;

    final hqByTownId = <String, String>{};
    final armyByKey = <String, List<BattleArmy>>{};
    for (final army in snapshot.armies) {
      (armyByKey[army.townId] ??= <BattleArmy>[]).add(army);
    }

    const hostGap = 2190.0;
    const sectorGapX = 666.0;
    const sectorGapY = 612.0;
    const unitStepX = 498.0;
    const unitStepY = 404.0;

    var hostCursorX = 260.0;
    var maxWorldY = 1400.0;

    for (final island in snapshot.islands) {
      final islandTowns = snapshot.towns
          .where((t) => t.islandId == island.id)
          .toList()
        ..sort((a, b) => b.armyCount.compareTo(a.armyCount));
      if (islandTowns.isEmpty) continue;

      // 1. Measure non-overlapping sector footprint for EVERY project base
      final sectors = <({
        BattleTown town,
        List<BattleArmy> armies,
        bool isMajor,
        double padW,
        double padH,
        int unitCols,
        int unitRows,
        double width,
        double height,
      })>[];

      for (final town in islandTowns) {
        final list = armyByKey[town.id] ?? const <BattleArmy>[];
        final isMajor = list.length >= 6 || town.activeCount > 0 || town.pinned;
        final padW = isMajor ? 460.0 : 320.0;
        final padH = isMajor ? 330.0 : 250.0;
        final n = list.length;
        final unitCols = n == 0
            ? 0
            : math.max(4, math.min(20, math.sqrt(n * 1.35).ceil()));
        final unitRows = n == 0 ? 0 : (n / unitCols).ceil();
        final stagingW = unitCols * unitStepX;
        final stagingH = unitRows == 0 ? 0.0 : (90.0 + unitRows * unitStepY);
        final sectorW = math.max(padW + 200.0, stagingW + 120.0);
        final sectorH = padH + stagingH + 100.0;
        sectors.add((
          town: town,
          armies: list,
          isMajor: isMajor,
          padW: padW,
          padH: padH,
          unitCols: unitCols,
          unitRows: unitRows,
          width: sectorW,
          height: sectorH,
        ));
      }

      // 2. Shelf-pack project sectors cleanly with generous margins
      final totalArea = sectors.fold<double>(
        0.0,
        (acc, s) => acc + (s.width + sectorGapX) * (s.height + sectorGapY),
      );
      final targetRowWidth = math.max(
        sectors.first.width + 640.0,
        math.sqrt(totalArea) * 1.22,
      );

      final placedPadCenters = <Offset>[];
      var sx = hostCursorX;
      var sy = 260.0;
      var rowH = 0.0;
      var hostMaxX = hostCursorX;
      var hostMaxY = 260.0;

      for (var sIdx = 0; sIdx < sectors.length; sIdx++) {
        final sec = sectors[sIdx];
        if (sx > hostCursorX && sx + sec.width > hostCursorX + targetRowWidth) {
          sx = hostCursorX;
          sy += rowH + sectorGapY;
          rowH = 0.0;
        }

        final sectorLeft = sx;
        final sectorTop = sy;
        final padRect = Rect.fromLTWH(
          sectorLeft + (sec.width - sec.padW) * 0.5,
          sectorTop,
          sec.padW,
          sec.padH,
        );
        final town = sec.town;
        placedPadCenters.add(padRect.center);

        // Coastal ocean bay + Naval Yard + naval fleet for the host's main base!
        if (sIdx == 0) {
          final bayCenter = Offset(padRect.left - 245, padRect.center.dy);
          waterBodies.add(RtsWaterBody(
            center: bayCenter,
            rx: 205,
            ry: 145,
            rotation: -0.06,
          ));
          final dockX = bayCenter.dx + 125;
          final dockY = bayCenter.dy;
          buildings.add(RtsEntity(
            id: 'bld:naval:${town.id}',
            canonicalKey: 'naval:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.navalYard,
            label: '${town.label} 海军船坞',
            fullName: '${town.displayFullLabel} 海军船坞',
            subtitle: '沿海舰队基地 · ${island.displayFullLabel}',
            detail: '为「${island.displayFullLabel}」提供宙斯盾驱逐舰与攻击潜艇支援。',
            x: dockX,
            y: dockY,
            radius: 36,
            teamColor: const Color(0xFF0EA5E9),
            isLiveActive: island.online,
            isCompleted: true,
            showLabel: true,
            labelPriority: 74,
            townRef: town,
            stats: RtsStats(hp: 860, maxHp: 860, armor: 34, powerDelta: -30),
          ));
          units.add(RtsEntity(
            id: 'unit:destroyer:${island.id}',
            canonicalKey: 'navy:destroyer:${island.id}',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: RtsUnitKind.destroyer,
            label: '${island.label} 驱逐舰',
            fullName: '${island.displayFullLabel} 驱逐舰',
            subtitle: '海空防御舰 · 巡航待命',
            x: bayCenter.dx - 28,
            y: bayCenter.dy - 34,
            radius: 19,
            teamColor: const Color(0xFF0EA5E9),
            homeEntityId: 'bld:naval:${town.id}',
            order: town.activeCount > 0 ? RtsOrderKind.patrol : RtsOrderKind.idle,
            defaultOrder: RtsOrderKind.patrol,
            patrolCenterX: bayCenter.dx - 28,
            patrolCenterY: bayCenter.dy - 10,
            patrolRadius: 72,
            isLiveActive: town.activeCount > 0,
            isCompleted: town.activeCount == 0,
            showLabel: true,
            labelPriority: 64,
            stats: RtsStats(
              hp: 640,
              maxHp: 640,
              armor: 34,
              attack: 68,
              range: 290,
              speed: 54,
              fireRate: 1.5,
            ),
          ));
          units.add(RtsEntity(
            id: 'unit:sub:${island.id}',
            canonicalKey: 'navy:sub:${island.id}',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: RtsUnitKind.submarine,
            label: '${island.label} 潜艇',
            fullName: '${island.displayFullLabel} 潜艇',
            subtitle: '隐身潜航警戒',
            x: bayCenter.dx - 46,
            y: bayCenter.dy + 42,
            radius: 16,
            teamColor: const Color(0xFF0284C7),
            homeEntityId: 'bld:naval:${town.id}',
            order: town.activeCount > 0 ? RtsOrderKind.patrol : RtsOrderKind.idle,
            defaultOrder: RtsOrderKind.patrol,
            patrolCenterX: bayCenter.dx - 40,
            patrolCenterY: bayCenter.dy + 34,
            patrolRadius: 58,
            isLiveActive: town.activeCount > 0,
            isCompleted: town.activeCount == 0,
            stats: RtsStats(
              hp: 460,
              maxHp: 460,
              armor: 26,
              attack: 58,
              range: 230,
              speed: 58,
              fireRate: 1.7,
            ),
          ));
        }

        // Base concrete pad with Red Alert 2 perimeter walls
        basePads.add(RtsBasePad(
          rect: padRect,
          accent: town.accent,
          biome: town.biome,
          label: town.label,
          online: island.online,
          drawPerimeterWalls: true,
        ));

        final cx = padRect.center.dx;
        final cy = padRect.center.dy;
        final pw = padRect.width;
        final ph = padRect.height;

        final hqId = 'hq:${town.id}';
        hqByTownId[town.id] = hqId;
        final maxHp = 1100.0 + sec.armies.length * 42.0;
        buildings.add(RtsEntity(
          id: hqId,
          canonicalKey: 'base:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.hqYard,
          label: town.label,
          fullName: town.displayFullLabel,
          subtitle: '集团军基地 · ${sec.armies.length} 唯一对话',
          detail: '主机：${island.displayFullLabel}\n项目集团军：${town.displayFullLabel}\n活跃激战 ${town.activeCount} · 未读 ${town.unreadCount}',
          x: cx - pw * 0.14,
          y: cy,
          radius: sec.isMajor ? 38 : 32,
          teamColor: town.accent,
          isLiveActive: town.activeCount > 0,
          isCompleted: town.activeCount == 0,
          pinned: town.pinned,
          showLabel: true,
          labelPriority: town.activeCount > 0 ? 98 : (sec.armies.length >= 6 ? 86 : 62),
          townRef: town,
          seed: stableHash32(town.id),
          stats: RtsStats(
            hp: maxHp,
            maxHp: maxHp,
            armor: 46,
            powerDelta: 80 + sec.armies.length * 3,
            rank: (sec.armies.length ~/ 12).clamp(0, 3),
            kills: sec.armies.length,
          ),
        ));

        // Base support buildings cleanly spaced inside the walled pad
        buildings.add(RtsEntity(
          id: 'pwr:${town.id}',
          canonicalKey: 'pwr:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.powerPlant,
          label: '${town.label} 电厂',
          fullName: '${town.displayFullLabel} 电厂',
          subtitle: '基地电力保障',
          x: cx - pw * 0.34,
          y: cy - ph * 0.28,
          radius: sec.isMajor ? 26 : 22,
          teamColor: town.accent,
          isLiveActive: island.online,
          isCompleted: true,
          townRef: town,
          stats: RtsStats(hp: 520, maxHp: 520, armor: 22, powerDelta: 160),
        ));

        buildings.add(RtsEntity(
          id: 'rad:${town.id}',
          canonicalKey: 'rad:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.radarDome,
          label: '${town.label} 雷达',
          fullName: '${town.displayFullLabel} 雷达',
          subtitle: '态势雷达监控',
          x: cx + pw * 0.04,
          y: cy - ph * 0.30,
          radius: sec.isMajor ? 25 : 21,
          teamColor: town.accent,
          isLiveActive: town.activeCount > 0,
          isCompleted: true,
          townRef: town,
          stats: RtsStats(hp: 460, maxHp: 460, armor: 20, range: 280, powerDelta: -25),
        ));

        if (sec.isMajor) {
          buildings.add(RtsEntity(
            id: 'ref:${town.id}',
            canonicalKey: 'ref:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.refinery,
            label: '${town.label} 矿厂',
            fullName: '${town.displayFullLabel} 矿厂',
            subtitle: '产物与收益精炼',
            x: cx + pw * 0.30,
            y: cy - ph * 0.26,
            radius: 30,
            teamColor: town.accent,
            isLiveActive: town.activeCount > 0,
            isCompleted: true,
            townRef: town,
            stats: RtsStats(hp: 760, maxHp: 760, armor: 30, cargo: 240, maxCargo: 500, powerDelta: -30),
          ));
          buildings.add(RtsEntity(
            id: 'fac:${town.id}',
            canonicalKey: 'fac:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.warFactory,
            label: '${town.label} 战车厂',
            fullName: '${town.displayFullLabel} 战车厂',
            subtitle: '重甲与工具出车',
            x: cx + pw * 0.28,
            y: cy + ph * 0.22,
            radius: 32,
            teamColor: town.accent,
            isLiveActive: town.activeCount > 0,
            isCompleted: town.activeCount == 0,
            townRef: town,
            stats: RtsStats(hp: 820, maxHp: 820, armor: 34, powerDelta: -35),
          ));
          buildings.add(RtsEntity(
            id: 'bar:${town.id}',
            canonicalKey: 'bar:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.barracks,
            label: '${town.label} 兵营',
            fullName: '${town.displayFullLabel} 兵营',
            subtitle: '兵力集结部署',
            x: cx - pw * 0.32,
            y: cy + ph * 0.26,
            radius: 25,
            teamColor: town.accent,
            isLiveActive: town.activeCount > 0,
            isCompleted: true,
            townRef: town,
            stats: RtsStats(hp: 540, maxHp: 540, armor: 24, powerDelta: -20),
          ));
          buildings.add(RtsEntity(
            id: 'hlp:${town.id}',
            canonicalKey: 'hlp:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.helipad,
            label: '${town.label} 停机坪',
            fullName: '${town.displayFullLabel} 停机坪',
            subtitle: '空军起降补给',
            x: cx + pw * 0.01,
            y: cy + ph * 0.28,
            radius: 27,
            teamColor: town.accent,
            isLiveActive: town.activeCount > 0,
            isCompleted: true,
            townRef: town,
            stats: RtsStats(hp: 560, maxHp: 560, armor: 24, powerDelta: -20),
          ));
          if (sec.armies.length >= 12 || town.activeCount > 0) {
            buildings.add(RtsEntity(
              id: 'lab:${town.id}',
              canonicalKey: 'lab:${town.id}',
              category: RtsEntityCategory.building,
              faction: RtsFaction.allied,
              buildingKind: RtsBuildingKind.battleLab,
              label: '${town.label} 实验室',
              fullName: '${town.displayFullLabel} 实验室',
              subtitle: '高阶科技解锁',
              x: cx + pw * 0.14,
              y: cy + ph * 0.02,
              radius: 24,
              teamColor: const Color(0xFFE879F9),
              isLiveActive: town.activeCount > 0,
              isCompleted: true,
              townRef: town,
              stats: RtsStats(hp: 620, maxHp: 620, armor: 26, powerDelta: -40),
            ));
          }
          // Eastern ore field for major bases
          final orePos = Offset(padRect.right + 108, padRect.center.dy - 12);
          orePatches.add(RtsOrePatch(
            center: orePos,
            radius: 54,
            isGem: sIdx == 0,
            seed: sIdx * 17 + 3,
          ));
          resources.add(RtsEntity(
            id: 'ore:${town.id}',
            canonicalKey: 'ore:${town.id}',
            category: RtsEntityCategory.resource,
            faction: RtsFaction.neutral,
            resourceKind: sIdx == 0
                ? RtsResourceKind.gemFinal
                : RtsResourceKind.oreIntermediate,
            label: sIdx == 0 ? '${town.label} 金矿' : '${town.label} 矿脉',
            fullName: sIdx == 0 ? '${town.displayFullLabel} 金矿' : '${town.displayFullLabel} 矿脉',
            townRef: town,
            subtitle: '基地资源补给区',
            x: orePos.dx,
            y: orePos.dy,
            radius: 24,
            teamColor: sIdx == 0 ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
            isCompleted: true,
            stats: RtsStats(hp: 800, maxHp: 800, cargo: 600, maxCargo: 800),
          ));
        }

        // Corner defensive turret & SAM
        buildings.add(RtsEntity(
          id: 'tur:${town.id}',
          canonicalKey: 'tur:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.turret,
          label: '${town.label} 哨戒炮',
          fullName: '${town.displayFullLabel} 哨戒炮',
          townRef: town,
          subtitle: '基地防卫',
          x: padRect.right - 22,
          y: padRect.top + 22,
          radius: 17,
          teamColor: town.accent,
          isLiveActive: town.activeCount > 0,
          isCompleted: true,
          stats: RtsStats(hp: 380, maxHp: 380, armor: 28, attack: 36, range: 240, powerDelta: -15),
        ));
        buildings.add(RtsEntity(
          id: 'sam:${town.id}',
          canonicalKey: 'sam:${town.id}',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.samSite,
          label: '${town.label} 防空',
          fullName: '${town.displayFullLabel} 防空',
          townRef: town,
          subtitle: '空域警戒',
          x: padRect.right - 22,
          y: padRect.bottom - 22,
          radius: 18,
          teamColor: town.accent,
          isLiveActive: town.activeCount > 0,
          isCompleted: true,
          stats: RtsStats(hp: 400, maxHp: 400, armor: 30, attack: 50, range: 265, powerDelta: -18),
        ));

        powerProduced += 240 + sec.armies.length * 4;
        powerUsed += 75 + town.activeCount * 16 + sec.armies.length * 2;
        totalCredits += sec.armies.length * 200;

        // 3. Place EVERY canonical conversation unit strictly OUTSIDE the walled base pad!
        final gridOriginX = sectorLeft +
            (sec.width - (sec.unitCols * unitStepX)) * 0.5 +
            unitStepX * 0.5;
        final gridOriginY = padRect.bottom + 82.0;

        for (var uIdx = 0; uIdx < sec.armies.length; uIdx++) {
          final army = sec.armies[uIdx];
          final isLive = army.stance == ArmyStance.fighting;
          final isWait = army.hasPendingPrompt || army.stance == ArmyStance.waiting;
          if (isLive) liveFightingCount++;
          if (isWait) waitingCount++;
          if (army.stance == ArmyStance.offline) failedCount++;

          final col = uIdx % sec.unitCols;
          final row = uIdx ~/ sec.unitCols;
          final ux = gridOriginX + col * unitStepX;
          final uy = gridOriginY + row * unitStepY;

          final baseKind = RtsUnitKind.fromUnitClass(army.unitClass);
          final leadKind = army.powerLevel >= 4 && baseKind == RtsUnitKind.tank
              ? RtsUnitKind.apocalypse
              : baseKind;
          final leadHp = 220.0 + army.powerLevel * 85.0 + army.cachedTurns * 8.0;
          final leadAtk = 28 + army.powerLevel * 12 + army.cachedTools ~/ 3;

          units.add(RtsEntity(
            id: 'army:${army.key}',
            canonicalKey: 'legion:${army.key}',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: leadKind,
            label: army.title,
            fullName: army.rawTitle.trim().isNotEmpty ? army.rawTitle.trim() : army.title,
            subtitle: '${army.projectLabel} · ${army.stance.label}',
            detail: '${army.rawTitle}\n兵种 ${army.unitClass.className} · 绑定子任务 ${army.satellites.length}\n战果 ${army.cachedTools} · +${army.cachedDiffAdd}/-${army.cachedDiffDel}',
            x: ux,
            y: uy,
            radius: isLive || isWait ? 16 : 14,
            teamColor: army.hostColor,
            homeEntityId: hqId,
            order: isLive
                ? RtsOrderKind.guard
                : (isWait ? RtsOrderKind.guard : RtsOrderKind.idle),
            defaultOrder: isLive ? RtsOrderKind.guard : RtsOrderKind.idle,
            patrolCenterX: ux,
            patrolCenterY: uy,
            patrolRadius: isLive ? 48 : 24,
            isLiveActive: isLive,
            isCompleted: !isLive && !isWait,
            isFailed: army.stance == ArmyStance.offline,
            pinned: army.pinned,
            unread: army.unread,
            hasPendingPrompt: isWait,
            showLabel: isLive || isWait || army.pinned || army.unread || uIdx < 4,
            labelPriority: isLive ? 94 : (isWait ? 88 : (army.unread ? 76 : (army.pinned ? 68 : 28))),
            armyRef: army,
            squadSize: (1 + army.satellites.length).clamp(1, 5),
            seed: army.seed,
            stats: RtsStats(
              hp: leadHp,
              maxHp: leadHp,
              armor: 16 + army.powerLevel * 6,
              attack: leadAtk,
              range: leadKind.isAir ? 155 : 135,
              speed: leadKind.isAir ? 78 : 54,
              ammo: 60,
              maxAmmo: 60,
              rank: (army.powerLevel - 1).clamp(0, 3),
              kills: army.cachedTools + army.cachedTurns,
              additions: army.cachedDiffAdd,
              deletions: army.cachedDiffDel,
            ),
          ));
        }

        // Subtle mountain ridge framing top-right of major sectors
        if (sec.isMajor) {
          ridges.add(RtsRidge(
            rect: Rect.fromLTWH(padRect.right + 44, padRect.top - 52, 165, 58),
            seed: stableHash32(town.id),
          ));
        }

        sx += sec.width + sectorGapX;
        rowH = math.max(rowH, sec.height);
        hostMaxX = math.max(hostMaxX, sx);
        hostMaxY = math.max(hostMaxY, sy + sec.height);
      }

      // 4. Clean Prim's MST supply roads between project bases inside this host (ZERO spaghetti!)
      if (placedPadCenters.length >= 2) {
        final inTree = <int>{0};
        while (inTree.length < placedPadCenters.length) {
          var bestDist = double.infinity;
          var bestFrom = 0;
          var bestTo = 0;
          for (final i in inTree) {
            for (var j = 0; j < placedPadCenters.length; j++) {
              if (inTree.contains(j)) continue;
              final d = (placedPadCenters[i] - placedPadCenters[j]).distance;
              if (d < bestDist) {
                bestDist = d;
                bestFrom = i;
                bestTo = j;
              }
            }
          }
          inTree.add(bestTo);
          final a = placedPadCenters[bestFrom];
          final b = placedPadCenters[bestTo];
          final elbow = Offset(b.dx, a.dy);
          roads.add(RtsRoad(points: [a, elbow, b], width: 22));
        }
      }

      // Scatter sparse perimeter pine trees around host borders
      for (var i = 0; i < 24; i++) {
        final tx = rng.range(hostCursorX - 180, hostMaxX + 120);
        final ty = i.isEven ? rng.range(80, 210) : rng.range(hostMaxY + 40, hostMaxY + 180);
        trees.add(RtsTreeProp(x: tx, y: ty, scale: rng.range(0.9, 1.4), seed: i));
      }

      hostCursorX = hostMaxX + hostGap;
      maxWorldY = math.max(maxWorldY, hostMaxY + 260.0);
    }

    final totalW = math.max(2400.0, hostCursorX - hostGap + 360.0);
    final bounds = Rect.fromLTWH(0, 0, totalW, maxWorldY);

    final liveState = liveFightingCount > 0
        ? RtsLiveState.fighting
        : (waitingCount > 0 ? RtsLiveState.waiting : RtsLiveState.ceasefire);

    final world = RtsWorld(
      isSkirmish: false,
      title: '红警统一大地图',
      bounds: bounds,
      terrainSignature: Object.hash(snapshot.terrainSignature, 'unified-v3', snapshot.armies.length),
      biome: BiomeType.oliveBase,
      liveState: liveState,
      buildings: buildings,
      units: units,
      resources: resources,
      basePads: basePads,
      roads: roads,
      waterBodies: waterBodies,
      ridges: ridges,
      orePatches: orePatches,
      trees: trees,
      powerProduced: math.max(120, powerProduced),
      powerUsed: powerUsed,
      credits: totalCredits,
      deduplicatedCount: snapshot.stats.deduplicatedCount,
      totalProjectCount: snapshot.stats.towns,
      totalLegionCount: snapshot.stats.armies,
      activeRunningCount: liveFightingCount,
      failedCount: failedCount,
    );

    if (expandedArmyKeys != null && expandedArmyKeys.isNotEmpty) {
      world.expandedArmyKeys.addAll(expandedArmyKeys);
    }
    if (focusedArmyKey != null && focusedArmyKey.isNotEmpty) {
      world.expandedArmyKeys.add(focusedArmyKey);
    }

    // Populate phase info for every conversation & auto-select best default focusArmy
    // so Replay timeline works right out of the box even from Lobby.
    BattleArmy? defaultFocus;
    int defaultScore = -1;
    for (final army in snapshot.armies) {
      final snap = loadedSnapshots?[army.key];
      world.phaseByArmyKey[army.key] = inferConversationPhase(army, snap);
      if (snap != null && snap.items.isNotEmpty) {
        final isFull = army.key == focusedArmyKey ||
            world.expandedArmyKeys.contains(army.key);
        deployConversationOps(
          world,
          army,
          snap,
          compactHistorical: !isFull,
          updateFocus: army.key == focusedArmyKey,
          rebuildSpatial: false,
        );
        final score = (army.isFighting ? 10000 : 0) +
            (army.hasPendingPrompt ? 5000 : 0) +
            (snap.items.length.clamp(0, 500));
        if (score > defaultScore) {
          defaultScore = score;
          defaultFocus = army;
        }
      }
    }
    if (world.spatialDirty) {
      world.rebuildSpatial();
    }
    if (defaultFocus != null && world.focusArmy == null) {
      final snap = loadedSnapshots?[defaultFocus.key];
      if (snap != null && snap.items.isNotEmpty) {
        final sk = buildSkirmish(army: defaultFocus, snapshot: snap);
        final prefix = 'inl:${defaultFocus.key}:';
        world.focusArmy = defaultFocus;
        world.arenaSnapshot = sk.arenaSnapshot;
        world.replayTimeline = [
          for (final ev in sk.replayTimeline)
            RtsReplayEvent(
              step: ev.step,
              entityId: world.entityById('$prefix${ev.entityId}') != null
                  ? '$prefix${ev.entityId}'
                  : ev.entityId,
              label: ev.label,
              kindLabel: ev.kindLabel,
              accent: ev.accent,
              isBuild: ev.isBuild,
              failed: ev.failed,
            ),
        ];
      }
    }

    return world;
  }

  /// Infers a conversation's real task stage, completion progress, and latest
  /// concrete operations from live snapshot items.
  static RtsConversationPhaseInfo inferConversationPhase(
    BattleArmy army,
    ThreadSnapshotData? snapshot,
  ) {
    final items = snapshot?.items ?? const <ChatItem>[];
    final relevant = items
        .where((it) =>
            it.kind == 'tool' ||
            it.kind == 'reasoning' ||
            it.kind == 'plan' ||
            it.kind == 'subagent' ||
            it.kind == 'error' ||
            it.changes.isNotEmpty)
        .toList();

    var completedSteps = 0;
    var failedSteps = 0;
    var turnCount = army.cachedTurns;
    for (final it in items) {
      if (it.kind == 'user') turnCount = math.max(turnCount, 1);
    }
    for (final it in relevant) {
      if (it.status == 'failed' || it.status == 'error' || it.kind == 'error') {
        failedSteps++;
      } else if (it.status != 'inProgress' && it.status != 'running') {
        completedSteps++;
      }
    }

    String describeItem(ChatItem it) {
      final raw = _extractCleanCommand(it);
      final opKind = BattlefieldArtifacts.classifyItem(it);
      final sem = _classifyOpSemantics(it, opKind);
      final cleanRaw = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleanRaw.isNotEmpty &&
          cleanRaw != sem.label &&
          it.kind == 'tool' &&
          cleanRaw.length <= 36) {
        return '${sem.label} · $cleanRaw';
      }
      if (it.changes.isNotEmpty) {
        final add = it.changes.fold<int>(0, (a, c) => a + c.additions);
        final del = it.changes.fold<int>(0, (a, c) => a + c.deletions);
        return '${sem.label} (+$add/-$del)';
      }
      return sem.label;
    }

    final recent = <String>[];
    for (var i = relevant.length - 1; i >= 0 && recent.length < 3; i--) {
      final desc = describeItem(relevant[i]);
      if (recent.isEmpty || recent.last != desc) {
        recent.add(desc);
      }
    }

    RtsTaskPhase phase;
    if (army.hasPendingPrompt) {
      phase = RtsTaskPhase.waiting;
    } else if (!army.isFighting &&
        relevant.every((it) => it.status != 'inProgress' && it.status != 'running')) {
      final lastFailed = relevant.isNotEmpty &&
          (relevant.last.status == 'failed' ||
              relevant.last.status == 'error' ||
              relevant.last.kind == 'error');
      phase = (failedSteps > 0 && lastFailed)
          ? RtsTaskPhase.debugging
          : RtsTaskPhase.completed;
    } else if (relevant.isEmpty) {
      phase = army.isFighting ? RtsTaskPhase.planning : RtsTaskPhase.completed;
    } else {
      final latest = relevant.last;
      final cmd = _extractCleanCommand(latest).toLowerCase();
      final title = (latest.title ?? '').toLowerCase();
      if (latest.status == 'failed' ||
          latest.status == 'error' ||
          latest.kind == 'error') {
        phase = RtsTaskPhase.debugging;
      } else if (cmd.contains('git push') ||
          cmd.contains('adb install') ||
          cmd.contains('am start') ||
          cmd.contains('monkey')) {
        phase = RtsTaskPhase.shipping;
      } else if (cmd.contains('build_apk') ||
          cmd.contains('assemblerelease') ||
          cmd.contains('flutter build') ||
          cmd.contains('gradle')) {
        phase = RtsTaskPhase.building;
      } else if (cmd.contains('flutter test') ||
          cmd.contains('pytest') ||
          cmd.contains('npm test') ||
          cmd.contains('flutter analyze')) {
        phase = RtsTaskPhase.testing;
      } else if (latest.changes.isNotEmpty ||
          title.contains('edit_file') ||
          title.contains('write_file')) {
        phase = RtsTaskPhase.editing;
      } else if (latest.kind == 'plan') {
        phase = RtsTaskPhase.planning;
      } else if (latest.kind == 'reasoning' ||
          title.contains('read_file') ||
          cmd.contains('git status') ||
          cmd.contains('git diff') ||
          cmd.contains('select-string') ||
          cmd.contains('grep')) {
        phase = RtsTaskPhase.recon;
      } else {
        phase = RtsTaskPhase.editing;
      }
    }

    final total = relevant.length;
    final progress = total == 0
        ? (army.isFighting ? 0.15 : 1.0)
        : (phase == RtsTaskPhase.completed
            ? 1.0
            : (completedSteps / math.max(1, total)).clamp(0.08, 0.98));

    final currentAction = recent.isNotEmpty
        ? recent.first
        : (army.isFighting ? '正在推进当前回合…' : '已驻防待命');

    return RtsConversationPhaseInfo(
      armyKey: army.key,
      armyTitle: army.title,
      phase: phase,
      progress: progress,
      currentAction: currentAction,
      recentActions: recent,
      completedSteps: completedSteps,
      totalSteps: total,
      turnCount: turnCount,
      updatedAtMs: army.updatedAtMs,
    );
  }

  /// Copies live combat & placement state from [prev] into a freshly rebuilt
  /// [next] world so `CodexClient.notifyListeners()` rebuilds NEVER reset
  /// damaged HP, shields, `deployProgress`, kills/rank, poses, or API entities!
  static void preserveLiveState(RtsWorld prev, RtsWorld next) {
    final prevById = <String, RtsEntity>{};
    for (final e in prev.allEntities) {
      prevById[e.id] = e;
    }

    void copyEntityState(RtsEntity oldE, RtsEntity newE) {
      final deltaMaxHp = newE.stats.maxHp - oldE.stats.maxHp;
      if (deltaMaxHp > 0 && oldE.stats.hp > 0) {
        newE.stats.hp = (oldE.stats.hp + deltaMaxHp).clamp(1.0, newE.stats.maxHp);
      } else {
        newE.stats.hp = oldE.stats.hp.clamp(0.0, newE.stats.maxHp);
      }
      newE.stats.shield = oldE.stats.shield.clamp(0.0, newE.stats.maxShield);
      newE.lastHitTime = oldE.lastHitTime;
      newE.deployProgress = math.max(oldE.deployProgress, newE.deployProgress);
      newE.deathTimer = oldE.deathTimer;
      newE.isRetreating = oldE.isRetreating;
      newE.retreatElapsed = oldE.retreatElapsed;
      newE.ageSeconds = oldE.ageSeconds;
      if (oldE.stats.xp > newE.stats.xp) newE.stats.xp = oldE.stats.xp;
      if (oldE.stats.rank > newE.stats.rank) newE.stats.rank = oldE.stats.rank;
      if (oldE.stats.kills > newE.stats.kills) newE.stats.kills = oldE.stats.kills;
      if (oldE.hasSavedPose ||
          oldE.isPlayerOrdered ||
          oldE.isRetreating ||
          oldE.order == RtsOrderKind.move ||
          oldE.id.startsWith('inl:') ||
          oldE.id.startsWith('gfile:') ||
          oldE.id.startsWith('mon:')) {
        if (next.bounds.contains(Offset(oldE.x, oldE.y))) {
          newE.x = oldE.x;
          newE.y = oldE.y;
        }
        newE.vx = oldE.vx;
        newE.vy = oldE.vy;
        newE.heading = oldE.heading;
        newE.turretAngle = oldE.turretAngle;
        newE.goalX = oldE.goalX;
        newE.goalY = oldE.goalY;
        newE.patrolCenterX = oldE.patrolCenterX;
        newE.patrolCenterY = oldE.patrolCenterY;
        newE.isPlayerOrdered = oldE.isPlayerOrdered;
        newE.hasSavedPose = oldE.hasSavedPose;
        if (oldE.isPlayerOrdered || oldE.order == RtsOrderKind.move) {
          newE.order = oldE.order;
          newE.targetEntityId = oldE.targetEntityId;
        }
      }
      // Keep live combat target if the old target still exists in next
      if (oldE.isEnemy && oldE.targetEntityId != null) {
        newE.targetEntityId = oldE.targetEntityId;
      }
    }

    for (final e in next.allEntities) {
      final oldE = prevById[e.id];
      if (oldE != null) {
        copyEntityState(oldE, e);
      }
    }

    // Preserve dynamic API-spawned structures/units/resources, live enemy raiders,
    // and any inline local-combat entities that weren't regenerated in `next`
    // (so a transient rebuild never makes a watched battle vanish!).
    for (final oldE in prev.allEntities) {
      if (next.entityById(oldE.id) != null) continue;
      if (oldE.id.startsWith('bld:api:') ||
          oldE.id.startsWith('unit:api:') ||
          oldE.id.startsWith('res:api:') ||
          oldE.id.startsWith('enemy:') ||
          oldE.id.startsWith('inl:') ||
          oldE.id.startsWith('gfile:') ||
          oldE.id.startsWith('mon:')) {
        if (oldE.isDying) continue;
        next.addEntity(oldE, rebuild: false);
        if (oldE.isBuilding && !oldE.isEnemy) {
          final pd = oldE.stats.powerDelta;
          if (pd > 0) {
            next.powerProduced += pd;
          } else if (pd < 0) {
            next.powerUsed -= pd;
          }
        }
      }
    }

    next.expandedArmyKeys.addAll(prev.expandedArmyKeys);
    if (prev.focusArmy != null) {
      next.focusArmy = prev.focusArmy;
      if (next.replayTimeline.isEmpty && prev.replayTimeline.isNotEmpty) {
        next.replayTimeline = prev.replayTimeline;
      }
      next.arenaSnapshot ??= prev.arenaSnapshot;
    }
    for (final entry in prev.phaseByArmyKey.entries) {
      next.phaseByArmyKey.putIfAbsent(entry.key, () => entry.value);
    }
    next.credits = math.max(next.credits, prev.credits);
    next.rebuildSpatial();
  }

  /// Extracts a stable global canonical key for a shared file/artifact node so
  /// identical files touched across **multiple conversations** collapse into a
  /// **SINGLE global strategic node** inside the unified mega-map.
  ///
  /// Returns `null` for non-shareable local nodes (e.g. per-turn hostile
  /// bunkers or abstract phase nodes).
  static String? globalSharedFileKey(RtsEntity r) {
    if (r.category != RtsEntityCategory.resource) return null;
    if (r.resourceKind == RtsResourceKind.hostileTarget) return null;
    // Prefer the untruncated full path stored on line 1 of `r.detail`
    // (since `r.label` is shortened to <=15 chars for compact HUD rendering!).
    final detailFirst = r.detail.split('\n').first.trim();
    final candidate = (detailFirst.contains('.') || detailFirst.contains('/') || detailFirst.contains('\\'))
        ? detailFirst
        : r.label.trim();
    final raw = candidate.replaceAll('\\', '/');
    if (raw.isEmpty) return null;
    // Ignore bare labels without a file extension or path separator.
    final hasExt = RegExp(r'\.[a-zA-Z0-9]{1,8}$').hasMatch(raw);
    final hasSlash = raw.contains('/');
    if (!hasExt && !hasSlash) return null;
    final lower = raw.toLowerCase();
    final parts = lower.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    // Use last 2 segments when available (e.g. `screens/chat_screen.dart`) to
    // avoid collapsing unrelated `index.ts` across different modules while
    // still unifying identical files across conversations.
    final tail = parts.length >= 2
        ? '${parts[parts.length - 2]}/${parts.last}'
        : parts.last;
    return 'gfile:$tail';
  }

  /// Lazily deploy a single conversation's unique op units, artifact nodes, and
  /// red hostile target bunker **inline right beside its project base inside
  /// the SAME single unified mega-map** (never switches to a second map!).
  ///
  /// Cross-conversation shared files/artifacts resolve through
  /// [globalSharedFileKey] into **ONE globally unique node** whose target links
  /// are shared by every conversation reading or writing that file.
  ///
  /// Returns the focal center [Offset] of the deployed conversation sector.
  static Offset deployConversationOps(
    RtsWorld world,
    BattleArmy army,
    ThreadSnapshotData snapshot, {
    List<({String label, ThreadSnapshotData snapshot})> childSnapshots =
        const [],
    bool compactHistorical = false,
    bool updateFocus = true,
    List<RealEnemySpec> verifiedAiEnemies = const [],
    bool rebuildSpatial = true,
  }) {
    final prefix = 'inl:${army.key}:';
    final incrementalSpatial = rebuildSpatial && !world.spatialDirty;
    // Once a conversation is expanded at full scale (or currently focused),
    // never shrink it back to compact mode on background refreshes!
    final effectiveCompact = compactHistorical &&
        !updateFocus &&
        !world.expandedArmyKeys.contains(army.key) &&
        world.focusArmy?.key != army.key;
    if (!effectiveCompact) {
      world.expandedArmyKeys.add(army.key);
    }

    // Snapshot prior live state (HP, shield, lastHitTime, deployProgress, XP, pose)
    // using the O(local army size) inline index instead of scanning all 10k entities!
    final prevInline = <String, RtsEntity>{};
    final staleIds = <String>{};
    for (final e in world.inlineEntitiesOf(army.key)) {
      prevInline[e.id] = e;
      staleIds.add(e.id);
    }
    world.removeEntities(staleIds, rebuild: incrementalSpatial);

    final skirmish = buildSkirmish(
      army: army,
      snapshot: snapshot,
      childSnapshots: childSnapshots,
      verifiedAiEnemies: verifiedAiEnemies,
    );
    final localResolvedKeys = RtsEnemyExtractor.extractLocalEnemies([
      ...snapshot.items,
      for (final c in childSnapshots) ...c.snapshot.items,
    ]).resolvedKeys;

    // Anchor around the conversation's OWN unit position so multiple expanded
    // conversations spread naturally into distinct local battlefields instead of
    // piling onto the same HQ offset!
    final hq = world.entityById('hq:${army.townId}');
    final selfUnit = world.entityById('army:${army.key}');
    final baseX = selfUnit?.x ?? (hq != null ? hq.x + 280.0 : world.bounds.center.dx);
    final baseY = selfUnit?.y ?? (hq != null ? hq.y - 120.0 : world.bounds.center.dy);
    final spreadAngle = ((army.seed % 360) * math.pi) / 180.0;
    final anchorX = baseX + math.cos(spreadAngle) * (effectiveCompact ? 12.0 : 20.0);
    final anchorY = baseY + math.sin(spreadAngle) * (effectiveCompact ? 10.0 : 16.0);
    final localScale = effectiveCompact ? 0.46 : 0.72;

    // Center skirmish around its own tactical midpoint so deployed squads stay
    // neatly inside each conversation's dedicated cell without spilling onto neighbors.
    const srcOriginX = 1040.0;
    const srcOriginY = 580.0;

    // Keep background/historical expansions snappy while giving focused squads
    // a lively, unstacked platoon feel right inside the unified mega-map!
    final resPool = effectiveCompact && skirmish.resources.length > 6
        ? (List<RtsEntity>.of(skirmish.resources)
          ..sort((a, b) {
            final sa = (a.isFailed ? 100 : 0) + (a.isFinal ? 60 : 0) + (a.isLiveActive ? 40 : 0) + a.stackCount * 5;
            final sb = (b.isFailed ? 100 : 0) + (b.isFinal ? 60 : 0) + (b.isLiveActive ? 40 : 0) + b.stackCount * 5;
            return sb.compareTo(sa);
          }))
            .take(6)
            .toList()
        : skirmish.resources;
    final maxUnits = effectiveCompact ? 12 : 36;
    final unitPool = skirmish.units.length > maxUnits
        ? (List<RtsEntity>.of(skirmish.units)
          ..sort((a, b) {
            final sa = (a.isLiveActive ? 100 : 0) + (a.isFailed ? 80 : 0) + (a.showLabel ? 30 : 0) + a.stackCount * 10 + a.stats.rank * 8;
            final sb = (b.isLiveActive ? 100 : 0) + (b.isFailed ? 80 : 0) + (b.showLabel ? 30 : 0) + b.stackCount * 10 + b.stats.rank * 8;
            return sb.compareTo(sa);
          }))
            .take(maxUnits)
            .toList()
        : skirmish.units;

    // Maps local skirmish resource IDs -> actual unified-world entity ID
    // (either a per-conversation inline node OR a global shared file nexus!).
    final resolvedResId = <String, String>{};
    var sharedMerged = 0;

    for (final r in resPool) {
      final globalKey = globalSharedFileKey(r);
      if (globalKey != null) {
        final existing = world.entityById(globalKey);
        if (existing != null) {
          resolvedResId[r.id] = existing.id;
          final alreadyMentioned = existing.detail.contains(army.key);
          final nextCount = alreadyMentioned ? existing.stackCount : existing.stackCount + 1;
          final nextActive = existing.isLiveActive || r.isLiveActive;
          final contested = nextCount >= 2 && existing.isLiveActive && r.isLiveActive;
          final mergedDetail = alreadyMentioned
              ? existing.detail
              : '${existing.detail}\n• ${army.title} (${army.key})';
          final nextMaxHp = math.max(existing.stats.maxHp, r.stats.maxHp);
          final hpGrow = math.max(0.0, nextMaxHp - existing.stats.maxHp);
          final preservedHp = existing.stats.hp > 0
              ? (existing.stats.hp + (alreadyMentioned ? 0.0 : hpGrow)).clamp(1.0, nextMaxHp)
              : existing.stats.hp;
          final nextCargo = alreadyMentioned
              ? existing.stats.cargo
              : existing.stats.cargo + r.stats.cargo;
          final nextMaxCargo = alreadyMentioned
              ? existing.stats.maxCargo
              : existing.stats.maxCargo + r.stats.maxCargo;
          final nextAdd = alreadyMentioned
              ? existing.stats.additions
              : existing.stats.additions + r.stats.additions;
          final nextDel = alreadyMentioned
              ? existing.stats.deletions
              : existing.stats.deletions + r.stats.deletions;
          if (!alreadyMentioned) sharedMerged++;
          world.addEntity(
            RtsEntity(
              id: existing.id,
              canonicalKey: globalKey,
              category: existing.category,
              faction: existing.faction,
              resourceKind: (r.isFinal || existing.isFinal)
                  ? RtsResourceKind.gemFinal
                  : existing.resourceKind,
              label: existing.label,
              filePath: existing.filePath ?? r.filePath,
              sourceId: existing.sourceId ?? r.sourceId,
              fullName: (existing.fullName != null && !existing.fullName!.contains('…') && !existing.fullName!.contains('...'))
                  ? existing.fullName
                  : (r.fullName ?? existing.fullName),
              subtitle: contested
                  ? '全局共享文件 · $nextCount 对话并发修改'
                  : '全局共享文件 · $nextCount 个对话关联',
              detail: mergedDetail,
              x: existing.x,
              y: existing.y,
              radius: (existing.radius + 1.5).clamp(24.0, 34.0),
              teamColor: contested
                  ? const Color(0xFFF59E0B)
                  : (r.isFinal ? const Color(0xFF34D399) : existing.teamColor),
              stats: RtsStats(
                hp: preservedHp,
                maxHp: nextMaxHp,
                armor: existing.stats.armor,
                shield: existing.stats.shield,
                maxShield: math.max(existing.stats.maxShield, r.stats.maxShield),
                cargo: nextCargo,
                maxCargo: nextMaxCargo,
                additions: nextAdd,
                deletions: nextDel,
                rank: (nextCount - 1).clamp(0, 3),
              ),
              isLiveActive: nextActive,
              isCompleted: existing.isCompleted && r.isCompleted,
              isFailed: existing.isFailed || r.isFailed,
              isFinal: existing.isFinal || r.isFinal,
              stackCount: nextCount,
              spawnOrder: math.min(existing.spawnOrder, r.spawnOrder),
              showLabel: true,
              labelPriority: contested ? 99 : 92,
              armyRef: existing.armyRef ?? army,
              seed: existing.seed,
            )..lastHitTime = existing.lastHitTime,
            rebuild: incrementalSpatial,
          );
          continue;
        }
        // First conversation referencing this file -> create the SINGLE global node!
        final nx = (anchorX + (r.x - srcOriginX) * localScale)
            .clamp(world.bounds.left + 48, world.bounds.right - 48);
        final ny = (anchorY + (r.y - srcOriginY) * localScale)
            .clamp(world.bounds.top + 48, world.bounds.bottom - 48);
        resolvedResId[r.id] = globalKey;
        world.addEntity(
          RtsEntity(
            id: globalKey,
            canonicalKey: globalKey,
            category: r.category,
            faction: RtsFaction.neutral,
            resourceKind: r.resourceKind,
            label: r.label,
            filePath: r.filePath,
            sourceId: r.sourceId,
            fullName: r.fullName,
            subtitle: '全局唯一文件 · 1 个对话关联',
            detail: '跨对话全局共享文件节点：\n• ${army.title} (${army.key})',
            x: nx,
            y: ny,
            radius: r.radius,
            teamColor: r.teamColor,
            stats: r.stats,
            isLiveActive: r.isLiveActive,
            isCompleted: r.isCompleted,
            isFailed: r.isFailed,
            isFinal: r.isFinal,
            stackCount: 1,
            spawnOrder: r.spawnOrder,
            showLabel: !effectiveCompact || r.isFinal || r.isFailed,
            labelPriority: 90,
            armyRef: army,
            seed: r.seed,
          ),
          rebuild: incrementalSpatial,
        );
        continue;
      }

      final nx = (anchorX + (r.x - srcOriginX) * localScale)
          .clamp(world.bounds.left + 48, world.bounds.right - 48);
      final ny = (anchorY + (r.y - srcOriginY) * localScale)
          .clamp(world.bounds.top + 48, world.bounds.bottom - 48);
      final localId = '$prefix${r.id}';
          resolvedResId[r.id] = localId;
      final prevR = prevInline[localId];
      final resEnt = RtsEntity(
        id: localId,
        canonicalKey: localId,
        category: r.category,
        faction: r.faction,
        resourceKind: r.resourceKind,
        label: r.label,
        filePath: r.filePath,
        sourceId: r.sourceId,
        fullName: r.fullName,
        resolutionKey: r.resolutionKey,
        sourceQuote: r.sourceQuote,
        enemySourceType: r.enemySourceType,
        subtitle: '${army.title} · ${r.subtitle}',
        detail: r.detail,
        x: nx,
        y: ny,
        radius: effectiveCompact ? r.radius * 0.88 : r.radius,
        teamColor: r.teamColor,
        stats: r.stats,
        isLiveActive: r.isLiveActive,
        isCompleted: r.isCompleted,
        isFailed: r.isFailed,
        isFinal: r.isFinal,
        stackCount: r.stackCount,
        spawnOrder: r.spawnOrder,
        showLabel: !effectiveCompact && r.showLabel,
        labelPriority: effectiveCompact ? 60 : r.labelPriority,
        armyRef: army,
        seed: r.seed,
      );
      if (prevR != null) {
        final grow = math.max(0.0, resEnt.stats.maxHp - prevR.stats.maxHp);
        resEnt.stats.hp = prevR.stats.hp > 0
            ? (prevR.stats.hp + grow).clamp(1.0, resEnt.stats.maxHp)
            : 0;
        resEnt.stats.shield = prevR.stats.shield.clamp(0.0, resEnt.stats.maxShield);
        resEnt.lastHitTime = prevR.lastHitTime;
        resEnt.deathTimer = prevR.deathTimer;
        resEnt.deployProgress = prevR.deployProgress;
        // Keep existing resource anchor so bunkers/files never teleport on refresh!
        resEnt.x = prevR.x;
        resEnt.y = prevR.y;
      } else {
        resEnt.deployProgress = 0.08;
      }
      world.addEntity(resEnt, rebuild: incrementalSpatial);
    }

    for (final u in unitPool) {
      final nx = (anchorX + (u.x - srcOriginX) * localScale)
          .clamp(world.bounds.left + 48, world.bounds.right - 48);
      final ny = (anchorY + (u.y - srcOriginY) * localScale)
          .clamp(world.bounds.top + 48, world.bounds.bottom - 48);
      final mappedTarget = u.targetEntityId != null
          ? (resolvedResId[u.targetEntityId!] ?? '$prefix${u.targetEntityId}')
          : null;
      final unitId = '$prefix${u.id}';
      final prevU = prevInline[unitId];
      final unitEnt = RtsEntity(
        id: unitId,
        canonicalKey: '$prefix${u.canonicalKey}',
        category: u.category,
        faction: u.faction,
        unitKind: u.unitKind,
        label: u.label,
        filePath: u.filePath,
        sourceId: u.sourceId,
        fullName: u.fullName,
        resolutionKey: u.resolutionKey,
        sourceQuote: u.sourceQuote,
        enemySourceType: u.enemySourceType,
        subtitle: '${army.title} · ${u.subtitle}',
        detail: u.detail,
        x: nx,
        y: ny,
        radius: effectiveCompact ? u.radius * 0.88 : u.radius,
        teamColor: u.teamColor,
        stats: u.stats,
        heading: u.heading,
        turretAngle: u.turretAngle,
        order: u.order,
        defaultOrder: u.defaultOrder,
        homeEntityId: u.isEnemy ? null : (hq?.id ?? selfUnit?.id),
        targetEntityId: mappedTarget,
        patrolCenterX: nx,
        patrolCenterY: ny,
        patrolRadius: effectiveCompact ? 18 : 34,
        isLiveActive: u.isLiveActive,
        isCompleted: u.isCompleted,
        isFailed: u.isFailed,
        stackCount: u.stackCount,
        spawnOrder: u.spawnOrder,
        showLabel: !effectiveCompact && u.showLabel,
        labelPriority: effectiveCompact ? 55 : u.labelPriority,
        armyRef: army,
        squadSize: u.squadSize,
        deployProgress: prevU != null
            ? prevU.deployProgress
            : (u.isEnemy ? u.deployProgress : 0.08),
        seed: u.seed,
      );
      if (prevU != null) {
        final grow = math.max(0.0, unitEnt.stats.maxHp - prevU.stats.maxHp);
        unitEnt.stats.hp = prevU.stats.hp > 0
            ? (prevU.stats.hp + grow).clamp(1.0, unitEnt.stats.maxHp)
            : 0;
        unitEnt.stats.shield = prevU.stats.shield.clamp(0.0, unitEnt.stats.maxShield);
        unitEnt.lastHitTime = prevU.lastHitTime;
        unitEnt.deathTimer = prevU.deathTimer;
        if (prevU.stats.xp > unitEnt.stats.xp) unitEnt.stats.xp = prevU.stats.xp;
        if (prevU.stats.rank > unitEnt.stats.rank) unitEnt.stats.rank = prevU.stats.rank;
        if (prevU.stats.kills > unitEnt.stats.kills) unitEnt.stats.kills = prevU.stats.kills;
        // Preserve existing live pose & momentum so moving/fighting units never teleport!
        unitEnt.x = prevU.x;
        unitEnt.y = prevU.y;
        unitEnt.vx = prevU.vx;
        unitEnt.vy = prevU.vy;
        unitEnt.heading = prevU.heading;
        unitEnt.turretAngle = prevU.turretAngle;
        unitEnt.goalX = prevU.goalX;
        unitEnt.goalY = prevU.goalY;
        unitEnt.patrolCenterX = prevU.patrolCenterX;
        unitEnt.patrolCenterY = prevU.patrolCenterY;
        unitEnt.hasSavedPose = prevU.hasSavedPose;
        unitEnt.isPlayerOrdered = prevU.isPlayerOrdered;
        if (prevU.isPlayerOrdered || prevU.order == RtsOrderKind.move) {
          unitEnt.order = prevU.order;
          unitEnt.targetEntityId = prevU.targetEntityId;
        }
      }
      world.addEntity(unitEnt, rebuild: incrementalSpatial);
    }

    // Keep surviving/retreating/dying inline units that already existed on screen
    // instead of abruptly popping them out when a new priority sort runs!
    for (final entry in prevInline.entries) {
      final oldE = entry.value;
      if (world.entityById(oldE.id) != null) continue;
      if (oldE.isUnit &&
          oldE.stats.hp > 0 &&
          (oldE.isDying || oldE.isRetreating || oldE.isEnemy || oldE.isPlayerOrdered)) {
        // Do NOT resurrect real enemies whose resolutionKey was just cleared!
        if (oldE.isEnemy &&
            oldE.resolutionKey != null &&
            localResolvedKeys.contains(oldE.resolutionKey)) {
          continue;
        }
        world.addEntity(oldE, rebuild: incrementalSpatial);
      }
    }

    world.phaseByArmyKey[army.key] = inferConversationPhase(army, snapshot);

    // Permanently drop deliverable monuments (APKs, installers, zips, HTML/PDF
    // releases) onto the project's base courtyard so they endure forever like
    // trophy obelisks beside real buildings!
    _dropPermanentMonuments(
      world: world,
      army: army,
      skirmish: skirmish,
      hq: hq,
      incrementalSpatial: incrementalSpatial,
    );

    if (updateFocus) {
      world.replayTimeline = [
        for (final ev in skirmish.replayTimeline)
          RtsReplayEvent(
            step: ev.step,
            entityId: resolvedResId[ev.entityId] ?? '$prefix${ev.entityId}',
            label: ev.label,
            kindLabel: ev.kindLabel,
            accent: ev.accent,
            isBuild: ev.isBuild,
            failed: ev.failed,
          ),
      ];
      world.arenaSnapshot = skirmish.arenaSnapshot;
      world.focusArmy = army;
      world.mergedOpCount = skirmish.mergedOpCount + sharedMerged;
    } else if (sharedMerged > 0) {
      world.mergedOpCount += sharedMerged;
    }
    if (rebuildSpatial && world.spatialDirty) {
      world.rebuildSpatial();
    }

    return Offset(
      anchorX.clamp(world.bounds.left + 80, world.bounds.right - 80),
      anchorY.clamp(world.bounds.top + 80, world.bounds.bottom - 80),
    );
  }

  static final RegExp _monumentArtifactRx = RegExp(
    r'(\.(apk|aab|exe|msi|dmg|ipa|zip|tar\.gz|pdf|html)\b|/release/|\\release\\|/dist/|\\dist\\)',
    caseSensitive: false,
  );

  /// Identifies final deliverable outputs worth erecting as a permanent
  /// trophy monument beside the project's base buildings.
  static bool isMonumentArtifactLabel(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return false;
    return _monumentArtifactRx.hasMatch(clean);
  }

  static String _monumentSlug(String raw) {
    final base = BattlefieldArtifacts.shortLabel(raw, 40)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5._-]+'), '_');
    return base.isEmpty ? 'artifact' : base;
  }

  /// Drops or upgrades permanent deliverable monument buildings anchored next
  /// to the project's base structures (e.g. APKs beside War Factory/Helipad,
  /// docs/reports beside Battle Lab, other releases beside Construction Yard).
  static void _dropPermanentMonuments({
    required RtsWorld world,
    required BattleArmy army,
    required RtsWorld skirmish,
    required RtsEntity? hq,
    bool incrementalSpatial = false,
  }) {
    final specs = <({String slug, String label, String subtitle, String detail, String anchorKind, Color color})>[];
    final seenSlugs = <String>{};

    for (final r in skirmish.resources) {
      if (r.isFailed) continue;
      final firstDetailLine = r.detail.split('\n').first;
      final combined = '${r.label}\n$firstDetailLine';
      final isBinaryDeliverable = RegExp(
        r'\.(apk|aab|exe|msi|dmg|ipa)\b',
        caseSensitive: false,
      ).hasMatch(combined);
      if (r.resourceKind != RtsResourceKind.gemFinal && !isBinaryDeliverable) {
        continue;
      }
      if (!isMonumentArtifactLabel(combined)) {
        continue;
      }
      final displayName = isBinaryDeliverable
          ? (RegExp(r'[^\\/:\s]+\.(apk|aab|exe|msi|dmg|ipa)\b', caseSensitive: false)
                  .firstMatch(firstDetailLine)
                  ?.group(0) ??
              r.displayFullName)
          : r.displayFullName;
      final slug = _monumentSlug(displayName);
      if (!seenSlugs.add(slug)) continue;
      final lower = displayName.toLowerCase();
      final isApk = lower.contains('.apk') || lower.contains('.aab');
      final isDoc = lower.contains('.pdf') || lower.contains('.html') || lower.contains('.md');
      specs.add((
        slug: slug,
        label: displayName,
        subtitle: isApk ? 'APK 交付纪念碑' : (isDoc ? '报告交付纪念碑' : '构建交付纪念碑'),
        detail: '【永久交付纪念碑】\n产物：$displayName\n项目基地：${army.projectLabel}\n生成对话：${army.title}\n${r.detail}',
        anchorKind: isApk ? 'warFactory' : (isDoc ? 'battleLab' : 'hqYard'),
        color: isApk
            ? const Color(0xFF34D399)
            : (isDoc ? const Color(0xFFFBBF24) : const Color(0xFF38BDF8)),
      ));
    }

    // Also capture completed `build_apk` assembly commands even when stdout
    // didn't repeat the literal `.apk` filename.
    for (final u in skirmish.units) {
      if (u.canonicalKey == 'cmd:build_apk' && !u.isFailed && u.isCompleted) {
        const slug = 'apk_release_build';
        if (seenSlugs.any((s) => s.contains('.apk'))) continue;
        if (!seenSlugs.add(slug)) continue;
        specs.add((
          slug: slug,
          label: '${army.projectLabel} APK 纪念碑',
          subtitle: '总装打包纪念碑',
          detail: '【永久交付纪念碑】\n来源于完成的总装 APK 打包任务。\n项目基地：${army.projectLabel}\n生成对话：${army.title}\n${u.detail}',
          anchorKind: 'warFactory',
          color: const Color(0xFF34D399),
        ));
      }
    }

    if (specs.isEmpty) return;

    final existingMonuments = world.buildings
        .where((b) =>
            b.buildingKind == RtsBuildingKind.monument &&
            b.id.startsWith('mon:${army.townId}:'))
        .toList();
    var slotIdx = existingMonuments.length;

    for (final spec in specs) {
      final monId = 'mon:${army.townId}:${spec.slug}';
      final existing = world.entityById(monId);
      if (existing != null) {
        // Deduplicate & upgrade existing monument without moving its saved spot,
        // keeping a full list of EVERY attached owning conversation!
        if (!existing.detail.contains(army.key)) {
          final nextCount = existing.stackCount + 1;
          final nextRank = nextCount >= 6
              ? 3
              : nextCount >= 3
                  ? 2
                  : nextCount >= 2
                      ? 1
                      : 0;
          final ownerLine = '• 所属对话 #$nextCount：${army.title} [${army.key}]';
          final shortOwner = BattlefieldArtifacts.shortLabel(army.title, 14);
          final upgradedSubtitle =
              '${spec.subtitle} · 归属 $nextCount 对话（含 $shortOwner）';
          final upgraded = RtsEntity(
            id: existing.id,
            canonicalKey: existing.canonicalKey,
            category: existing.category,
            faction: existing.faction,
            buildingKind: RtsBuildingKind.monument,
            label: existing.label,
            fullName: existing.fullName ?? spec.label,
            subtitle: upgradedSubtitle,
            detail: '${existing.detail}\n$ownerLine',
            x: existing.x,
            y: existing.y,
            radius: existing.radius,
            teamColor: existing.teamColor,
            isCompleted: true,
            isFinal: true,
            isLiveActive: false,
            stackCount: nextCount,
            showLabel: true,
            labelPriority: existing.labelPriority,
            deployProgress: existing.deployProgress,
            armyRef: existing.armyRef ?? army,
            seed: existing.seed,
            stats: RtsStats(
              hp: 900.0 + nextCount * 100.0,
              maxHp: 900.0 + nextCount * 100.0,
              armor: 60,
              rank: nextRank,
              buildProgress: 1.0,
            ),
          );
          world.removeEntity(existing.id, rebuild: incrementalSpatial);
          world.addEntity(upgraded, rebuild: incrementalSpatial);
        }
        continue;
      }

      // Anchor monument neatly around the corresponding project building courtyard
      final anchorBld = world.buildings.where((b) {
        if (!b.id.contains(army.townId)) return false;
        return switch (spec.anchorKind) {
          'warFactory' => b.buildingKind == RtsBuildingKind.warFactory,
          'battleLab' => b.buildingKind == RtsBuildingKind.battleLab,
          _ => b.buildingKind == RtsBuildingKind.hqYard,
        };
      }).firstOrNull ?? hq;

      final anchorX = anchorBld?.x ?? world.bounds.center.dx;
      final anchorY = anchorBld?.y ?? world.bounds.center.dy;
      final col = slotIdx % 4;
      final row = slotIdx ~/ 4;
      final mx = (anchorX - 78.0 + col * 52.0)
          .clamp(world.bounds.left + 44, world.bounds.right - 44);
      final my = (anchorY - 64.0 - row * 48.0)
          .clamp(world.bounds.top + 44, world.bounds.bottom - 44);
      slotIdx++;

      final shortOwner = BattlefieldArtifacts.shortLabel(army.title, 14);
      world.addEntity(
        RtsEntity(
          id: monId,
          canonicalKey: monId,
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.monument,
          label: spec.label,
          fullName: spec.label,
          subtitle: '${spec.subtitle} · 归属：$shortOwner',
          detail: '${spec.detail}\n\n【归属对话清单】\n• 所属对话 #1：${army.title} [${army.key}]',
          x: mx,
          y: my,
          radius: 17,
          teamColor: spec.color,
          isCompleted: true,
          isFinal: true,
          isLiveActive: false,
          stackCount: 1,
          showLabel: true,
          labelPriority: 78,
          deployProgress: 0.08,
          armyRef: army,
          seed: stableHash32(monId),
          stats: RtsStats(
            hp: 1000,
            maxHp: 1000,
            armor: 60,
            buildProgress: 1.0,
          ),
        ),
        rebuild: incrementalSpatial,
      );
    }
  }
}
