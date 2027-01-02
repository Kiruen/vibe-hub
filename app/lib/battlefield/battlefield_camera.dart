import 'dart:math' as math;
import 'dart:ui';

/// Smooth 2D tactical camera with zoom-around-focus, bounds clamping, lerp
/// transitions, and automatic LOD tiering.
class BattlefieldCamera {
  double x = 0; // world center X
  double y = 0; // world center Y
  double zoom = 0.72;

  double _targetX = 0;
  double _targetY = 0;
  double _targetZoom = 0.72;
  bool _animating = false;

  static const double minZoom = 0.02;
  static const double maxZoom = 3.0;

  bool get isAnimating => _animating;

  BattleLodLevel get lod {
    if (zoom < 0.52) return BattleLodLevel.strategic;
    if (zoom < 1.25) return BattleLodLevel.tactical;
    return BattleLodLevel.closeup;
  }

  /// Fit entire [bounds] comfortably inside [viewport].
  void fitWorld(Rect bounds, Size viewport, {bool instant = true}) {
    if (viewport.width <= 0 || viewport.height <= 0) return;
    final sx = (viewport.width * 0.92) / math.max(1.0, bounds.width);
    final sy = (viewport.height * 0.78) / math.max(1.0, bounds.height);
    final z = math.min(sx, sy).clamp(minZoom, 1.35);
    _targetX = bounds.center.dx;
    _targetY = bounds.center.dy;
    _targetZoom = z;
    if (instant) {
      x = _targetX;
      y = _targetY;
      zoom = _targetZoom;
      _animating = false;
    } else {
      _animating = true;
    }
  }

  void focusOn(double wx, double wy, {double? targetZoom}) {
    _targetX = wx;
    _targetY = wy;
    if (targetZoom != null) {
      _targetZoom = targetZoom.clamp(minZoom, maxZoom);
    }
    _animating = true;
  }

  void panByScreenDelta(Offset delta) {
    final inv = 1.0 / zoom;
    x -= delta.dx * inv;
    y -= delta.dy * inv;
    _targetX = x;
    _targetY = y;
    _animating = false;
  }

  void zoomAround(double factor, Offset focalScreen, Size viewport) {
    final before = screenToWorld(focalScreen, viewport);
    zoom = (zoom * factor).clamp(minZoom, maxZoom);
    _targetZoom = zoom;
    final after = screenToWorld(focalScreen, viewport);
    x += before.dx - after.dx;
    y += before.dy - after.dy;
    _targetX = x;
    _targetY = y;
    _animating = false;
  }

  void clampTo(Rect bounds, {double pad = 220}) {
    final minX = bounds.left - pad;
    final maxX = bounds.right + pad;
    final minY = bounds.top - pad;
    final maxY = bounds.bottom + pad;
    x = x.clamp(minX, maxX);
    y = y.clamp(minY, maxY);
    _targetX = _targetX.clamp(minX, maxX);
    _targetY = _targetY.clamp(minY, maxY);
  }

  /// Advance smooth camera focus animation. Returns true while still moving.
  bool step(double dt) {
    if (!_animating) return false;
    final k = (1.0 - math.exp(-dt * 9.5)).clamp(0.05, 1.0);
    x += (_targetX - x) * k;
    y += (_targetY - y) * k;
    zoom += (_targetZoom - zoom) * k;
    final done = (x - _targetX).abs() < 0.35 &&
        (y - _targetY).abs() < 0.35 &&
        (zoom - _targetZoom).abs() < 0.002;
    if (done) {
      x = _targetX;
      y = _targetY;
      zoom = _targetZoom;
      _animating = false;
    }
    return _animating;
  }

  Offset screenToWorld(Offset screen, Size viewport) {
    final dx = (screen.dx - viewport.width * 0.5) / zoom;
    final dy = (screen.dy - viewport.height * 0.5) / zoom;
    return Offset(x + dx, y + dy);
  }

  Offset worldToScreen(Offset world, Size viewport) {
    final dx = (world.dx - x) * zoom + viewport.width * 0.5;
    final dy = (world.dy - y) * zoom + viewport.height * 0.5;
    return Offset(dx, dy);
  }

  Rect visibleWorldRect(Size viewport, {double margin = 96}) {
    final hw = (viewport.width * 0.5) / zoom + margin;
    final hh = (viewport.height * 0.5) / zoom + margin;
    return Rect.fromLTRB(x - hw, y - hh, x + hw, y + hh);
  }
}

enum BattleLodLevel { strategic, tactical, closeup }
