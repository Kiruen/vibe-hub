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
  final bool loadingArena;
  final VoidCallback onBack;
  final VoidCallback onToggleSfx;
  final VoidCallback onCycleTime;
  final VoidCallback onFitWorld;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final lowPower = world.isLowPower;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0F1714).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF3F5243)),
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
                        isSkirmish ? '红警沙盘' : '现代战场',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFFDE047),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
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
                  '\$${world.credits} · 电${world.powerProduced}/${world.powerUsed} · ${world.units.length}单位',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: lowPower
                        ? const Color(0xFFF87171)
                        : const Color(0xFF86EFAC),
                    fontSize: 10.2,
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
    this.width = 116,
    this.height = 78,
  });

  final RtsWorld world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedEntityId;
  final void Function(double wx, double wy) onJumpToWorld;
  final Listenable repaint;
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
    required Listenable repaint,
  }) : super(repaint: repaint);

  final RtsWorld world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedEntityId;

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
      canvas.drawCircle(map(r.x, r.y), 2.0, Paint()..color = r.teamColor);
    }

    // Buildings
    for (final bld in world.buildings) {
      final c = map(bld.x, bld.y);
      canvas.drawRect(
        Rect.fromCenter(center: c, width: 4.0, height: 4.0),
        Paint()..color = const Color(0xFFFDE047),
      );
    }

    // Moving units
    for (final u in world.units) {
      final c = map(u.x, u.y);
      final isSel = u.id == selectedEntityId;
      canvas.drawCircle(
        c,
        isSel ? 2.6 : 1.5,
        Paint()
          ..color = isSel
              ? Colors.white
              : (u.hasPendingPrompt
                  ? const Color(0xFFFBBF24)
                  : (u.active ? const Color(0xFF4ADE80) : u.teamColor)),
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

  @override
  Widget build(BuildContext context) {
    final s = entity.stats;
    final rankStars = s.rank > 0 ? ' ${'★' * s.rank.clamp(0, 3)}' : '';
    final isBuildSite = entity.resourceKind == RtsResourceKind.constructionSite;
    final hasCargo = s.maxCargo > 0 && !isBuildSite;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
          // Header
          Row(
            children: [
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
              if (entity.isUnit)
                Container(
                  margin: const EdgeInsets.only(right: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF14532D).withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    entity.order.label,
                    style: const TextStyle(
                      color: Color(0xFF86EFAC),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              InkWell(
                onTap: onClose,
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(Icons.close_rounded, color: Color(0xFF94A3B8), size: 17),
                ),
              ),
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
              if (hasCargo) ...[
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
              if (s.attack > 0) _StatChip('火力', '${s.attack}'),
              if (s.range > 0) _StatChip('射程', '${s.range.round()}'),
              if (s.speed > 0) _StatChip('速度', '${s.speed.round()}'),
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
    required this.onSelectLayout,
    required this.onReturnTheater,
    required this.onOpenDetails,
    required this.onToggleCommandHint,
    required this.commandMode,
    this.deduplicatedCount = 0,
  });

  final bool isSkirmish;
  final BattleLayoutMode layoutMode;
  final ValueChanged<BattleLayoutMode> onSelectLayout;
  final VoidCallback onReturnTheater;
  final VoidCallback onOpenDetails;
  final VoidCallback onToggleCommandHint;
  final bool commandMode;
  final int deduplicatedCount;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: isSkirmish
            ? [
                _ModeChip(
                  label: '← 返回全局战区',
                  selected: true,
                  accent: const Color(0xFFFDE047),
                  onTap: onReturnTheater,
                ),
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
