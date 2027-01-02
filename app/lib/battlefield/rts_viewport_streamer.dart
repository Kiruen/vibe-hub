import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';
import 'rts_models.dart';

/// Camera-driven mega-map viewport streaming, hysteresis culling, and smooth
/// fade mathematics used by [RtsPainter], [RtsSimulation], and
/// `BattlefieldScreen`.
///
/// Designed for huge unified worlds with hundreds of conversations and
/// thousands of independent units:
/// - **O(visible) priority discovery** via [RtsSpatialGrid.queryRectInto]
/// - **Overscan hysteresis culling** (inner fully opaque rect + outer smooth
///   fade-out band) so elements never abruptly pop out at viewport edges
/// - **Smooth zoom-LOD cross-fading** replacing hard zoom cliffs
/// - **LRU keep-warm cache** preventing thrashing when panning back and forth
class RtsViewportStreamer {
  static const double strategicFadeStart = 0.18;
  static const double strategicFadeEnd = 0.28;
  static const double detailFadeStart = 0.34;
  static const double detailFadeEnd = 0.48;
  static const double secondaryLabelFadeStart = 0.92;
  static const double secondaryLabelFadeEnd = 1.12;

  /// Classic GLSL cubic Hermite smoothstep interpolation (`0..1`).
  static double smoothstep(double edge0, double edge1, double x) {
    if (edge1 <= edge0) return x >= edge1 ? 1.0 : 0.0;
    final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// Screen-space-consistent world overscan margin scaling gracefully with zoom.
  static double overscanMarginForZoom(double zoom) =>
      (180.0 / math.max(0.05, zoom)).clamp(120.0, 720.0);

  /// Computes the `(innerRect, outerRect)` hysteresis culling pair:
  /// - inside `innerRect`: alpha == `1.0`
  /// - between `innerRect` and `outerRect`: smooth fade `1.0 -> 0.0`
  /// - outside `outerRect`: safely culled off-screen
  static ({Rect inner, Rect outer}) computeCullingRects(
    Rect screenWorldRect,
    double zoom,
  ) {
    final outerPad = overscanMarginForZoom(zoom);
    final innerPad = outerPad * 0.35;
    return (
      inner: screenWorldRect.inflate(innerPad),
      outer: screenWorldRect.inflate(outerPad),
    );
  }

  /// Computes the priority prefetch rectangle around the visible screen.
  /// Clamped when zoomed far out so mega-view doesn't try to hydrate the entire
  /// continent simultaneously.
  static Rect computePrefetchRect(Rect screenWorldRect, double zoom) {
    final padX = (screenWorldRect.width * 0.45).clamp(240.0, 1800.0);
    final padY = (screenWorldRect.height * 0.45).clamp(240.0, 1400.0);
    return Rect.fromLTRB(
      screenWorldRect.left - padX,
      screenWorldRect.top - padY,
      screenWorldRect.right + padX,
      screenWorldRect.bottom + padY,
    );
  }

  /// Smooth alpha factor (`0..1`) for a world point relative to `(inner, outer)`.
  static double computeEdgeFadeAlpha(
    double x,
    double y,
    Rect inner,
    Rect outer,
  ) {
    if (inner.contains(Offset(x, y))) return 1.0;
    if (!outer.contains(Offset(x, y))) return 0.0;

    double tx = 1.0;
    if (x < inner.left) {
      final span = math.max(1.0, inner.left - outer.left);
      tx = ((x - outer.left) / span).clamp(0.0, 1.0);
    } else if (x > inner.right) {
      final span = math.max(1.0, outer.right - inner.right);
      tx = ((outer.right - x) / span).clamp(0.0, 1.0);
    }

    double ty = 1.0;
    if (y < inner.top) {
      final span = math.max(1.0, inner.top - outer.top);
      ty = ((y - outer.top) / span).clamp(0.0, 1.0);
    } else if (y > inner.bottom) {
      final span = math.max(1.0, outer.bottom - inner.bottom);
      ty = ((outer.bottom - y) / span).clamp(0.0, 1.0);
    }

    return smoothstep(0.0, 1.0, math.min(tx, ty));
  }

  /// Combined visual alpha (`0..1`) for an entity, blending:
  /// 1. smooth entrance fade-in (`deployProgress`)
  /// 2. smooth destruction fade-out (`deathTimer`)
  /// 3. smooth viewport overscan edge fade-out (`inner..outer`)
  static double computeEntityFadeAlpha(
    RtsEntity e,
    Rect inner,
    Rect outer,
  ) {
    final edgeAlpha = computeEdgeFadeAlpha(e.x, e.y, inner, outer);
    if (edgeAlpha <= 0.005) return 0.0;
    final deployAlpha = e.deployProgress >= 0.999
        ? 1.0
        : smoothstep(0.0, 1.0, e.deployProgress);
    final deathAlpha = e.isDying
        ? smoothstep(0.0, 0.55, e.deathTimer)
        : 1.0;
    return (edgeAlpha * deployAlpha * deathAlpha).clamp(0.0, 1.0);
  }

  /// Cross-fade blend (`0..1`) between strategic dot LOD (`0`) and crisp sprite
  /// LOD (`1`), completely eliminating the old hard cliff at `zoom == 0.22`.
  static double spriteLodAlpha(double zoom) =>
      smoothstep(strategicFadeStart, strategicFadeEnd, zoom);

  /// Cross-fade blend (`0..1`) for full tactical details (squad count, HP bars,
  /// veterancy chevrons) replacing the old cliff at `zoom == 0.42`.
  static double detailLodAlpha(double zoom) =>
      smoothstep(detailFadeStart, detailFadeEnd, zoom);

  /// Cross-fade blend (`0..1`) for secondary building labels when zooming in.
  static double secondaryLabelAlpha(double zoom) =>
      smoothstep(secondaryLabelFadeStart, secondaryLabelFadeEnd, zoom);

  final List<RtsEntity> _queryScratch = [];
  final Map<String, int> _warmLastTouchMs = {};
  int _touchSeq = 0;

  /// Records that [armyKey] was recently visible or focused so keep-warm LRU
  /// keeps its expanded squad resident while panning locally.
  void touchWarm(String armyKey) {
    _warmLastTouchMs[armyKey] = ++_touchSeq;
  }

  /// Returns whether [armyKey] is considered warm inside the LRU cache.
  bool isWarm(String armyKey) => _warmLastTouchMs.containsKey(armyKey);

  /// Clears warm tracking (e.g. on full world topology reset).
  void clear() {
    _warmLastTouchMs.clear();
    _touchSeq = 0;
  }

  /// Returns candidate [BattleArmy] anchors inside [prefetchRect] sorted by
  /// streaming urgency:
  /// 1. [focusedArmyKey] / [selectedArmyKey] always first (instant focus!)
  /// 2. Currently visible inside [visibleRect] before outer prefetch ring
  /// 3. Nearest Euclidean distance to camera center
  /// 4. Active fighting / pending prompt / unread tie-breaker
  List<BattleArmy> collectPriorityArmies({
    required RtsWorld world,
    required Rect visibleRect,
    required Rect prefetchRect,
    String? selectedArmyKey,
    String? focusedArmyKey,
    int maxResults = 32,
  }) {
    world.queryRectInto(prefetchRect, _queryScratch);
    final camCenter = visibleRect.center;
    final seen = <String>{};
    final scored = <({BattleArmy army, int tier, double dist2, int boost})>[];

    void consider(BattleArmy? army, double x, double y) {
      if (army == null || !seen.add(army.key)) return;
      final isPinnedTarget = army.key == selectedArmyKey || army.key == focusedArmyKey;
      final inScreen = visibleRect.contains(Offset(x, y));
      final tier = isPinnedTarget ? 0 : (inScreen ? 1 : 2);
      final dx = x - camCenter.dx;
      final dy = y - camCenter.dy;
      final dist2 = dx * dx + dy * dy;
      final boost = (army.stance == ArmyStance.fighting ? 1000 : 0) +
          (army.hasPendingPrompt ? 500 : 0) +
          (army.unread ? 200 : 0);
      scored.add((army: army, tier: tier, dist2: dist2, boost: boost));
    }

    // Always include explicitly selected/focused army even if slightly outside prefetch.
    if (selectedArmyKey != null) {
      final selEnt = world.entityById('army:$selectedArmyKey');
      if (selEnt != null) consider(selEnt.armyRef, selEnt.x, selEnt.y);
    }
    if (focusedArmyKey != null) {
      final focEnt = world.entityById('army:$focusedArmyKey');
      if (focEnt != null) consider(focEnt.armyRef, focEnt.x, focEnt.y);
    }

    for (var i = 0; i < _queryScratch.length; i++) {
      final e = _queryScratch[i];
      if (!e.id.startsWith('army:')) continue;
      consider(e.armyRef, e.x, e.y);
    }

    scored.sort((a, b) {
      if (a.tier != b.tier) return a.tier.compareTo(b.tier);
      if (a.dist2 != b.dist2) return a.dist2.compareTo(b.dist2);
      return b.boost.compareTo(a.boost);
    });

    final count = math.min(maxResults, scored.length);
    return [for (var i = 0; i < count; i++) scored[i].army];
  }
}
