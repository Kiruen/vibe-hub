import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';

/// Interactive corner tactical radar minimap showing theater sectors, active
/// units, and the current camera viewport rectangle.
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

  static const double _width = 116;
  static const double _height = 74;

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
              : const Color(0xDD0B1520),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: einkFriendly
                ? const Color(0xFF111827)
                : const Color(0xFF38BDF8).withValues(alpha: 0.55),
            width: 1.4,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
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
        RRect.fromRectAndRadius(r, const Radius.circular(2)),
        Paint()
          ..color = einkFriendly
              ? const Color(0xFFD1D5DB)
              : (isl.online
                  ? const Color(0xFF335243)
                  : const Color(0xFF334155)),
      );
    }

    for (final a in world.armies) {
      final px = (a.x - b.left) * sx;
      final py = (a.y - b.top) * sy;
      final isSel = a.key == selectedArmyKey;
      final c = einkFriendly
          ? const Color(0xFF111827)
          : (isSel
              ? const Color(0xFFFACC15)
              : (a.isFighting
                  ? const Color(0xFFEF4444)
                  : (a.unread
                      ? const Color(0xFFFBBF24)
                      : const Color(0xFF94A3B8))));
      canvas.drawCircle(
        Offset(px, py),
        isSel ? 2.5 : (a.isActiveVisual ? 1.9 : 1.0),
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
            : const Color(0xFFFACC15)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _MinimapPainter oldDelegate) => true;
}

/// Bottom tactical inspector card for a selected legion.
class BattlefieldArmyCard extends StatelessWidget {
  const BattlefieldArmyCard({
    super.key,
    required this.army,
    required this.recentLogs,
    required this.onClose,
    required this.onOpenChat,
    required this.onOpenArena,
    required this.onFocusTown,
    required this.onSimulateSkirmish,
  });

  final BattleArmy army;
  final List<BattleLiveLog> recentLogs;
  final VoidCallback onClose;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenArena;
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
    final art = army.artifactSummary;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      decoration: BoxDecoration(
        color: const Color(0xF00F172A),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: army.unitClass.color.withValues(alpha: 0.72),
          width: 1.3,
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
                  color: army.unitClass.color.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: army.unitClass.color.withValues(alpha: 0.58),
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
                    color: Color(0xFF94A3B8), size: 18),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            army.rawTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFF1F5F9),
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _MetaChip(label: '${army.hostLabel}战区', color: army.hostColor),
              _MetaChip(label: '${army.projectLabel}集团军'),
              if (army.aiCategory != null && army.aiCategory!.isNotEmpty)
                _MetaChip(label: '扇区 ${army.aiCategory!}'),
              if (army.satellites.isNotEmpty)
                _MetaChip(
                  label: '已合并 ${army.satellites.length} 个原生子对话',
                  color: const Color(0xFFA78BFA),
                ),
              for (final tag in army.tags.take(3))
                _MetaChip(label: '#$tag', color: const Color(0xFFFACC15)),
            ],
          ),
          if (army.cachedTurns > 0 ||
              army.cachedTools > 0 ||
              art.readOps > 0 ||
              art.writeOps > 0 ||
              art.finalCount > 0) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                if (art.readOps > 0)
                  _StatPill('读READ', '${art.readOps}', const Color(0xFF38BDF8)),
                if (art.writeOps > 0)
                  _StatPill(
                      '写WRITE', '${art.writeOps}', const Color(0xFFFB923C)),
                if (art.cmdOps > 0)
                  _StatPill('令CMD', '${art.cmdOps}', const Color(0xFFF87171)),
                if (art.intermediateCount > 0)
                  _StatPill('中间', '${art.intermediateCount}',
                      const Color(0xFFFBBF24)),
                if (art.finalCount > 0)
                  _StatPill('最终', '${art.finalCount}', const Color(0xFF34D399)),
                if (army.cachedDiffAdd > 0 || army.cachedDiffDel > 0)
                  _StatPill(
                    '变更',
                    '+${army.cachedDiffAdd}/-${army.cachedDiffDel}',
                    const Color(0xFF4ADE80),
                  ),
              ],
            ),
          ],
          if (recentLogs.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              '战况：${recentLogs.take(3).map((e) => e.label).join(' · ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
            ),
          ],
          const SizedBox(height: 9),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF38BDF8),
                    foregroundColor: const Color(0xFF0B1520),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: onOpenArena,
                  icon: const Icon(Icons.radar_rounded, size: 15),
                  label: const Text(
                    '单场激战',
                    style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFFACC15),
                    foregroundColor: const Color(0xFF0F172A),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: onOpenChat,
                  icon: const Icon(Icons.chat_bubble_rounded, size: 14),
                  label: const Text(
                    '进入对话',
                    style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: '定位集团军基地',
                style: IconButton.styleFrom(
                  foregroundColor: const Color(0xFFE2E8F0),
                  side: const BorderSide(color: Color(0xFF334155)),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onFocusTown,
                icon: const Icon(Icons.military_tech_rounded, size: 17),
              ),
              const SizedBox(width: 4),
              IconButton.outlined(
                tooltip: '演练炮火与声效',
                style: IconButton.styleFrom(
                  foregroundColor: const Color(0xFFFB923C),
                  side: const BorderSide(color: Color(0xFF334155)),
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
    final c = color ?? const Color(0xFFCBD5E1);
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
            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5)),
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
