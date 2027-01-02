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

  // World-space inertial velocity (units/sec) for smooth flick panning.
  double _velX = 0;
  double _velY = 0;
  bool _flinging = false;

  static const double minZoom = 0.02;
  static const double maxZoom = 3.0;

  bool get isAnimating => _animating || _flinging;
  bool get isFlinging => _flinging;
  Offset get velocity => Offset(_velX, _velY);

  void stopInertia() {
    _velX = 0;
    _velY = 0;
    _flinging = false;
  }

  /// Launch smooth inertial panning from a finger release velocity in
  /// screen pixels/second. Faster flicks get a subtle acceleration boost
  /// before decaying smoothly to a stop.
  void startFling(
    Offset screenPixelsPerSecond, {
    double minSpeedPx = 80.0,
    double maxSpeedPx = 4600.0,
  }) {
    final rawSpeed = screenPixelsPerSecond.distance;
    if (!rawSpeed.isFinite || rawSpeed < minSpeedPx) {
      stopInertia();
      return;
    }
    final clampedSpeed = rawSpeed.clamp(0.0, maxSpeedPx);
    final speedRatio = (clampedSpeed / maxSpeedPx).clamp(0.0, 1.0);
    // Subtle acceleration curve: hard flicks feel brisk & effortless.
    final boost = 1.0 + speedRatio * 0.28;
    final dirX = screenPixelsPerSecond.dx / rawSpeed;
    final dirY = screenPixelsPerSecond.dy / rawSpeed;
    final inv = 1.0 / zoom;
    _velX = -dirX * clampedSpeed * boost * inv;
    _velY = -dirY * clampedSpeed * boost * inv;
    _flinging = true;
    _animating = false;
  }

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
    stopInertia();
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
    stopInertia();
    _targetX = wx;
    _targetY = wy;
    if (targetZoom != null) {
      _targetZoom = targetZoom.clamp(minZoom, maxZoom);
    }
    _animating = true;
  }

  void panByScreenDelta(Offset delta) {
    stopInertia();
    final inv = 1.0 / zoom;
    x -= delta.dx * inv;
    y -= delta.dy * inv;
    _targetX = x;
    _targetY = y;
    _animating = false;
  }

  void zoomAround(double factor, Offset focalScreen, Size viewport) {
    stopInertia();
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

  /// Advance smooth camera focus or inertial fling animation.
  /// Returns true while still moving.
  bool step(double dt, {Rect? clampBounds, double pad = 220}) {
    if (_flinging) {
      final safeDt = dt.clamp(0.0, 0.05);
      final drag = math.exp(-safeDt * 4.4);
      x += _velX * safeDt;
      y += _velY * safeDt;
      _velX *= drag;
      _velY *= drag;

      if (clampBounds != null) {
        final minX = clampBounds.left - pad;
        final maxX = clampBounds.right + pad;
        final minY = clampBounds.top - pad;
        final maxY = clampBounds.bottom + pad;
        if (x < minX) {
          x = minX;
          _velX = 0;
        } else if (x > maxX) {
          x = maxX;
          _velX = 0;
        }
        if (y < minY) {
          y = minY;
          _velY = 0;
        } else if (y > maxY) {
          y = maxY;
          _velY = 0;
        }
      }

      _targetX = x;
      _targetY = y;
      final screenSpeed = math.sqrt(_velX * _velX + _velY * _velY) * zoom;
      if (screenSpeed < 12.0) {
        stopInertia();
      }
      return _flinging;
    }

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
