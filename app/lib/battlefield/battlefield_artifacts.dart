import 'dart:math' as math;
import 'dart:ui';
import '../models/codex_models.dart';
import 'battlefield_models.dart';

/// Pure classifier mapping conversation items (commands, reads, writes, diffs,
/// reasoning, plans, subagents) into distinct Modern Warfare combat elements
/// and intermediate vs. final artifacts.
class BattlefieldArtifacts {
  static final RegExp _filePathRx = RegExp(
    '(?:文件:\\s*)?([A-Za-z]:[\\\\/][^\\s"\'<>|\\r\\n]+|/(?:[\\w.\\-]+/)+[\\w.\\-]+|(?:[\\w.\\-]+[\\\\/])+[\\w.\\-]+\\.[\\w]+)',
  );

  static final RegExp _finalArtifactRx = RegExp(
    r'(\.apk$|\.aab$|\.exe$|\.msi$|\.dmg$|\.zip$|\.tar\.gz$|/release/|\\release\\|/dist/|\\dist\\|changelog|readme|\.md$|\.html$|\.pdf$|report|summary|commit|push|deploy|install|publish|build_apk)',
    caseSensitive: false,
  );

  static final RegExp _intermediateArtifactRx = RegExp(
    r'(scratch|tmp|temp|\.cache|\.dart_tool|node_modules|\.log$|\.pyc$|\.tmp$|_test\.|/test/|\\test\\|/build/|\\build\\|generated|\.lock$|\.bak$)',
    caseSensitive: false,
  );

  static final RegExp _readCmdRx = RegExp(
    r'(^|\s)(read_file|cat|type|head|tail|get-content|select-string|grep|rg|find|ls|dir|get-childitem|git\s+status|git\s+log|git\s+diff|git\s+show|list_dir|search|view|stat|inspect)(\s|$|_)',
    caseSensitive: false,
  );

  static final RegExp _writeCmdRx = RegExp(
    r'(^|\s)(write_file|set-content|add-content|out-file|new-item|mkdir|cp|copy|copy-item|mv|move|move-item|rm|del|remove-item|touch|tee|patch|sed\s+-i|edit_file|apply_patch|git\s+commit|git\s+add|git\s+push)(\s|$|_)',
    caseSensitive: false,
  );

  static final RegExp _editRx = RegExp(
    r'(edit_file|replace|update|patch|modify|refactor)',
    caseSensitive: false,
  );

  /// Classify a single [ChatItem] into a [TacticalOpKind].
  static TacticalOpKind classifyItem(ChatItem item) {
    if (item.kind == 'error' || item.status == 'failed') {
      return TacticalOpKind.error;
    }
    if (item.kind == 'user') return TacticalOpKind.prompt;
    if (item.kind == 'reasoning') return TacticalOpKind.reasoning;
    if (item.kind == 'plan') return TacticalOpKind.plan;
    if (item.kind == 'subagent') return TacticalOpKind.subagent;
    if (item.changes.isNotEmpty) return TacticalOpKind.edit;

    final hay = '${item.title ?? ''} ${item.text} ${item.detail ?? ''}';
    if (_editRx.hasMatch(item.title ?? '')) return TacticalOpKind.edit;
    if (_readCmdRx.hasMatch(hay) && !_writeCmdRx.hasMatch(hay)) {
      return TacticalOpKind.read;
    }
    if (_writeCmdRx.hasMatch(hay)) return TacticalOpKind.write;
    if (item.kind == 'tool') return TacticalOpKind.command;
    return TacticalOpKind.command;
  }

  /// Determine whether an artifact path/command yields an intermediate or final product.
  static ArtifactTier classifyArtifactTier(String pathOrLabel) {
    final normalized = pathOrLabel.trim();
    // Release binaries (e.g. app/build/outputs/flutter-apk/*.apk) are ALWAYS
    // final deliverables even when nested inside a `/build/` output folder!
    if (RegExp(
      r'(\.apk$|\.aab$|\.exe$|\.msi$|\.dmg$|\.ipa$)',
      caseSensitive: false,
    ).hasMatch(normalized)) {
      return ArtifactTier.finalProduct;
    }
    if (_intermediateArtifactRx.hasMatch(normalized)) {
      return ArtifactTier.intermediate;
    }
    if (_finalArtifactRx.hasMatch(normalized)) {
      return ArtifactTier.finalProduct;
    }
    if (RegExp(
      r'\.(dart|ts|tsx|js|mjs|jsx|py|rs|go|java|kt|swift|c|cpp|h|css|json|yaml|yml)$',
      caseSensitive: false,
    ).hasMatch(normalized)) {
      return ArtifactTier.finalProduct;
    }
    return ArtifactTier.intermediate;
  }

  static String shortLabel(String raw, [int maxLen = 16]) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[\\/]'), '/');
    final isPathOnly = cleaned.contains('/') && !RegExp(r'\s').hasMatch(cleaned);
    final base = isPathOnly
        ? cleaned.split('/').where((s) => s.isNotEmpty).lastOrNull ?? cleaned
        : cleaned;
    final flat = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return '目标';
    final runes = flat.runes;
    if (runes.length <= maxLen) return flat;
    return '${String.fromCharCodes(runes.take(maxLen - 1))}…';
  }

  /// Lightweight summary used in global theater view (O(items)).
  static BattleArtifactSummary summarize(ThreadSnapshotData? snap) {
    if (snap == null || snap.items.isEmpty) {
      return const BattleArtifactSummary();
    }
    return summarizeMerged([snap]);
  }

  /// Merged summary across primary thread and any bound native child snapshots.
  static BattleArtifactSummary summarizeMerged(
    List<ThreadSnapshotData> snapshots,
  ) {
    if (snapshots.isEmpty) return const BattleArtifactSummary();
    var readOps = 0;
    var writeOps = 0;
    var cmdOps = 0;
    var reasoningOps = 0;
    var intermediateCount = 0;
    var finalCount = 0;
    var activeBgCount = 0;
    final seenItems = <String>{};
    final seenFinal = <String>{};
    final seenInter = <String>{};

    for (final snap in snapshots) {
      for (final it in snap.items) {
        if (!seenItems.add(it.id)) continue;
        if (it.isRunning && (it.kind == 'tool' || it.kind == 'subagent')) {
          activeBgCount++;
        }
        if (it.kind == 'reasoning') {
          reasoningOps++;
          continue;
        }
        if (it.kind != 'tool' && it.kind != 'plan' && it.kind != 'subagent') {
          continue;
        }
        final kind = classifyItem(it);
        switch (kind) {
          case TacticalOpKind.read:
            readOps++;
          case TacticalOpKind.write:
          case TacticalOpKind.edit:
            writeOps++;
          case TacticalOpKind.command:
          case TacticalOpKind.subagent:
          case TacticalOpKind.plan:
          case TacticalOpKind.error:
            cmdOps++;
          case TacticalOpKind.reasoning:
          case TacticalOpKind.prompt:
            break;
        }

        if (it.changes.isNotEmpty) {
          for (final ch in it.changes) {
            final key = ch.name.toLowerCase();
            if (classifyArtifactTier(ch.path.isNotEmpty ? ch.path : ch.name) ==
                ArtifactTier.finalProduct) {
              if (seenFinal.add(key)) finalCount++;
            } else {
              if (seenInter.add(key)) intermediateCount++;
            }
          }
        } else {
          final match =
              _filePathRx.firstMatch('${it.title ?? ''}\n${it.detail ?? ''}');
          if (match != null) {
            final p = match.group(1) ?? '';
            final key = shortLabel(p, 24).toLowerCase();
            if (classifyArtifactTier(p) == ArtifactTier.finalProduct &&
                (kind == TacticalOpKind.write || kind == TacticalOpKind.edit)) {
              if (seenFinal.add(key)) finalCount++;
            } else {
              if (seenInter.add(key)) intermediateCount++;
            }
          } else if (kind == TacticalOpKind.command &&
              _finalArtifactRx.hasMatch('${it.title ?? ''} ${it.detail ?? ''}')) {
            final key = shortLabel(it.title ?? it.text, 24).toLowerCase();
            if (seenFinal.add(key)) finalCount++;
          }
        }
      }
    }

    return BattleArtifactSummary(
      readOps: readOps,
      writeOps: writeOps,
      cmdOps: cmdOps,
      reasoningOps: reasoningOps,
      intermediateCount: intermediateCount,
      finalCount: finalCount,
      activeBgCount: activeBgCount,
    );
  }

  /// Build a spacious, uncluttered Single-Conversation Modern Warfare Battle Arena
  /// separating HQ, Combat Front, READ Recon Zone, WRITE Engineering Zone,
  /// Intermediate Supply Depot, and Final Deliverable Helipad — while keeping
  /// the **full** combat operations and artifacts lists for detailed inspection.
  static BattleArenaSnapshot buildArena({
    required BattleArmy army,
    required ThreadSnapshotData? snapshot,
    List<({String label, ThreadSnapshotData snapshot})> childSnapshots =
        const [],
  }) {
    const bounds = Rect.fromLTWH(0, 0, 1080, 680);
    const hqPos = Offset(128, 340);
    const radarPos = Offset(348, 128);
    const helipadPos = Offset(940, 520);

    final mergedSources = <({String? childLabel, ThreadSnapshotData snap})>[
      if (snapshot != null) (childLabel: null, snap: snapshot),
      for (final c in childSnapshots) (childLabel: c.label, snap: c.snapshot),
    ];

    final artifactMap = <String, _MutableArtifact>{};
    final allOps = <BattleOpDetail>[];
    final canvasCandidates = <({
      String id,
      TacticalOpKind kind,
      String label,
      String detail,
      bool active,
      bool failed,
      String? targetId,
      int add,
      int del,
    })>[];
    final seenItemIds = <String>{};
    var hasRealData = false;
    var orderCounter = 0;

    for (final source in mergedSources) {
      final items = source.snap.items;
      if (items.isNotEmpty) hasRealData = true;
      for (var i = items.length - 1; i >= 0; i--) {
        final it = items[i];
        if (!seenItemIds.add(it.id)) continue;
        if (it.kind != 'tool' &&
            it.kind != 'reasoning' &&
            it.kind != 'plan' &&
            it.kind != 'subagent' &&
            it.kind != 'error' &&
            it.changes.isEmpty) {
          continue;
        }

        final opKind = classifyItem(it);
        final isWriteOp =
            opKind == TacticalOpKind.write || opKind == TacticalOpKind.edit;
        final isReadOp = opKind == TacticalOpKind.read;
        String? primaryTargetId;
        var totalAdd = 0;
        var totalDel = 0;
        final changedFiles = <String>[];

        for (final ch in it.changes) {
          totalAdd += ch.additions;
          totalDel += ch.deletions;
          final fullPath = ch.path.isNotEmpty ? ch.path : ch.name;
          changedFiles.add(
            '$fullPath (+${ch.additions}/-${ch.deletions})',
          );
          final id = shortLabel(fullPath, 26).toLowerCase();
          primaryTargetId ??= id;
          final tier = classifyArtifactTier(fullPath);
          final a = artifactMap.putIfAbsent(
            id,
            () => _MutableArtifact(
              id: id,
              label: shortLabel(ch.name.isNotEmpty ? ch.name : fullPath, 16),
              path: fullPath,
              tier: tier,
            ),
          );
          a.isWrite = true;
          a.additions += ch.additions;
          a.deletions += ch.deletions;
          a.hits++;
          if (it.isRunning) a.active = true;
        }

        if (it.changes.isEmpty) {
          final blob = '${it.title ?? ''}\n${it.detail ?? ''}\n${it.text}';
          final matches = _filePathRx.allMatches(blob);
          if (matches.isNotEmpty) {
            final p = matches.first.group(1) ?? '';
            final id = shortLabel(p, 26).toLowerCase();
            primaryTargetId ??= id;
            final tier = isWriteOp
                ? classifyArtifactTier(p)
                : (opKind == TacticalOpKind.command &&
                        _finalArtifactRx.hasMatch(blob)
                    ? ArtifactTier.finalProduct
                    : ArtifactTier.intermediate);
            final a = artifactMap.putIfAbsent(
              id,
              () => _MutableArtifact(
                id: id,
                label: shortLabel(p, 16),
                path: p,
                tier: tier,
              ),
            );
            if (isReadOp) a.isRead = true;
            if (isWriteOp) a.isWrite = true;
            if (!isReadOp && !isWriteOp) {
              if (tier == ArtifactTier.finalProduct) {
                a.isWrite = true;
              } else {
                a.isRead = true;
              }
            }
            a.hits++;
            if (it.isRunning) a.active = true;
          } else if (opKind == TacticalOpKind.command &&
              _finalArtifactRx.hasMatch(blob)) {
            final lbl = shortLabel(it.title ?? it.text, 16);
            final id = 'final:$lbl'.toLowerCase();
            primaryTargetId = id;
            final a = artifactMap.putIfAbsent(
              id,
              () => _MutableArtifact(
                id: id,
                label: lbl,
                path: it.title ?? it.text,
                tier: ArtifactTier.finalProduct,
              ),
            );
            a.isWrite = true;
            a.hits++;
            if (it.isRunning) a.active = true;
          }
        }

        final rawCmd = _extractCmdPreview(it);
        final detailText = _extractDetailBody(it);
        if (allOps.length < 120) {
          allOps.add(BattleOpDetail(
            id: it.id,
            kind: opKind,
            label: shortLabel(rawCmd, 22),
            command: rawCmd,
            detail: detailText,
            status: it.status,
            active: it.isRunning,
            failed: it.status == 'failed' || it.kind == 'error',
            additions: totalAdd,
            deletions: totalDel,
            changedFiles: changedFiles,
            order: orderCounter++,
            fromChildLabel: source.childLabel,
          ));
        }

        if (canvasCandidates.length < 8) {
          canvasCandidates.add((
            id: it.id,
            kind: opKind,
            label: shortLabel(rawCmd, 15),
            detail: rawCmd,
            active: it.isRunning,
            failed: it.status == 'failed' || it.kind == 'error',
            targetId: primaryTargetId,
            add: totalAdd,
            del: totalDel,
          ));
        }
      }
    }

    // Prioritize running ops first on the detail list while keeping relative recency.
    allOps.sort((a, b) {
      if (a.active != b.active) return a.active ? -1 : 1;
      return a.order.compareTo(b.order);
    });

    if (canvasCandidates.isEmpty) {
      canvasCandidates.add((
        id: 'standby-main',
        kind: army.isFighting
            ? TacticalOpKind.command
            : (army.hasPendingPrompt
                ? TacticalOpKind.prompt
                : TacticalOpKind.plan),
        label: army.isFighting
            ? '前线作战中'
            : (army.hasPendingPrompt ? '等待指令' : '整备待命'),
        detail: army.rawTitle,
        active: army.isActiveVisual,
        failed: army.stance == ArmyStance.offline,
        targetId: null,
        add: army.cachedDiffAdd,
        del: army.cachedDiffDel,
      ));
    }

    final ops = <BattleOpSlot>[];
    for (var i = 0; i < canvasCandidates.length; i++) {
      final ro = canvasCandidates[i];
      final col = i ~/ 4;
      final row = i % 4;
      final x = 315.0 + col * 140.0 + (row.isOdd ? 16.0 : -8.0);
      final y = 225.0 + row * 94.0;
      ops.add(BattleOpSlot(
        id: ro.id,
        kind: ro.kind,
        label: ro.label,
        detail: ro.detail,
        active: ro.active,
        failed: ro.failed,
        x: x,
        y: y,
        targetId: ro.targetId,
        additions: ro.add,
        deletions: ro.del,
      ));
    }

    final sortedArtifacts = artifactMap.values.toList()
      ..sort((a, b) {
        if (a.active != b.active) return a.active ? -1 : 1;
        if (a.tier != b.tier) {
          return a.tier == ArtifactTier.finalProduct ? -1 : 1;
        }
        if (a.hits != b.hits) return b.hits.compareTo(a.hits);
        return a.label.compareTo(b.label);
      });

    final allArtifacts = sortedArtifacts.map((a) => a.freeze()).toList();

    final readList = <_MutableArtifact>[];
    final writeList = <_MutableArtifact>[];
    final interList = <_MutableArtifact>[];
    final finalList = <_MutableArtifact>[];

    for (final a in sortedArtifacts) {
      if (a.isWrite && a.tier == ArtifactTier.finalProduct) {
        if (finalList.length < 6) {
          finalList.add(a);
        } else if (writeList.length < 6) {
          writeList.add(a);
        }
      } else if (a.isWrite) {
        if (writeList.length < 6) writeList.add(a);
      } else if (a.tier == ArtifactTier.intermediate &&
          a.hits >= 2 &&
          interList.length < 6) {
        interList.add(a);
      } else if (a.isRead) {
        if (readList.length < 6) {
          readList.add(a);
        } else if (interList.length < 6) {
          interList.add(a);
        }
      } else {
        if (interList.length < 6) interList.add(a);
      }
    }

    final arenaArtifacts = <BattleArenaArtifact>[];
    final posById = <String, Offset>{};

    void placeGrid(
      List<_MutableArtifact> list,
      String zone,
      double startX,
      double startY,
      int cols,
      double dx,
      double dy,
    ) {
      for (var i = 0; i < list.length; i++) {
        final col = i % cols;
        final row = i ~/ cols;
        final p = Offset(startX + col * dx, startY + row * dy);
        posById[list[i].id] = p;
        arenaArtifacts.add(BattleArenaArtifact(
          node: list[i].freeze(),
          zone: zone,
          x: p.dx,
          y: p.dy,
        ));
      }
    }

    placeGrid(readList, 'read', 650, 128, 2, 165, 76);
    placeGrid(writeList, 'write', 650, 318, 2, 165, 76);
    placeGrid(interList, 'intermediate', 280, 560, 3, 148, 62);
    placeGrid(finalList, 'final', 670, 515, 2, 148, 72);

    final links = <BattleArenaLink>[];
    links.add(BattleArenaLink(
      x1: hqPos.dx + 28,
      y1: hqPos.dy - 22,
      x2: radarPos.dx - 18,
      y2: radarPos.dy + 12,
      kind: TacticalOpKind.reasoning,
      active: ops.any((o) => o.kind == TacticalOpKind.reasoning && o.active) ||
          army.isFighting,
    ));

    for (final op in ops) {
      links.add(BattleArenaLink(
        x1: hqPos.dx + 28,
        y1: hqPos.dy,
        x2: op.x - 18,
        y2: op.y,
        kind: op.kind == TacticalOpKind.read
            ? TacticalOpKind.read
            : TacticalOpKind.prompt,
        active: op.active || army.isFighting,
      ));
      if (op.targetId != null && posById.containsKey(op.targetId)) {
        final target = posById[op.targetId]!;
        final isFinal = finalList.any((f) => f.id == op.targetId);
        links.add(BattleArenaLink(
          x1: op.x + 18,
          y1: op.y,
          x2: target.dx - 20,
          y2: target.dy,
          kind: op.kind,
          active: op.active || army.isFighting,
          isFinal: isFinal,
        ));
      }
    }

    for (final f in arenaArtifacts.where((a) => a.zone == 'final')) {
      links.add(BattleArenaLink(
        x1: f.x,
        y1: f.y,
        x2: helipadPos.dx,
        y2: helipadPos.dy,
        kind: TacticalOpKind.plan,
        active: f.node.active || army.isFighting,
        isFinal: true,
      ));
    }

    final summary = summarizeMerged([
      for (final s in mergedSources) s.snap,
    ]);
    return BattleArenaSnapshot(
      army: army,
      bounds: bounds,
      hqPos: hqPos,
      radarPos: radarPos,
      helipadPos: helipadPos,
      ops: ops,
      artifacts: arenaArtifacts,
      links: links,
      summary: summary,
      allOps: allOps,
      allArtifacts: allArtifacts,
      sourceCount: math.max(1, mergedSources.length),
      hasRealData: hasRealData,
    );
  }

  static String _extractCmdPreview(ChatItem it) {
    final det = it.detail?.trim() ?? '';
    if (det.isNotEmpty) {
      final first = det
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      if (first.startsWith(r'$ ')) {
        return first.substring(2).trim();
      }
    }
    final t = it.title?.trim() ?? '';
    if (t.isNotEmpty && t != 'command_execution' && t != 'dynamic_tool') {
      return t;
    }
    return it.text.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  static String _extractDetailBody(ChatItem it) {
    final parts = <String>[];
    final det = it.detail?.trim() ?? '';
    final txt = it.text.trim();
    if (det.isNotEmpty) parts.add(det);
    if (txt.isNotEmpty && txt != det) parts.add(txt);
    final combined = parts.join('\n\n');
    if (combined.length <= 600) return combined;
    return '${combined.substring(0, 600)}…';
  }
}

class _MutableArtifact {
  _MutableArtifact({
    required this.id,
    required this.label,
    required this.path,
    required this.tier,
  });

  final String id;
  final String label;
  final String path;
  final ArtifactTier tier;
  bool isRead = false;
  bool isWrite = false;
  int additions = 0;
  int deletions = 0;
  int hits = 0;
  bool active = false;

  BattleArtifactNode freeze() => BattleArtifactNode(
        id: id,
        label: label,
        path: path,
        isRead: isRead,
        isWrite: isWrite,
        tier: tier,
        additions: additions,
        deletions: deletions,
        hits: math.max(1, hits),
        active: active,
      );
}
