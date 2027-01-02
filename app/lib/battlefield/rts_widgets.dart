import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';
import 'rts_models.dart';

/// Compact Red Alert–style **Top Command Strip** showing Credits, Power ratio,
/// unit/base count, and quick tactical actions.
class RtsTopHudBar extends StatelessWidget {
  const RtsTopHudBar({
    super.key,
    required this.world,
    required this.isSkirmish,
    required this.sfxEnabled,
    required this.sessionMode,
    required this.replayStep,
    required this.onBack,
    required this.onToggleSfx,
    required this.onCycleTime,
    required this.onFitWorld,
    required this.onOpenSettings,
    this.loadingArena = false,
  });

  final RtsWorld world;
  final bool isSkirmish;
  final bool sfxEnabled;
  final RtsSessionMode sessionMode;
  final int replayStep;
  final bool loadingArena;
  final VoidCallback onBack;
  final VoidCallback onToggleSfx;
  final VoidCallback onCycleTime;
  final VoidCallback onFitWorld;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final lowPower = world.isLowPower;
    final isReplay = sessionMode == RtsSessionMode.replay;
    final syncColor = isReplay
        ? const Color(0xFF38BDF8)
        : world.liveState.color;
    final syncLabel = isReplay
        ? '回放 $replayStep/${world.maxReplayStep}'
        : switch (world.liveState) {
            RtsLiveState.fighting => '实时·激战',
            RtsLiveState.waiting => '实时·待令',
            RtsLiveState.errorAlert => '实时·告警',
            RtsLiveState.ceasefire => '实时·停火',
          };
    final uniqueCount = world.units.length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0F1714).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isReplay
              ? const Color(0xFF0284C7).withValues(alpha: 0.85)
              : const Color(0xFF3F5243),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: '返回',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            icon: const Icon(Icons.arrow_back_rounded,
                color: Color(0xFFFEF3C7), size: 20),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        isSkirmish ? '红警沙盘' : '红警战场',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFFDE047),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: syncColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: syncColor.withValues(alpha: 0.65), width: 0.8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isReplay ? Icons.play_arrow_rounded : Icons.circle,
                            size: isReplay ? 10 : 6.5,
                            color: syncColor,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            syncLabel,
                            style: TextStyle(
                              color: syncColor,
                              fontSize: 9.2,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (loadingArena) ...[
                      const SizedBox(width: 6),
                      const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: Color(0xFF4ADE80),
                        ),
                      ),
                    ],
                  ],
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '\$${world.credits} · 电${world.powerProduced}/${world.powerUsed} · ${world.totalProjectCount}基地 · $uniqueCount单位',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: lowPower
                          ? const Color(0xFFF87171)
                          : const Color(0xFF86EFAC),
                      fontSize: 10.0,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          _HudIconBtn(
            tooltip: sfxEnabled ? '关闭音效' : '开启音效',
            icon: sfxEnabled
                ? Icons.volume_up_rounded
                : Icons.volume_off_rounded,
            color: sfxEnabled
                ? const Color(0xFF4ADE80)
                : const Color(0xFF6B7280),
            onTap: onToggleSfx,
          ),
          _HudIconBtn(
            tooltip: '切换光照',
            icon: Icons.wb_twilight_rounded,
            color: const Color(0xFFFDE047),
            onTap: onCycleTime,
          ),
          _HudIconBtn(
            tooltip: '适应全局视野',
            icon: Icons.center_focus_strong_rounded,
            color: const Color(0xFFCBD5E1),
            onTap: onFitWorld,
          ),
          _HudIconBtn(
            tooltip: '战场设置',
            icon: Icons.settings_rounded,
            color: const Color(0xFFFBBF24),
            onTap: onOpenSettings,
          ),
        ],
      ),
    );
  }
}

/// Compact single-line live phase & concrete action strip shown right under
/// [RtsModeStrip] so you can instantly tell what stage the focused conversation
/// is in and what concrete operation it just executed.
class RtsPhaseBanner extends StatelessWidget {
  const RtsPhaseBanner({
    super.key,
    required this.info,
    this.aiBadgeText,
    this.onFocus,
    this.onOpenDetails,
    this.onOpenChat,
  });

  final RtsConversationPhaseInfo info;
  final String? aiBadgeText;
  final VoidCallback? onFocus;
  final VoidCallback? onOpenDetails;
  final VoidCallback? onOpenChat;

  @override
  Widget build(BuildContext context) {
    final c = info.phase.color;
    final stepText = info.totalSteps > 0
        ? '${info.completedSteps}/${info.totalSteps}'
        : (info.turnCount > 0 ? '${info.turnCount}轮' : '待命');
    return Material(
      color: const Color(0xFF0C1512).withValues(alpha: 0.90),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onFocus ?? onOpenDetails,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 5, 6, 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.withValues(alpha: 0.45), width: 1.0),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.withValues(alpha: 0.72), width: 0.8),
                    ),
                    child: Text(
                      info.phase.shortLabel,
                      style: TextStyle(
                        color: c,
                        fontSize: 9.8,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    flex: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: Text(
                        info.armyTitle,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF8FAFC),
                          fontSize: 10.6,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  const Text(
                    ' · ',
                    style: TextStyle(color: Color(0xFF64748B), fontSize: 10.5),
                  ),
                  Expanded(
                    child: _RtsMarqueeText(
                      text: info.currentAction,
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 10.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (aiBadgeText != null && aiBadgeText!.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: const Color(0xFF34D399).withValues(alpha: 0.6),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        aiBadgeText!,
                        style: const TextStyle(
                          color: Color(0xFF6EE7B7),
                          fontSize: 9.0,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    stepText,
                    style: TextStyle(
                      color: c,
                      fontSize: 9.8,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (onOpenDetails != null)
                    InkWell(
                      onTap: onOpenDetails,
                      borderRadius: BorderRadius.circular(6),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        child: Icon(Icons.list_alt_rounded, size: 14, color: Color(0xFF7DD3FC)),
                      ),
                    ),
                  if (onOpenChat != null)
                    InkWell(
                      onTap: onOpenChat,
                      borderRadius: BorderRadius.circular(6),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        child: Icon(Icons.chat_bubble_outline_rounded, size: 13.5, color: Color(0xFF4ADE80)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 3.5),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: SizedBox(
                  height: 2.5,
                  child: LinearProgressIndicator(
                    value: info.progress.clamp(0.0, 1.0),
                    backgroundColor: const Color(0xFF1F2937),
                    valueColor: AlwaysStoppedAnimation<Color>(c),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HudIconBtn extends StatelessWidget {
  const _HudIconBtn({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 32),
      icon: Icon(icon, color: color, size: 19),
    );
  }
}

/// Interactive **Red Alert Radar Minimap** displaying live moving units, bases,
/// ore fields, and the active camera viewport rectangle.
class RtsMinimapWidget extends StatelessWidget {
  const RtsMinimapWidget({
    super.key,
    required this.world,
    required this.camera,
    required this.viewportSize,
    required this.selectedEntityId,
    required this.onJumpToWorld,
    required this.repaint,
    this.visibleFilter,
    this.cacheKey = 0,
    this.width = 116,
    this.height = 78,
  });

  final RtsWorld world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedEntityId;
  final void Function(double wx, double wy) onJumpToWorld;
  final Listenable repaint;
  final bool Function(RtsEntity e)? visibleFilter;
  final int cacheKey;
  final double width;
  final double height;

  void _handleTouch(Offset local) {
    final fx = (local.dx / width).clamp(0.0, 1.0);
    final fy = (local.dy / height).clamp(0.0, 1.0);
    final wx = world.bounds.left + fx * world.bounds.width;
    final wy = world.bounds.top + fy * world.bounds.height;
    onJumpToWorld(wx, wy);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (d) => _handleTouch(d.localPosition),
      onPanUpdate: (d) => _handleTouch(d.localPosition),
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: const Color(0xFF0A1410).withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF4ADE80).withValues(alpha: 0.55), width: 1.4),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.5),
              blurRadius: 8,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          painter: _RtsMinimapPainter(
            world: world,
            camera: camera,
            viewportSize: viewportSize,
            selectedEntityId: selectedEntityId,
            visibleFilter: visibleFilter,
            cacheKey: cacheKey,
            repaint: repaint,
          ),
        ),
      ),
    );
  }
}

class _RtsMinimapPainter extends CustomPainter {
  _RtsMinimapPainter({
    required this.world,
    required this.camera,
    required this.viewportSize,
    required this.selectedEntityId,
    this.visibleFilter,
    this.cacheKey = 0,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final RtsWorld world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedEntityId;
  final bool Function(RtsEntity e)? visibleFilter;
  final int cacheKey;

  // Reusable zero-allocation paints & batched point buffers (turns 3,800+
  // drawCircle calls + Paint allocations into ~5 batched GPU point calls!).
  static final Paint _mmFill = Paint()..style = PaintingStyle.fill;
  static final Paint _mmStroke = Paint()..style = PaintingStyle.stroke;
  static final Paint _mmPts = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  static int _lastCacheWorldHash = 0;
  static int _lastCacheKey = 0;
  static String? _lastCacheSelId;
  static Size _lastCacheSize = Size.zero;
  static int _lastBuildMs = 0;
  static final List<Offset> _resPts = [];
  static final List<Offset> _allyIdlePts = [];
  static final List<Offset> _allyActivePts = [];
  static final List<Offset> _allyPromptPts = [];
  static final List<Offset> _enemyPts = [];
  static final List<Offset> _selPts = [];

  @override
  void paint(Canvas canvas, Size size) {
    final b = world.bounds;
    final sx = size.width / math.max(1.0, b.width);
    final sy = size.height / math.max(1.0, b.height);

    // Subtle radar grid
    _mmStroke
      ..color = const Color(0xFF22C55E).withValues(alpha: 0.14)
      ..strokeWidth = 0.8;
    canvas.drawLine(
      Offset(size.width * 0.5, 0),
      Offset(size.width * 0.5, size.height),
      _mmStroke,
    );
    canvas.drawLine(
      Offset(0, size.height * 0.5),
      Offset(size.width, size.height * 0.5),
      _mmStroke,
    );

    // Base concrete pads
    _mmFill.color = const Color(0xFF64748B).withValues(alpha: 0.48);
    for (var i = 0; i < world.basePads.length; i++) {
      final pad = world.basePads[i].rect;
      canvas.drawRect(
        Rect.fromLTRB(
          (pad.left - b.left) * sx,
          (pad.top - b.top) * sy,
          (pad.right - b.left) * sx,
          (pad.bottom - b.top) * sy,
        ),
        _mmFill,
      );
    }

    // Water bodies
    _mmFill.color = const Color(0xFF0EA5E9).withValues(alpha: 0.35);
    for (var i = 0; i < world.waterBodies.length; i++) {
      final w = world.waterBodies[i];
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset((w.center.dx - b.left) * sx, (w.center.dy - b.top) * sy),
          width: w.rx * 2 * sx,
          height: w.ry * 2 * sy,
        ),
        _mmFill,
      );
    }

    // Rebuild batched unit/resource points at most ~6.5 Hz (camera box stays live at 60 FPS!).
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final worldSig = identityHashCode(world) ^
        (world.units.length << 4) ^
        (world.buildings.length << 12) ^
        (world.resources.length << 20);
    final needRebuild = worldSig != _lastCacheWorldHash ||
        cacheKey != _lastCacheKey ||
        selectedEntityId != _lastCacheSelId ||
        size != _lastCacheSize ||
        nowMs - _lastBuildMs >= 350;
    if (needRebuild) {
      _lastCacheWorldHash = worldSig;
      _lastCacheKey = cacheKey;
      _lastCacheSelId = selectedEntityId;
      _lastCacheSize = size;
      _lastBuildMs = nowMs;

      _resPts.clear();
      _allyIdlePts.clear();
      _allyActivePts.clear();
      _allyPromptPts.clear();
      _enemyPts.clear();
      _selPts.clear();

      for (var i = 0; i < world.resources.length; i++) {
        final r = world.resources[i];
        if (visibleFilter != null && !visibleFilter!(r)) continue;
        _resPts.add(Offset((r.x - b.left) * sx, (r.y - b.top) * sy));
      }
      for (var i = 0; i < world.units.length; i++) {
        final u = world.units[i];
        if (visibleFilter != null && !visibleFilter!(u)) continue;
        final pt = Offset((u.x - b.left) * sx, (u.y - b.top) * sy);
        if (u.id == selectedEntityId) {
          _selPts.add(pt);
        } else if (u.isEnemy) {
          _enemyPts.add(pt);
        } else if (u.hasPendingPrompt) {
          _allyPromptPts.add(pt);
        } else if (u.active) {
          _allyActivePts.add(pt);
        } else {
          _allyIdlePts.add(pt);
        }
      }
    }

    if (_resPts.isNotEmpty) {
      _mmPts
        ..color = const Color(0xFF38BDF8).withValues(alpha: 0.72)
        ..strokeWidth = 2.6;
      canvas.drawPoints(ui.PointMode.points, _resPts, _mmPts);
    }

    // Buildings (typically dozens, zero allocations)
    for (var i = 0; i < world.buildings.length; i++) {
      final bld = world.buildings[i];
      if (visibleFilter != null && !visibleFilter!(bld)) continue;
      final cx = (bld.x - b.left) * sx;
      final cy = (bld.y - b.top) * sy;
      final d = bld.isEnemy ? 5.0 : 4.0;
      _mmFill.color =
          bld.isEnemy ? const Color(0xFFF43F5E) : const Color(0xFFFDE047);
      canvas.drawRect(
        Rect.fromCenter(center: Offset(cx, cy), width: d, height: d),
        _mmFill,
      );
    }

    if (_allyIdlePts.isNotEmpty) {
      _mmPts
        ..color = const Color(0xFF64748B)
        ..strokeWidth = 2.4;
      canvas.drawPoints(ui.PointMode.points, _allyIdlePts, _mmPts);
    }
    if (_allyActivePts.isNotEmpty) {
      _mmPts
        ..color = const Color(0xFF4ADE80)
        ..strokeWidth = 3.0;
      canvas.drawPoints(ui.PointMode.points, _allyActivePts, _mmPts);
    }
    if (_allyPromptPts.isNotEmpty) {
      _mmPts
        ..color = const Color(0xFFFBBF24)
        ..strokeWidth = 3.4;
      canvas.drawPoints(ui.PointMode.points, _allyPromptPts, _mmPts);
    }
    if (_enemyPts.isNotEmpty) {
      _mmPts
        ..color = const Color(0xFFF43F5E)
        ..strokeWidth = 4.2;
      canvas.drawPoints(ui.PointMode.points, _enemyPts, _mmPts);
    }
    if (_selPts.isNotEmpty) {
      _mmPts
        ..color = Colors.white
        ..strokeWidth = 5.0;
      canvas.drawPoints(ui.PointMode.points, _selPts, _mmPts);
    }

    // Camera viewport box (always crisp and real-time at full gesture FPS!)
    final vr = camera.visibleWorldRect(viewportSize, margin: 0);
    final camRect = Rect.fromLTRB(
      ((vr.left - b.left) * sx).clamp(0.0, size.width),
      ((vr.top - b.top) * sy).clamp(0.0, size.height),
      ((vr.right - b.left) * sx).clamp(0.0, size.width),
      ((vr.bottom - b.top) * sy).clamp(0.0, size.height),
    );
    _mmStroke
      ..color = Colors.white.withValues(alpha: 0.88)
      ..strokeWidth = 1.2;
    canvas.drawRect(camRect, _mmStroke);
  }

  @override
  bool shouldRepaint(covariant _RtsMinimapPainter old) =>
      old.world != world || old.selectedEntityId != selectedEntityId;
}

/// Sleek Red Alert **Entity Inspector Card** displaying real numeric stats
/// (HP, Armor, ATK, Range, Speed, Cargo/Build/Power, Rank, Kills) and direct
/// tactical commands for ANY selected building, unit, or resource.
class RtsEntityInspector extends StatelessWidget {
  const RtsEntityInspector({
    super.key,
    required this.entity,
    required this.isFollowing,
    required this.isSkirmish,
    required this.commandMode,
    required this.onToggleFollow,
    required this.onToggleCommandMode,
    required this.onDemoSalvo,
    required this.onClose,
    this.world,
    this.onEnterSkirmish,
    this.onOpenDetails,
    this.onOpenChat,
    this.onOpenFile,
    this.onJumpToChatItem,
    this.onSelectLeader,
    this.multiSelectedCount = 0,
    this.onDamageEntity,
    this.onRepairEntity,
    this.onDestroyEntity,
  });

  final RtsEntity entity;
  final RtsWorld? world;
  final bool isFollowing;
  final bool isSkirmish;
  final bool commandMode;
  final VoidCallback onToggleFollow;
  final VoidCallback onToggleCommandMode;
  final VoidCallback onDemoSalvo;
  final VoidCallback onClose;
  final VoidCallback? onEnterSkirmish;
  final VoidCallback? onOpenDetails;
  final VoidCallback? onOpenChat;
  final VoidCallback? onOpenFile;
  final VoidCallback? onJumpToChatItem;
  final VoidCallback? onSelectLeader;
  final int multiSelectedCount;
  final VoidCallback? onDamageEntity;
  final VoidCallback? onRepairEntity;
  final VoidCallback? onDestroyEntity;

  @override
  Widget build(BuildContext context) {
    final s = entity.stats;
    final rankStars = s.rank > 0 ? ' ${RtsStats.formatRankStars(s.rank)}' : '';
    final isBuildSite = entity.resourceKind == RtsResourceKind.constructionSite;
    final hasCargo = s.maxCargo > 0 && !isBuildSite;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0E1713).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: entity.accentColor.withValues(alpha: 0.72),
          width: 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header (close button placed cleanly on the left so right-edge floating balls never cover it!)
          Row(
            children: [
              InkWell(
                onTap: onClose,
                borderRadius: BorderRadius.circular(12),
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close_rounded, color: Color(0xFFCBD5E1), size: 17),
                ),
              ),
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: entity.accentColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: entity.accentColor.withValues(alpha: 0.7),
                  ),
                ),
                child: Text(
                  entity.typeLabel,
                  style: TextStyle(
                    color: entity.accentColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: InkWell(
                  onTap: () => showRtsEntitySuperDetailSheet(
                    context,
                    entity: entity,
                    world: world,
                    onDemoSalvo: onDemoSalvo,
                    onEnterSkirmish: onEnterSkirmish,
                    onOpenDetails: onOpenDetails,
                    onOpenChat: onOpenChat,
                    onOpenFile: onOpenFile,
                    onJumpToChatItem: onJumpToChatItem,
                    onSelectLeader: onSelectLeader,
                  ),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Row(
                      children: [
                        Expanded(
                          child: _RtsMarqueeText(
                            text: '${entity.displayFullName}$rankStars',
                            style: const TextStyle(
                              color: Color(0xFFF8FAFC),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.open_in_full_rounded,
                          size: 12.5,
                          color: Color(0xFF94A3B8),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              if (multiSelectedCount > 1)
                _StateBadge('框选 $multiSelectedCount', const Color(0xFF22D3EE)),
              if (entity.isRetreating)
                _StateBadge('撤离退场', const Color(0xFF94A3B8))
              else if (entity.deployProgress < 0.95)
                _StateBadge('进场部署', const Color(0xFF38BDF8))
              else if (entity.isEnemy)
                _StateBadge('敌军·交战', const Color(0xFFF43F5E))
              else if (entity.lifecycle == RtsEntityLifecycle.critical)
                _StateBadge('危急', const Color(0xFFEF4444))
              else if (entity.lifecycle == RtsEntityLifecycle.degraded)
                _StateBadge('受损', const Color(0xFFFBBF24))
              else if (entity.isFailed)
                _StateBadge('战损', const Color(0xFFEF4444))
              else if (entity.hasPendingPrompt)
                _StateBadge('待令', const Color(0xFFFBBF24))
              else if (entity.isLiveActive)
                _StateBadge('执行中', const Color(0xFF4ADE80))
              else if (entity.isCompleted)
                _StateBadge('已停火·完工', const Color(0xFF94A3B8)),
            ],
          ),
          // Self-explanatory role / squad summary line (marquee + tap for Super Detail)
          Builder(builder: (context) {
            final role = _describeEntityRole(entity, world);
            return InkWell(
              onTap: () => showRtsEntitySuperDetailSheet(
                context,
                entity: entity,
                world: world,
                onDemoSalvo: onDemoSalvo,
                onEnterSkirmish: onEnterSkirmish,
                onOpenDetails: onOpenDetails,
                onOpenChat: onOpenChat,
                onOpenFile: onOpenFile,
                onJumpToChatItem: onJumpToChatItem,
                onSelectLeader: onSelectLeader,
              ),
              borderRadius: BorderRadius.circular(5),
              child: Padding(
                padding: const EdgeInsets.only(top: 3, bottom: 1, left: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: role.color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: role.color.withValues(alpha: 0.45),
                              width: 0.7,
                            ),
                          ),
                          child: Text(
                            role.badge,
                            style: TextStyle(
                              color: role.color,
                              fontSize: 9.2,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _RtsMarqueeText(
                            text: role.summary,
                            style: const TextStyle(
                              color: Color(0xFFCBD5E1),
                              fontSize: 10.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Text(
                          '详情',
                          style: TextStyle(
                            color: Color(0xFF64748B),
                            fontSize: 9.0,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 11,
                          color: Color(0xFF64748B),
                        ),
                      ],
                    ),
                    if (entity.armyRef != null)
                      Builder(builder: (_) {
                        final phaseInfo = world?.phaseByArmyKey[entity.armyRef!.key];
                        if (phaseInfo == null) return const SizedBox.shrink();
                        final pc = phaseInfo.phase.color;
                        return Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
                                decoration: BoxDecoration(
                                  color: pc.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(3.5),
                                  border: Border.all(color: pc.withValues(alpha: 0.55), width: 0.6),
                                ),
                                child: Text(
                                  '阶段·${phaseInfo.phase.shortLabel}',
                                  style: TextStyle(
                                    color: pc,
                                    fontSize: 8.8,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: _RtsMarqueeText(
                                  text: phaseInfo.recentActions.isNotEmpty
                                      ? phaseInfo.recentActions.join(' ← ')
                                      : phaseInfo.currentAction,
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 9.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 5),
          // Primary HP & secondary bar
          Row(
            children: [
              Expanded(
                child: _MiniStatBar(
                  label: 'HP ${s.hp.round()}/${s.maxHp.round()}',
                  ratio: s.hpRatio,
                  color: s.hpRatio > 0.6
                      ? const Color(0xFF4ADE80)
                      : (s.hpRatio > 0.3 ? const Color(0xFFFBBF24) : const Color(0xFFEF4444)),
                ),
              ),
              if (s.maxShield > 0) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: _MiniStatBar(
                    label: '护盾 ${s.shield.round()}/${s.maxShield.round()}',
                    ratio: s.shieldRatio,
                    color: const Color(0xFF38BDF8),
                  ),
                ),
              ] else if (hasCargo) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: _MiniStatBar(
                    label: '载荷 ${s.cargo.round()}/${s.maxCargo.round()}',
                    ratio: s.cargoRatio,
                    color: entity.isFinal
                        ? const Color(0xFF34D399)
                        : const Color(0xFFFBBF24),
                  ),
                ),
              ] else if (isBuildSite) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: _MiniStatBar(
                    label: '施工 ${(s.buildProgress * 100).round()}%',
                    ratio: s.buildProgress,
                    color: const Color(0xFF38BDF8),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          // Crisp numeric stats pills
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _StatChip('护甲', '${s.armor}'),
              if (entity.hasSavedPose)
                _StatChip('位置', '已存', color: const Color(0xFF4ADE80)),
              if (entity.stackCount > 1)
                _StatChip('累计', '${entity.stackCount}次',
                    color: const Color(0xFFFDE047)),
              if (entity.spawnOrder > 0)
                _StatChip('时间轴', '#${entity.spawnOrder}',
                    color: const Color(0xFF38BDF8)),
              if (s.attack > 0) _StatChip('火力', '${s.attack}'),
              if (s.range > 0) _StatChip('射程', '${s.range.round()}'),
              if (s.speed > 0) _StatChip('速度', '${s.speed.round()}'),
              if (entity.ttlSeconds != null)
                _StatChip(
                  '寿命',
                  '${(entity.ttlSeconds! - entity.ageSeconds).clamp(0, 9999).round()}s',
                  color: const Color(0xFFFCA5A5),
                ),
              if (s.powerDelta != 0)
                _StatChip(
                  '电力',
                  s.powerDelta > 0 ? '+${s.powerDelta}' : '${s.powerDelta}',
                  color: s.powerDelta > 0
                      ? const Color(0xFF38BDF8)
                      : const Color(0xFFFCA5A5),
                ),
              if (s.kills > 0) _StatChip('战果', '${s.kills}'),
              if (s.additions > 0 || s.deletions > 0)
                _StatChip('差异', '+${s.additions}/-${s.deletions}',
                    color: const Color(0xFF34D399)),
            ],
          ),
          const SizedBox(height: 8),
          // Action Buttons
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (onSelectLeader != null) ...[
                  _ActionBtn(
                    label: '选中领队',
                    icon: Icons.military_tech_rounded,
                    color: const Color(0xFFFEF08A),
                    active: true,
                    onTap: onSelectLeader!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (entity.isUnit) ...[
                  _ActionBtn(
                    label: commandMode ? '持续机动中(点退出)' : '持续机动指令',
                    icon: Icons.near_me_rounded,
                    color: commandMode
                        ? const Color(0xFF4ADE80)
                        : const Color(0xFF38BDF8),
                    active: commandMode,
                    onTap: onToggleCommandMode,
                  ),
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: isFollowing ? '取消跟随' : '跟随镜头',
                    icon: Icons.my_location_rounded,
                    color: isFollowing
                        ? const Color(0xFFFDE047)
                        : const Color(0xFFCBD5E1),
                    active: isFollowing,
                    onTap: onToggleFollow,
                  ),
                  const SizedBox(width: 6),
                ],
                _ActionBtn(
                  label: '演练开火',
                  icon: Icons.auto_awesome_rounded,
                  color: const Color(0xFFFB923C),
                  onTap: onDemoSalvo,
                ),
                if (onEnterSkirmish != null && !isSkirmish) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '进入沙盘',
                    icon: Icons.zoom_in_map_rounded,
                    color: const Color(0xFFFDE047),
                    active: true,
                    onTap: onEnterSkirmish!,
                  ),
                ],
                if (onOpenDetails != null) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '战况明细',
                    icon: Icons.list_alt_rounded,
                    color: const Color(0xFF38BDF8),
                    onTap: onOpenDetails!,
                  ),
                ],
                if (onOpenChat != null) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '进入对话',
                    icon: Icons.chat_bubble_outline_rounded,
                    color: const Color(0xFF4ADE80),
                    onTap: onOpenChat!,
                  ),
                ],
                if (onDamageEntity != null) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '破坏-150',
                    icon: Icons.local_fire_department_rounded,
                    color: const Color(0xFFFB923C),
                    onTap: onDamageEntity!,
                  ),
                ],
                if (onRepairEntity != null) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '维修',
                    icon: Icons.build_rounded,
                    color: const Color(0xFF34D399),
                    onTap: onRepairEntity!,
                  ),
                ],
                if (onDestroyEntity != null) ...[
                  const SizedBox(width: 6),
                  _ActionBtn(
                    label: '销毁',
                    icon: Icons.delete_forever_rounded,
                    color: const Color(0xFFEF4444),
                    onTap: onDestroyEntity!,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniStatBar extends StatelessWidget {
  const _MiniStatBar({
    required this.label,
    required this.ratio,
    required this.color,
  });

  final String label;
  final double ratio;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFFCBD5E1),
            fontSize: 9.8,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 5,
            child: LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0),
              backgroundColor: const Color(0xFF1F2937),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
      ],
    );
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip(this.label, this.value, {this.color});
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF1E2924),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFF33473A)),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label ',
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10),
            ),
            TextSpan(
              text: value,
              style: TextStyle(
                color: color ?? const Color(0xFFF1F5F9),
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active
          ? color.withValues(alpha: 0.26)
          : const Color(0xFF1A2520),
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: color.withValues(alpha: active ? 0.9 : 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13.5, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.white : const Color(0xFFE2E8F0),
                  fontSize: 11.2,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact pill bar below the top HUD for switching Theater layout modes or
/// quickly viewing Skirmish summaries (`返回全局战区`, `战况明细`, etc.).
class RtsModeStrip extends StatelessWidget {
  const RtsModeStrip({
    super.key,
    required this.isSkirmish,
    required this.layoutMode,
    required this.sessionMode,
    required this.onSelectLayout,
    required this.onSelectSessionMode,
    required this.onReturnTheater,
    required this.onOpenDetails,
    required this.onToggleCommandHint,
    required this.commandMode,
    this.arrangeMode = false,
    this.onToggleArrangeMode,
    this.onAutoArrange,
    this.onOpenAiConsole,
    this.onOpenAssetIndex,
    this.assetIssueCount = 0,
    this.onFitAll,
    this.onJumpNextBattle,
    this.onJumpPrevBattle,
    this.activeBattleCount = 0,
    this.activeBattleIndex = 0,
    this.unifiedMode = false,
    this.backgroundRecordingEnabled = true,
    this.onToggleBackgroundRecording,
    this.deduplicatedCount = 0,
    this.mergedOpCount = 0,
    this.hasReplayTimeline = false,
  });

  final bool isSkirmish;
  final BattleLayoutMode layoutMode;
  final RtsSessionMode sessionMode;
  final ValueChanged<BattleLayoutMode> onSelectLayout;
  final ValueChanged<RtsSessionMode> onSelectSessionMode;
  final VoidCallback onReturnTheater;
  final VoidCallback onOpenDetails;
  final VoidCallback onToggleCommandHint;
  final bool commandMode;
  final bool arrangeMode;
  final VoidCallback? onToggleArrangeMode;
  final VoidCallback? onAutoArrange;
  final VoidCallback? onOpenAiConsole;
  final VoidCallback? onOpenAssetIndex;
  final int assetIssueCount;
  final VoidCallback? onFitAll;
  final VoidCallback? onJumpNextBattle;
  final VoidCallback? onJumpPrevBattle;
  final int activeBattleCount;
  final int activeBattleIndex;
  final bool unifiedMode;
  final bool backgroundRecordingEnabled;
  final VoidCallback? onToggleBackgroundRecording;
  final int deduplicatedCount;
  final int mergedOpCount;
  final bool hasReplayTimeline;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: unifiedMode
            ? [
                if (onOpenAiConsole != null) ...[
                  _ModeChip(
                    label: '指挥台/AI',
                    selected: true,
                    accent: const Color(0xFF4ADE80),
                    onTap: onOpenAiConsole!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onOpenAssetIndex != null) ...[
                  _ModeChip(
                    label: assetIssueCount > 0 ? '资产库·$assetIssueCount' : '资产库',
                    selected: false,
                    accent: const Color(0xFF67E8F9),
                    onTap: onOpenAssetIndex!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onToggleBackgroundRecording != null) ...[
                  _ModeChip(
                    label: backgroundRecordingEnabled ? '● 后台录制开' : '○ 后台录制关',
                    selected: backgroundRecordingEnabled,
                    accent: backgroundRecordingEnabled
                        ? const Color(0xFF22C55E)
                        : const Color(0xFF94A3B8),
                    onTap: onToggleBackgroundRecording!,
                  ),
                  const SizedBox(width: 6),
                ],
                _SessionTogglePill(
                  mode: sessionMode,
                  replayEnabled: hasReplayTimeline,
                  onChanged: onSelectSessionMode,
                ),
                const SizedBox(width: 6),
                if (onFitAll != null) ...[
                  _ModeChip(
                    label: '定位全图',
                    selected: false,
                    accent: const Color(0xFFFDE047),
                    onTap: onFitAll!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onJumpNextBattle != null) ...[
                  _HotspotSwitchPill(
                    count: activeBattleCount,
                    index: activeBattleIndex,
                    onNext: onJumpNextBattle!,
                    onPrev: onJumpPrevBattle ?? onJumpNextBattle!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onToggleArrangeMode != null &&
                    sessionMode == RtsSessionMode.live) ...[
                  _ModeChip(
                    label: arrangeMode ? '排布中(拖单位)' : '自由布阵',
                    selected: arrangeMode,
                    accent: const Color(0xFFFBBF24),
                    onTap: onToggleArrangeMode!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onAutoArrange != null &&
                    sessionMode == RtsSessionMode.live) ...[
                  _ModeChip(
                    label: '自动布阵',
                    selected: false,
                    accent: const Color(0xFF34D399),
                    onTap: onAutoArrange!,
                  ),
                  const SizedBox(width: 6),
                ],
                _ModeChip(
                  label: commandMode ? '持续机动发令中' : '持续机动模式',
                  selected: commandMode,
                  accent: const Color(0xFF38BDF8),
                  onTap: onToggleCommandHint,
                ),
                const SizedBox(width: 6),
                _ModeChip(
                  label: '战况明细',
                  selected: false,
                  accent: const Color(0xFF7DD3FC),
                  onTap: onOpenDetails,
                ),
                if (deduplicatedCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1714).withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF33473A)),
                    ),
                    child: Text(
                      '已去重 $deduplicatedCount',
                      style: const TextStyle(
                        color: Color(0xFF86EFAC),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ]
            : isSkirmish
            ? [
                _ModeChip(
                  label: '← 返回全局战区',
                  selected: true,
                  accent: const Color(0xFFFDE047),
                  onTap: onReturnTheater,
                ),
                const SizedBox(width: 6),
                _SessionTogglePill(
                  mode: sessionMode,
                  replayEnabled: hasReplayTimeline,
                  onChanged: onSelectSessionMode,
                ),
                if (onToggleArrangeMode != null &&
                    sessionMode == RtsSessionMode.live) ...[
                  const SizedBox(width: 6),
                  _ModeChip(
                    label: arrangeMode ? '排布中(拖单位)' : '自由布阵',
                    selected: arrangeMode,
                    accent: const Color(0xFFFBBF24),
                    onTap: onToggleArrangeMode!,
                  ),
                ],
                if (onAutoArrange != null &&
                    sessionMode == RtsSessionMode.live) ...[
                  const SizedBox(width: 6),
                  _ModeChip(
                    label: '自动布阵',
                    selected: false,
                    accent: const Color(0xFF34D399),
                    onTap: onAutoArrange!,
                  ),
                ],
                const SizedBox(width: 6),
                _ModeChip(
                  label: '战况明细',
                  selected: false,
                  accent: const Color(0xFF38BDF8),
                  onTap: onOpenDetails,
                ),
                const SizedBox(width: 6),
                _ModeChip(
                  label: commandMode ? '持续机动发令中' : '持续机动模式',
                  selected: commandMode,
                  accent: const Color(0xFF4ADE80),
                  onTap: onToggleCommandHint,
                ),
                if (mergedOpCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1714).withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF33473A)),
                    ),
                    child: Text(
                      '合并重复 $mergedOpCount',
                      style: const TextStyle(
                        color: Color(0xFF86EFAC),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ]
            : [
                for (final mode in BattleLayoutMode.values) ...[
                  _ModeChip(
                    label: mode.label,
                    selected: mode == layoutMode,
                    accent: const Color(0xFFFDE047),
                    onTap: () => onSelectLayout(mode),
                  ),
                  const SizedBox(width: 6),
                ],
                if (onToggleArrangeMode != null) ...[
                  _ModeChip(
                    label: arrangeMode ? '排布中(拖单位)' : '自由布阵',
                    selected: arrangeMode,
                    accent: const Color(0xFFFBBF24),
                    onTap: onToggleArrangeMode!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (onAutoArrange != null) ...[
                  _ModeChip(
                    label: '自动布阵',
                    selected: false,
                    accent: const Color(0xFF34D399),
                    onTap: onAutoArrange!,
                  ),
                  const SizedBox(width: 6),
                ],
                if (deduplicatedCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1714).withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF33473A)),
                    ),
                    child: Text(
                      '已去重 $deduplicatedCount',
                      style: const TextStyle(
                        color: Color(0xFF86EFAC),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
      ),
    );
  }
}

class _StateBadge extends StatelessWidget {
  const _StateBadge(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 9.8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _SessionTogglePill extends StatelessWidget {
  const _SessionTogglePill({
    required this.mode,
    required this.replayEnabled,
    required this.onChanged,
  });

  final RtsSessionMode mode;
  final bool replayEnabled;
  final ValueChanged<RtsSessionMode> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget seg(RtsSessionMode m, Color accent) {
      final sel = mode == m;
      final enabled = m == RtsSessionMode.live || replayEnabled;
      return GestureDetector(
        onTap: enabled ? () => onChanged(m) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: sel ? accent.withValues(alpha: 0.28) : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Text(
            m.label,
            style: TextStyle(
              color: !enabled
                  ? const Color(0xFF475569)
                  : (sel ? accent : const Color(0xFFCBD5E1)),
              fontSize: 11.2,
              fontWeight: sel ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0xFF0F1714).withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF3B4D41)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          seg(RtsSessionMode.live, const Color(0xFF4ADE80)),
          seg(RtsSessionMode.replay, const Color(0xFF38BDF8)),
        ],
      ),
    );
  }
}

/// Sleek bottom-edge **Chronological Replay Timeline Scrubber** shown in
/// [RtsSessionMode.replay].
class RtsReplayBar extends StatelessWidget {
  const RtsReplayBar({
    super.key,
    required this.world,
    required this.currentStep,
    required this.playing,
    required this.speed,
    required this.onTogglePlay,
    required this.onCycleSpeed,
    required this.onSeek,
    required this.onExitReplay,
  });

  final RtsWorld world;
  final int currentStep;
  final bool playing;
  final double speed;
  final VoidCallback onTogglePlay;
  final VoidCallback onCycleSpeed;
  final ValueChanged<int> onSeek;
  final VoidCallback onExitReplay;

  @override
  Widget build(BuildContext context) {
    final maxStep = world.maxReplayStep;
    RtsReplayEvent? activeEv;
    for (final ev in world.replayTimeline) {
      if (ev.step == currentStep) {
        activeEv = ev;
        break;
      }
    }
    final beatText = currentStep == 0
        ? '#0 基地展开'
        : (activeEv != null
            ? '#${activeEv.step} ${activeEv.label}'
            : '#$currentStep/$maxStep');
    final speedLabel = speed == speed.roundToDouble()
        ? '${speed.toInt()}x'
        : '${speed}x';

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
      decoration: BoxDecoration(
        color: const Color(0xFF0A1418).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFF38BDF8).withValues(alpha: 0.72),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.5),
            blurRadius: 10,
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: maxStep > 0 ? onTogglePlay : null,
            tooltip: playing ? '暂停回放' : '播放回放',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            icon: Icon(
              playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
              color: const Color(0xFF38BDF8),
              size: 26,
            ),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        beatText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: activeEv?.accent ?? const Color(0xFFFDE047),
                          fontSize: 10.6,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$currentStep/$maxStep',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 9.8,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  height: 20,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                      activeTrackColor: const Color(0xFF38BDF8),
                      inactiveTrackColor: const Color(0xFF1E293B),
                      thumbColor: const Color(0xFFFDE047),
                    ),
                    child: Slider(
                      min: 0,
                      max: math.max(1, maxStep).toDouble(),
                      divisions: maxStep > 0 ? maxStep : 1,
                      value: currentStep.clamp(0, math.max(1, maxStep)).toDouble(),
                      onChanged: maxStep > 0 ? (v) => onSeek(v.round()) : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: onCycleSpeed,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.5)),
              ),
              child: Text(
                speedLabel,
                style: const TextStyle(
                  color: Color(0xFF7DD3FC),
                  fontSize: 10.2,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: onExitReplay,
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: Icon(Icons.close_rounded, color: Color(0xFF94A3B8), size: 17),
            ),
          ),
        ],
      ),
    );
  }
}

class _HotspotSwitchPill extends StatelessWidget {
  const _HotspotSwitchPill({
    required this.count,
    required this.index,
    required this.onNext,
    required this.onPrev,
  });

  final int count;
  final int index;
  final VoidCallback onNext;
  final VoidCallback onPrev;

  @override
  Widget build(BuildContext context) {
    final active = count > 0;
    final accent = active ? const Color(0xFFF97316) : const Color(0xFF94A3B8);
    final label = count <= 0
        ? '定位激战'
        : (count == 1 ? '激战定位' : '激战 ${(index % count) + 1}/$count');

    return Container(
      decoration: BoxDecoration(
        color: active
            ? const Color(0xFF2B130B).withValues(alpha: 0.92)
            : const Color(0xFF0F1714).withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active ? accent.withValues(alpha: 0.85) : const Color(0xFF33473A),
          width: active ? 1.15 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (count > 1)
            InkWell(
              onTap: onPrev,
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(14)),
              child: const Padding(
                padding: EdgeInsets.fromLTRB(6, 5, 3, 5),
                child: Icon(
                  Icons.chevron_left_rounded,
                  size: 15,
                  color: Color(0xFFFDBA74),
                ),
              ),
            ),
          InkWell(
            onTap: onNext,
            borderRadius: BorderRadius.horizontal(
              left: Radius.circular(count > 1 ? 0 : 14),
              right: Radius.circular(count > 1 ? 0 : 14),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: count > 1 ? 4 : 9,
                vertical: 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.local_fire_department_rounded,
                    size: 13,
                    color: accent,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    label,
                    style: TextStyle(
                      color: active ? const Color(0xFFFFEDD5) : const Color(0xFFCBD5E1),
                      fontSize: 10.6,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (count > 1)
            InkWell(
              onTap: onNext,
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(14)),
              child: const Padding(
                padding: EdgeInsets.fromLTRB(3, 5, 6, 5),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 15,
                  color: Color(0xFFFDBA74),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.24)
              : const Color(0xFF0F1714).withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? accent : const Color(0xFF3B4D41),
            width: selected ? 1.2 : 0.9,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? accent : const Color(0xFFE2E8F0),
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Pure-Flutter auto-scrolling horizontal marquee for overflowing HUD labels.
/// Stays completely idle (zero timers/animations) when text fits naturally.
class _RtsMarqueeText extends StatefulWidget {
  const _RtsMarqueeText({
    required this.text,
    required this.style,
  });

  final String text;
  final TextStyle style;

  @override
  State<_RtsMarqueeText> createState() => _RtsMarqueeTextState();
}

class _RtsMarqueeTextState extends State<_RtsMarqueeText> {
  final ScrollController _scroll = ScrollController();
  Timer? _timer;
  bool _forward = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scheduleNext(pauseMs: 1100));
  }

  @override
  void didUpdateWidget(covariant _RtsMarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _timer?.cancel();
      _forward = true;
      if (_scroll.hasClients) _scroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) => _scheduleNext(pauseMs: 1100));
    }
  }

  void _scheduleNext({required int pauseMs}) {
    _timer?.cancel();
    if (!mounted || !_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (max <= 2.0) return; // Text fits completely — stay idle!

    _timer = Timer(Duration(milliseconds: pauseMs), () {
      if (!mounted || !_scroll.hasClients) return;
      final extent = _scroll.position.maxScrollExtent;
      if (extent <= 2.0) return;
      final target = _forward ? extent : 0.0;
      final dist = (_scroll.offset - target).abs();
      final ms = (dist / 0.042).round().clamp(900, 9000);
      _scroll
          .animateTo(
            target,
            duration: Duration(milliseconds: ms),
            curve: Curves.linear,
          )
          .whenComplete(() {
        if (!mounted) return;
        _forward = !_forward;
        _scheduleNext(pauseMs: 1200);
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Text(
        widget.text,
        maxLines: 1,
        softWrap: false,
        style: widget.style,
      ),
    );
  }
}

class _EntityRoleInfo {
  const _EntityRoleInfo({
    required this.badge,
    required this.color,
    required this.summary,
    required this.explanation,
  });

  final String badge;
  final Color color;
  final String summary;
  final String explanation;
}

_EntityRoleInfo _describeEntityRole(RtsEntity entity, RtsWorld? world) {
  final army = entity.armyRef;
  if (entity.id.startsWith('army:')) {
    final subOps = (world == null || army == null)
        ? 0
        : world.inlineUnitCountOf(army.key);
    final satCount = army?.satellites.length ?? 0;
    final parts = <String>[
      if (army != null) '项目 ${army.projectLabel}',
      '主车代表整个对话',
      if (satCount > 0) '含 $satCount 绑定子任务',
      if (subOps > 0) '周围 $subOps 个操作兵种',
      entity.subtitle.contains('·') ? entity.subtitle.split('·').last.trim() : entity.subtitle,
    ];
    return _EntityRoleInfo(
      badge: '对话主车',
      color: const Color(0xFF38BDF8),
      summary: parts.join(' · '),
      explanation:
          '这辆主战单位不是单轮对话，而是整个对话（军团）的指挥主车。周围以相同对话前缀部署的小单位才是该对话里的具体操作（测试、构建、读写、侦察、报错护卫等）；绑定进来的 Codex 子线程会折叠计入本车小队人数（×${entity.squadSize}）。',
    );
  }
  if (entity.id.startsWith('inl:')) {
    return _EntityRoleInfo(
      badge: '操作子兵',
      color: const Color(0xFFFBBF24),
      summary: entity.subtitle,
      explanation:
          '该单位属于某个对话内部的具体语义操作兵种（如实弹测试火炮、代码焊接工程师、读文件侦察机等）。重复执行的同类操作会自动合并为单个老兵单位并提升星级与血量。',
    );
  }
  if (entity.id.startsWith('gfile:')) {
    return _EntityRoleInfo(
      badge: '共享文件',
      color: const Color(0xFF34D399),
      summary: entity.subtitle,
      explanation:
          '这是跨对话全局唯一的文件/产物节点。无论有多少个对话同时读或改这个文件，地图上都只保留这 1 个节点，方便直观看出多个对话是否在协作或并发修改同一处代码。',
    );
  }
  if (entity.isEnemy) {
    return _EntityRoleInfo(
      badge: '敌方单位',
      color: const Color(0xFFF43F5E),
      summary: entity.subtitle,
      explanation:
          '真实失败/异常或指挥台生成的敌对单位/掩体，会主动锁定我方并触发防卫炮塔开火、护盾损耗、击毁赏金与经验升级。',
    );
  }
  if (entity.isBuilding) {
    return _EntityRoleInfo(
      badge: '基地设施',
      color: const Color(0xFFFDE047),
      summary: entity.subtitle,
      explanation:
          '项目集团军的功能建筑（基地车/电厂/雷达/矿厂/战车厂/停机坪/船坞/实验室/防卫炮塔），承担电力、研发、生产和自动防空反击职能。',
    );
  }
  return _EntityRoleInfo(
    badge: entity.isResource ? '资源/靶标' : '独立实体',
    color: entity.accentColor,
    summary: entity.subtitle,
    explanation: '拥有独立坐标、血量、护甲与生命周期的战场实体，可点击、机动、演练或查看完整明细。',
  );
}

/// Full-detail modal bottom sheet displaying untruncated title, role/squad
/// explanation, complete numeric stats, spatial metadata, and linked sub-units.
Future<void> showRtsEntitySuperDetailSheet(
  BuildContext context, {
  required RtsEntity entity,
  RtsWorld? world,
  VoidCallback? onDemoSalvo,
  VoidCallback? onEnterSkirmish,
  VoidCallback? onOpenDetails,
  VoidCallback? onOpenChat,
  VoidCallback? onOpenFile,
  VoidCallback? onJumpToChatItem,
  VoidCallback? onSelectLeader,
}) {
  final s = entity.stats;
  final role = _describeEntityRole(entity, world);
  final army = entity.armyRef;
  final targetEnt = world?.entityById(entity.targetEntityId);
  final homeEnt = world?.entityById(entity.homeEntityId);
  final subUnits = (world != null && entity.id.startsWith('army:') && army != null)
      ? world.units
          .where((u) => !u.isEnemy && !u.isDying && u.id.startsWith('inl:${army.key}:'))
          .toList()
      : const <RtsEntity>[];
  final enemyUnits = (world != null && entity.id.startsWith('army:') && army != null)
      ? world.units
          .where((u) => u.isEnemy && !u.isDying && u.id.startsWith('inl:${army.key}:'))
          .toList()
      : const <RtsEntity>[];
  final rankStars = s.rank > 0 ? ' ${RtsStats.formatRankStars(s.rank)}' : '';

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0C1411),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) {
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        minChildSize: 0.35,
        maxChildSize: 0.94,
        builder: (_, scrollController) {
          return ListView(
            controller: scrollController,
            padding: EdgeInsets.fromLTRB(
              16,
              10,
              16,
              MediaQuery.viewPaddingOf(ctx).bottom + 76,
            ),
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF33473A),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: entity.accentColor.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: entity.accentColor.withValues(alpha: 0.7)),
                    ),
                    child: Text(
                      entity.typeLabel,
                      style: TextStyle(
                        color: entity.accentColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: role.color.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: role.color.withValues(alpha: 0.6)),
                    ),
                    child: Text(
                      role.badge,
                      style: TextStyle(
                        color: role.color,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close_rounded, color: Color(0xFFCBD5E1), size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SelectableText(
                '${entity.displayFullName}$rankStars',
                style: const TextStyle(
                  color: Color(0xFFF8FAFC),
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 4),
              SelectableText(
                entity.subtitle,
                style: const TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              // Quick action bar placed at TOP so system nav bar / floating pills NEVER hide buttons!
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (onSelectLeader != null)
                    _ActionBtn(
                      label: '选中领队',
                      icon: Icons.military_tech_rounded,
                      color: const Color(0xFFFEF08A),
                      active: true,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onSelectLeader();
                      },
                    ),
                  if (onOpenFile != null)
                    _ActionBtn(
                      label: '打开文件',
                      icon: Icons.description_outlined,
                      color: const Color(0xFF34D399),
                      active: true,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onOpenFile();
                      },
                    ),
                  if (onJumpToChatItem != null)
                    _ActionBtn(
                      label: '定位对话消息',
                      icon: Icons.my_location_rounded,
                      color: const Color(0xFFA78BFA),
                      active: onOpenFile == null,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onJumpToChatItem();
                      },
                    ),
                  if (onOpenChat != null)
                    _ActionBtn(
                      label: '进入对话',
                      icon: Icons.chat_bubble_outline_rounded,
                      color: const Color(0xFF4ADE80),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onOpenChat();
                      },
                    ),
                  if (onEnterSkirmish != null)
                    _ActionBtn(
                      label: '定位展开沙盘',
                      icon: Icons.zoom_in_map_rounded,
                      color: const Color(0xFFFDE047),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onEnterSkirmish();
                      },
                    ),
                  if (onOpenDetails != null)
                    _ActionBtn(
                      label: '战况明细',
                      icon: Icons.list_alt_rounded,
                      color: const Color(0xFF38BDF8),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onOpenDetails();
                      },
                    ),
                  if (onDemoSalvo != null)
                    _ActionBtn(
                      label: '演练开火',
                      icon: Icons.auto_awesome_rounded,
                      color: const Color(0xFFFB923C),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onDemoSalvo();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              // Role & Squad Explanation Card
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: const Color(0xFF13201B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: role.color.withValues(alpha: 0.38)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '这是什么？ / 所属小队',
                      style: TextStyle(
                        color: role.color,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      role.explanation,
                      style: const TextStyle(
                        color: Color(0xFFE2E8F0),
                        fontSize: 11.5,
                        height: 1.42,
                      ),
                    ),
                    if (army != null && army.satellites.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        '绑定子任务（${army.satellites.length}）：${army.satellites.map((x) => x.displayFullLabel).join('、')}',
                        style: const TextStyle(
                          color: Color(0xFF86EFAC),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (subUnits.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        '我方操作小队（${subUnits.length} 个兵种）：',
                        style: const TextStyle(
                          color: Color(0xFFFDE047),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          for (final u in subUnits.take(16))
                            _StatChip(u.typeLabel, u.displayFullName, color: u.accentColor),
                        ],
                      ),
                    ],
                    if (enemyUnits.isNotEmpty) ...[
                      const SizedBox(height: 9),
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2B0E14).withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFFEF4444).withValues(alpha: 0.55),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '敌方异常威胁（${enemyUnits.length} 个 · 由真实失败/异常触发）：',
                              style: const TextStyle(
                                color: Color(0xFFFCA5A5),
                                fontSize: 10.6,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            for (final eu in enemyUnits.take(6))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Text(
                                  '• ${eu.displayFullName}（${eu.typeLabel}${eu.enemySourceType != null ? ' · ${eu.enemySourceType}' : ''}）— ${eu.subtitle}',
                                  style: const TextStyle(
                                    color: Color(0xFFFECDD3),
                                    fontSize: 10.2,
                                    height: 1.32,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '完整属性数值',
                style: TextStyle(
                  color: Color(0xFFFDE047),
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _StatChip('HP', '${s.hp.round()}/${s.maxHp.round()}',
                      color: const Color(0xFF4ADE80)),
                  if (s.maxShield > 0)
                    _StatChip('护盾', '${s.shield.round()}/${s.maxShield.round()}',
                        color: const Color(0xFF38BDF8)),
                  _StatChip('护甲', '${s.armor}'),
                  _StatChip('火力', '${s.attack}'),
                  _StatChip('射程', '${s.range.round()}'),
                  _StatChip('速度', '${s.speed.round()}'),
                  _StatChip('射速', '${s.fireRate.toStringAsFixed(2)}s'),
                  if (s.maxAmmo > 0) _StatChip('弹药', '${s.ammo}/${s.maxAmmo}'),
                  if (s.maxCargo > 0)
                    _StatChip('载荷', '${s.cargo.round()}/${s.maxCargo.round()}',
                        color: const Color(0xFFFBBF24)),
                  _StatChip('施工', '${(s.buildProgress * 100).round()}%'),
                  _StatChip('部署', '${(entity.deployProgress * 100).round()}%'),
                  _StatChip('电力', s.powerDelta > 0 ? '+${s.powerDelta}' : '${s.powerDelta}'),
                  _StatChip('星级', 'Lv.${s.rank}'),
                  _StatChip('经验', '${s.xp} XP', color: const Color(0xFF38BDF8)),
                  _StatChip('战果', '${s.kills}'),
                  _StatChip('编组', '×${entity.squadSize}'),
                  _StatChip('累计', '${entity.stackCount}次'),
                  if (s.additions > 0 || s.deletions > 0)
                    _StatChip('差异', '+${s.additions}/-${s.deletions}',
                        color: const Color(0xFF34D399)),
                  if (entity.ttlSeconds != null)
                    _StatChip(
                      '寿命',
                      '${(entity.ttlSeconds! - entity.ageSeconds).clamp(0, 9999).round()}/${entity.ttlSeconds!.round()}s',
                      color: const Color(0xFFFCA5A5),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                '空间与标识元数据',
                style: TextStyle(
                  color: Color(0xFFFDE047),
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF101B16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF283A30)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _MetaLine('实体 ID', entity.id),
                    _MetaLine('唯一键', entity.canonicalKey),
                    _MetaLine('坐标', '(${entity.x.round()}, ${entity.y.round()})  半径 ${entity.radius.round()}'),
                    _MetaLine('生命周期', entity.lifecycle.name),
                    _MetaLine('指令状态', '${entity.order.name}（默认 ${entity.defaultOrder.name}）'),
                    if (homeEnt != null) _MetaLine('归属建筑', '${homeEnt.displayFullName} (${homeEnt.id})'),
                    if (targetEnt != null) _MetaLine('锁定目标', '${targetEnt.displayFullName} (${targetEnt.id})'),
                    if (entity.resolvedFilePath != null)
                      _MetaLine('文件路径', entity.resolvedFilePath!),
                    if (entity.sourceId != null && entity.sourceId!.isNotEmpty)
                      _MetaLine('消息锚点', entity.sourceId!),
                    if (entity.enemySourceType != null)
                      _MetaLine('敌军来源', entity.enemySourceType!),
                    if (entity.resolutionKey != null)
                      _MetaLine('消解键', entity.resolutionKey!),
                    if (entity.sourceQuote != null && entity.sourceQuote!.trim().isNotEmpty)
                      _MetaLine('原文引证', '「${entity.sourceQuote!}」'),
                    if (army != null) _MetaLine('所属项目/主机', '${army.projectLabel} · ${army.hostLabel}'),
                  ],
                ),
              ),
              if (entity.detail.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  '完整原始详情',
                  style: TextStyle(
                    color: Color(0xFFFDE047),
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF101B16),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF283A30)),
                  ),
                  child: SelectableText(
                    entity.detail,
                    style: const TextStyle(
                      color: Color(0xFFE2E8F0),
                      fontSize: 11.5,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      );
    },
  );
}

class _MetaLine extends StatelessWidget {
  const _MetaLine(this.k, this.v);
  final String k;
  final String v;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SelectableText.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$k：',
              style: const TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            TextSpan(
              text: v,
              style: const TextStyle(
                color: Color(0xFFE2E8F0),
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
