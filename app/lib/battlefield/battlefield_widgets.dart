import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';

/// Interactive corner radar minimap showing islands, fighting units, and the
/// current camera viewport rectangle.
class BattlefieldMinimap extends StatelessWidget {
  const BattlefieldMinimap({
    super.key,
    required this.world,
    required this.camera,
    required this.viewportSize,
    required this.selectedArmyKey,
    required this.einkFriendly,
    required this.onJumpWorld,
  });

  final BattleWorldSnapshot world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedArmyKey;
  final bool einkFriendly;
  final ValueChanged<Offset> onJumpWorld;

  static const double _width = 128;
  static const double _height = 88;

  Offset _toWorld(Offset local) {
    final b = world.worldBounds;
    final sx = (local.dx / _width).clamp(0.0, 1.0);
    final sy = (local.dy / _height).clamp(0.0, 1.0);
    return Offset(b.left + sx * b.width, b.top + sy * b.height);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (d) => onJumpWorld(_toWorld(d.localPosition)),
      onPanUpdate: (d) => onJumpWorld(_toWorld(d.localPosition)),
      child: Container(
        width: _width,
        height: _height,
        decoration: BoxDecoration(
          color: einkFriendly
              ? const Color(0xFFFFFFFF)
              : const Color(0xCC162B3A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: einkFriendly
                ? const Color(0xFF111827)
                : const Color(0xFF8C6A4A),
            width: 1.6,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x55000000),
              blurRadius: 8,
              offset: Offset(0, 3),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          painter: _MinimapPainter(
            world: world,
            camera: camera,
            viewportSize: viewportSize,
            selectedArmyKey: selectedArmyKey,
            einkFriendly: einkFriendly,
          ),
        ),
      ),
    );
  }
}

class _MinimapPainter extends CustomPainter {
  _MinimapPainter({
    required this.world,
    required this.camera,
    required this.viewportSize,
    required this.selectedArmyKey,
    required this.einkFriendly,
  });

  final BattleWorldSnapshot world;
  final BattlefieldCamera camera;
  final Size viewportSize;
  final String? selectedArmyKey;
  final bool einkFriendly;

  @override
  void paint(Canvas canvas, Size size) {
    final b = world.worldBounds;
    final sx = size.width / math.max(1.0, b.width);
    final sy = size.height / math.max(1.0, b.height);

    for (final isl in world.islands) {
      final r = Rect.fromLTWH(
        (isl.bounds.left - b.left) * sx,
        (isl.bounds.top - b.top) * sy,
        math.max(3, isl.bounds.width * sx),
        math.max(3, isl.bounds.height * sy),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(3)),
        Paint()
          ..color = einkFriendly
              ? const Color(0xFFD1D5DB)
              : (isl.online
                  ? const Color(0xFF5D9744)
                  : const Color(0xFF64748B)),
      );
    }

    for (final a in world.armies) {
      final px = (a.x - b.left) * sx;
      final py = (a.y - b.top) * sy;
      final isSel = a.key == selectedArmyKey;
      final c = einkFriendly
          ? const Color(0xFF111827)
          : (isSel
              ? const Color(0xFFFDE047)
              : (a.isFighting
                  ? const Color(0xFFEF4444)
                  : (a.unread
                      ? const Color(0xFFFBBF24)
                      : const Color(0xFFE2E8F0))));
      canvas.drawCircle(
        Offset(px, py),
        isSel ? 2.6 : (a.isActiveVisual ? 2.0 : 1.2),
        Paint()..color = c,
      );
    }

    final vis = camera.visibleWorldRect(viewportSize, margin: 0);
    final vr = Rect.fromLTRB(
      ((vis.left - b.left) * sx).clamp(0, size.width),
      ((vis.top - b.top) * sy).clamp(0, size.height),
      ((vis.right - b.left) * sx).clamp(0, size.width),
      ((vis.bottom - b.top) * sy).clamp(0, size.height),
    );
    canvas.drawRect(
      vr,
      Paint()
        ..color = einkFriendly
            ? const Color(0xFF111827)
            : const Color(0xFFFDE047)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _MinimapPainter oldDelegate) => true;
}

/// Bottom tactical inspector sheet for a selected Army Corps.
class BattlefieldArmyCard extends StatelessWidget {
  const BattlefieldArmyCard({
    super.key,
    required this.army,
    required this.recentLogs,
    required this.onClose,
    required this.onOpenChat,
    required this.onFocusTown,
    required this.onSimulateSkirmish,
  });

  final BattleArmy army;
  final List<BattleLiveLog> recentLogs;
  final VoidCallback onClose;
  final VoidCallback onOpenChat;
  final VoidCallback onFocusTown;
  final VoidCallback onSimulateSkirmish;

  @override
  Widget build(BuildContext context) {
    final stanceColor = switch (army.stance) {
      ArmyStance.fighting => const Color(0xFFEF4444),
      ArmyStance.waiting => const Color(0xFFF59E0B),
      ArmyStance.paused => const Color(0xFF94A3B8),
      ArmyStance.stopped => const Color(0xFF64748B),
      ArmyStance.offline => const Color(0xFFFB7185),
      ArmyStance.archived => const Color(0xFF71717A),
      ArmyStance.camping => const Color(0xFF34D399),
    };

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xEE1F1814),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: army.unitClass.color.withValues(alpha: 0.7),
          width: 1.4,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x88000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: army.unitClass.color.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: army.unitClass.color.withValues(alpha: 0.6),
                  ),
                ),
                child: Text(
                  '${army.unitClass.className} · ${army.unitClass.harnessLabel}',
                  style: TextStyle(
                    color: army.unitClass.color,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: stanceColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  army.stance.label,
                  style: TextStyle(
                    color: stanceColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded,
                    color: Color(0xFFA6907C), size: 18),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            army.rawTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFFEF3C7),
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _MetaChip(label: '大陆 ${army.hostLabel}', color: army.hostColor),
              _MetaChip(label: '集团军 ${army.projectLabel}'),
              if (army.aiCategory != null && army.aiCategory!.isNotEmpty)
                _MetaChip(label: '领地 ${army.aiCategory!}'),
              for (final tag in army.tags.take(4))
                _MetaChip(label: '#$tag', color: const Color(0xFFF6C94E)),
            ],
          ),
          if (army.cachedTurns > 0 ||
              army.cachedTools > 0 ||
              army.cachedDiffAdd > 0 ||
              army.satellites.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                if (army.cachedTurns > 0)
                  _StatPill('回合', '${army.cachedTurns}', const Color(0xFF93C5FD)),
                if (army.cachedTools > 0)
                  _StatPill('行动', '${army.cachedTools}', const Color(0xFFFB923C)),
                if (army.cachedReasonings > 0)
                  _StatPill(
                      '咏唱', '${army.cachedReasonings}', const Color(0xFFC4B5FD)),
                if (army.cachedDiffAdd > 0 || army.cachedDiffDel > 0)
                  _StatPill('代码', '+${army.cachedDiffAdd}/-${army.cachedDiffDel}',
                      const Color(0xFF4ADE80)),
                if (army.cachedContextPct > 0)
                  _StatPill('上下文', '${army.cachedContextPct}%',
                      const Color(0xFFFDE047)),
                if (army.satellites.isNotEmpty)
                  _StatPill('卫星队', '${army.satellites.length}',
                      const Color(0xFFA78BFA)),
              ],
            ),
          ],
          if (recentLogs.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '最近战况：${recentLogs.take(3).map((e) => e.label).join(' · ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFB5A08B), fontSize: 11),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFF6C94E),
                    foregroundColor: const Color(0xFF1D1714),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: onOpenChat,
                  icon: const Icon(Icons.chat_bubble_rounded, size: 15),
                  label: const Text(
                    '进入前线对话',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFEF3C7),
                  side: const BorderSide(color: Color(0xFF5A4638)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onFocusTown,
                icon: const Icon(Icons.fort_rounded, size: 15),
                label: const Text('集团军', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: '演练特效与声效',
                style: IconButton.styleFrom(
                  foregroundColor: const Color(0xFFFB923C),
                  side: const BorderSide(color: Color(0xFF5A4638)),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onSimulateSkirmish,
                icon: const Icon(Icons.auto_fix_high_rounded, size: 17),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.label, this.color});
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? const Color(0xFFD6C2AE);
    return Text(
      label,
      style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w500),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill(this.k, this.v, this.color);
  final String k;
  final String v;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$k ',
            style: const TextStyle(color: Color(0xFFA6907C), fontSize: 10.5)),
        Text(
          v,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}
