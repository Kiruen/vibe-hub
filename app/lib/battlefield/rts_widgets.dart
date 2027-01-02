import 'dart:math' as math;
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
                Text(
                  '\$${world.credits} · 电${world.powerProduced}/${world.powerUsed} · ${world.totalProjectCount}基地 · $uniqueCount单位',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: lowPower
                        ? const Color(0xFFF87171)
                        : const Color(0xFF86EFAC),
                    fontSize: 10.0,
                    fontWeight: FontWeight.w600,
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
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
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
    required Listenable repaint,
  }) : super(repaint: repaint);

  final RtsWorld world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedEntityId;
  final bool Function(RtsEntity e)? visibleFilter;

  @override
  void paint(Canvas canvas, Size size) {
    final b = world.bounds;
    final sx = size.width / math.max(1.0, b.width);
    final sy = size.height / math.max(1.0, b.height);
    Offset map(double wx, double wy) => Offset((wx - b.left) * sx, (wy - b.top) * sy);

    // Subtle radar grid
    final gp = Paint()
      ..color = const Color(0xFF22C55E).withValues(alpha: 0.14)
      ..strokeWidth = 0.8;
    canvas.drawLine(Offset(size.width * 0.5, 0), Offset(size.width * 0.5, size.height), gp);
    canvas.drawLine(Offset(0, size.height * 0.5), Offset(size.width, size.height * 0.5), gp);

    // Base concrete pads
    for (final pad in world.basePads) {
      canvas.drawRect(
        Rect.fromLTRB(
          (pad.rect.left - b.left) * sx,
          (pad.rect.top - b.top) * sy,
          (pad.rect.right - b.left) * sx,
          (pad.rect.bottom - b.top) * sy,
        ),
        Paint()..color = const Color(0xFF64748B).withValues(alpha: 0.48),
      );
    }

    // Water bodies
    for (final w in world.waterBodies) {
      final c = map(w.center.dx, w.center.dy);
      canvas.drawOval(
        Rect.fromCenter(center: c, width: w.rx * 2 * sx, height: w.ry * 2 * sy),
        Paint()..color = const Color(0xFF0EA5E9).withValues(alpha: 0.35),
      );
    }

    // Resources (ore/gem/intel/site)
    for (final r in world.resources) {
      if (visibleFilter != null && !visibleFilter!(r)) continue;
      canvas.drawCircle(map(r.x, r.y), 2.0, Paint()..color = r.teamColor);
    }

    // Buildings
    for (final bld in world.buildings) {
      if (visibleFilter != null && !visibleFilter!(bld)) continue;
      final c = map(bld.x, bld.y);
      canvas.drawRect(
        Rect.fromCenter(center: c, width: bld.isEnemy ? 5.0 : 4.0, height: bld.isEnemy ? 5.0 : 4.0),
        Paint()..color = bld.isEnemy ? const Color(0xFFF43F5E) : const Color(0xFFFDE047),
      );
    }

    // Moving units
    for (final u in world.units) {
      if (visibleFilter != null && !visibleFilter!(u)) continue;
      final c = map(u.x, u.y);
      final isSel = u.id == selectedEntityId;
      canvas.drawCircle(
        c,
        isSel ? 2.6 : (u.isEnemy ? 2.4 : 1.5),
        Paint()
          ..color = isSel
              ? Colors.white
              : (u.isEnemy
                  ? const Color(0xFFF43F5E)
                  : (u.hasPendingPrompt
                      ? const Color(0xFFFBBF24)
                      : (u.active ? const Color(0xFF4ADE80) : u.teamColor))),
      );
    }

    // Camera viewport box
    final vr = camera.visibleWorldRect(viewportSize, margin: 0);
    final camRect = Rect.fromLTRB(
      ((vr.left - b.left) * sx).clamp(0.0, size.width),
      ((vr.top - b.top) * sy).clamp(0.0, size.height),
      ((vr.right - b.left) * sx).clamp(0.0, size.width),
      ((vr.bottom - b.top) * sy).clamp(0.0, size.height),
    );
    canvas.drawRect(
      camRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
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
    this.onEnterSkirmish,
    this.onOpenDetails,
    this.onOpenChat,
    this.onDamageEntity,
    this.onRepairEntity,
    this.onDestroyEntity,
  });

  final RtsEntity entity;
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
  final VoidCallback? onDamageEntity;
  final VoidCallback? onRepairEntity;
  final VoidCallback? onDestroyEntity;

  @override
  Widget build(BuildContext context) {
    final s = entity.stats;
    final rankStars = s.rank > 0 ? ' ${'★' * s.rank.clamp(0, 3)}' : '';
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
                child: Text(
                  '${entity.label}$rankStars',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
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
                _StatChip('合并', '×${entity.stackCount}',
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
                if (entity.isUnit) ...[
                  _ActionBtn(
                    label: commandMode ? '点击地面机动…' : '机动指令',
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
    this.onFitAll,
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
  final VoidCallback? onFitAll;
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
                  label: commandMode ? '点击地面发令中' : '机动指令模式',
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
                  label: commandMode ? '点击地面发令中' : '机动指令模式',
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
