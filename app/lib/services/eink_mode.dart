import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'codex_client.dart';

/// Non-invasive E-ink display mode utilities.
///
/// When [CodexClient.einkMode] is `false` (the default), every helper in this
/// file acts as a strict zero-overhead pass-through so normal OLED dark mode
/// remains completely untouched.
class EinkScope extends InheritedWidget {
  final bool enabled;
  final bool volumePaging;

  const EinkScope({
    super.key,
    required this.enabled,
    required this.volumePaging,
    required super.child,
  });

  static EinkScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EinkScope>();

  static bool isEnabled(BuildContext context) =>
      maybeOf(context)?.enabled ?? false;

  @override
  bool updateShouldNotify(EinkScope oldWidget) =>
      enabled != oldWidget.enabled || volumePaging != oldWidget.volumePaging;
}

class EinkTheme {
  EinkTheme._();

  // Luminance-invert high-contrast transform:
  //   out = clamp(255 - k * (L - L0), 0, 255)
  // Dark UI surfaces (L <= 30: #000000..#1E1E24) map to pure #FFFFFF.
  // Card borders (L ~ 44..63: #2B2B34..#3F3F46) remain visible crisp hairlines.
  // Secondary/primary text (L >= 140) maps to pure #000000.
  static const double _wr = 0.2126;
  static const double _wg = 0.7152;
  static const double _wb = 0.0722;
  static const double _k = 2.35;
  static const double _l0 = 31.0;

  static const List<double> outerMatrix = <double>[
    -_k * _wr, -_k * _wg, -_k * _wb, 0, 255.0 + _k * _l0,
    -_k * _wr, -_k * _wg, -_k * _wb, 0, 255.0 + _k * _l0,
    -_k * _wr, -_k * _wg, -_k * _wb, 0, 255.0 + _k * _l0,
    0, 0, 0, 1, 0,
  ];

  // Exact algebraic inverse of `outerMatrix` over [0, 255] grayscale luminance:
  //   g(L) = (255 - L) / k + L0
  // Stays strictly within [30.0, 138.5] so Flutter never clamps between layers,
  // allowing photos/screenshots to render with normal polarity in E-ink mode.
  static const List<double> photoGuardMatrix = <double>[
    -_wr / _k, -_wg / _k, -_wb / _k, 0, 255.0 / _k + _l0,
    -_wr / _k, -_wg / _k, -_wb / _k, 0, 255.0 / _k + _l0,
    -_wr / _k, -_wg / _k, -_wb / _k, 0, 255.0 / _k + _l0,
    0, 0, 0, 1, 0,
  ];

  static const ColorFilter outerFilter = ColorFilter.matrix(outerMatrix);
  static const ColorFilter photoGuardFilter =
      ColorFilter.matrix(photoGuardMatrix);

  static const PageTransitionsTheme noTransitionsTheme = PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.android: _NoTransitionsBuilder(),
      TargetPlatform.iOS: _NoTransitionsBuilder(),
      TargetPlatform.windows: _NoTransitionsBuilder(),
      TargetPlatform.linux: _NoTransitionsBuilder(),
      TargetPlatform.macOS: _NoTransitionsBuilder(),
      TargetPlatform.fuchsia: _NoTransitionsBuilder(),
    },
  );

  static const SystemUiOverlayStyle einkOverlayStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.white,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarColor: Colors.white,
    systemNavigationBarIconBrightness: Brightness.dark,
  );

  static const SystemUiOverlayStyle darkOverlayStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarColor: Colors.black,
    systemNavigationBarIconBrightness: Brightness.light,
  );

  static ScrollPhysics scrollPhysicsFor(
    BuildContext context, {
    bool alwaysScrollable = false,
  }) {
    if (EinkScope.isEnabled(context)) {
      return alwaysScrollable
          ? const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
          : const ClampingScrollPhysics();
    }
    return alwaysScrollable
        ? const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
        : const BouncingScrollPhysics();
  }

  static Duration animDurationFor(BuildContext context, Duration normal) =>
      EinkScope.isEnabled(context) ? Duration.zero : normal;

  static void applySystemOverlay({required bool einkMode}) {
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    SystemChrome.setSystemUIOverlayStyle(
      einkMode ? einkOverlayStyle : darkOverlayStyle,
    );
  }
}

class _NoTransitionsBuilder extends PageTransitionsBuilder {
  const _NoTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

class _EinkScrollBehavior extends MaterialScrollBehavior {
  const _EinkScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) =>
      child;
}

/// Root wrapper mounted inside `MaterialApp.builder`.
/// Returns [child] directly untouched when [CodexClient.einkMode] is false.
class EinkShell extends StatefulWidget {
  final CodexClient client;
  final Widget child;

  const EinkShell({super.key, required this.client, required this.child});

  @override
  State<EinkShell> createState() => _EinkShellState();
}

class _EinkShellState extends State<EinkShell> with WidgetsBindingObserver {
  late bool _enabled;
  late bool _volumePaging;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _enabled = widget.client.einkMode;
    _volumePaging = widget.client.einkVolumePaging;
    widget.client.addListener(_sync);
    EinkPageDispatcher.instance.ensureBound();
    if (_enabled) {
      EinkTheme.applySystemOverlay(einkMode: true);
    }
    EinkPageDispatcher.instance
        .syncNative(enabled: _enabled && _volumePaging);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _enabled) {
      EinkTheme.applySystemOverlay(einkMode: true);
    }
  }

  @override
  void didUpdateWidget(covariant EinkShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      oldWidget.client.removeListener(_sync);
      _enabled = widget.client.einkMode;
      _volumePaging = widget.client.einkVolumePaging;
      widget.client.addListener(_sync);
      EinkPageDispatcher.instance
          .syncNative(enabled: _enabled && _volumePaging);
    }
  }

  void _sync() {
    final nextEnabled = widget.client.einkMode;
    final nextVol = widget.client.einkVolumePaging;
    if (nextEnabled == _enabled && nextVol == _volumePaging) return;
    _enabled = nextEnabled;
    _volumePaging = nextVol;
    EinkTheme.applySystemOverlay(einkMode: _enabled);
    EinkPageDispatcher.instance
        .syncNative(enabled: _enabled && _volumePaging);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.client.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) {
      return widget.child;
    }
    final mq = MediaQuery.of(context);
    final baseTheme = Theme.of(context);
    return EinkScope(
      enabled: true,
      volumePaging: _volumePaging,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: EinkTheme.einkOverlayStyle,
        child: MediaQuery(
          data: mq.copyWith(disableAnimations: true),
          child: Theme(
            data: baseTheme.copyWith(
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              hoverColor: Colors.transparent,
              shadowColor: Colors.transparent,
              pageTransitionsTheme: EinkTheme.noTransitionsTheme,
              appBarTheme: baseTheme.appBarTheme.copyWith(
                systemOverlayStyle: EinkTheme.einkOverlayStyle,
              ),
            ),
            child: ScrollConfiguration(
              behavior: const _EinkScrollBehavior(),
              child: ColorFiltered(
                colorFilter: EinkTheme.outerFilter,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Prevents photos/screenshots from rendering as negatives in E-ink mode.
/// Returns [child] directly when E-ink mode is disabled.
class EinkPhotoGuard extends StatelessWidget {
  final Widget child;
  const EinkPhotoGuard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!EinkScope.isEnabled(context)) return child;
    return ColorFiltered(
      colorFilter: EinkTheme.photoGuardFilter,
      child: child,
    );
  }
}

/// Dispatches hardware volume key events from Android `MainActivity` to the
/// topmost active [EinkPageHost] for zero-animation page jumping.
class EinkPageDispatcher {
  EinkPageDispatcher._();
  static final EinkPageDispatcher instance = EinkPageDispatcher._();

  static const MethodChannel _channel = MethodChannel('vibe/eink');
  bool _bound = false;
  bool? _lastNativeEnabled;
  final List<_PageEntry> _entries = <_PageEntry>[];

  void ensureBound() {
    if (_bound) return;
    _bound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onVolumePage') {
        final dir = call.arguments?.toString() ?? '';
        if (dir == 'up') return pageUp();
        if (dir == 'down') return pageDown();
      }
      return false;
    });
  }

  Future<void> syncNative({required bool enabled}) async {
    if (_lastNativeEnabled == enabled) return;
    _lastNativeEnabled = enabled;
    try {
      await _channel.invokeMethod<void>('setEinkVolumePaging', enabled);
    } catch (_) {
      // Non-Android / unit test environments safely ignore.
    }
  }

  Future<void> setDeskDashboard({
    required bool showOverLock,
    required bool keepScreenOn,
  }) async {
    try {
      await _channel.invokeMethod<void>('setDeskDashboard', <String, bool>{
        'showOverLock': showOverLock,
        'keepScreenOn': keepScreenOn,
      });
    } catch (_) {
      // Non-Android / unit test environments safely ignore.
    }
  }

  Future<Map<String, dynamic>?> getBatteryInfo() async {
    try {
      final res =
          await _channel.invokeMapMethod<String, dynamic>('getBatteryInfo');
      return res;
    } catch (_) {
      return null;
    }
  }

  Future<bool> openSystemAction(String target) async {
    try {
      final ok = await _channel.invokeMethod<bool>('openSystemAction', target);
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  VoidCallback register({
    required ScrollController controller,
    required bool reverse,
    required bool Function() isActive,
    double fraction = 0.88,
  }) {
    final entry = _PageEntry(
      controller: controller,
      reverse: reverse,
      isActive: isActive,
      fraction: fraction,
    );
    _entries.add(entry);
    return () => _entries.remove(entry);
  }

  static void jumpPage(
    ScrollController controller, {
    required bool up,
    required bool reverse,
    double fraction = 0.88,
  }) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    final step = (pos.viewportDimension * fraction).clamp(80.0, 2000.0);
    // For reverse: true timelines (ChatScreen), older content lives at higher offsets.
    final delta = up ? (reverse ? step : -step) : (reverse ? -step : step);
    final target = (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((target - pos.pixels).abs() >= 1.0) {
      controller.jumpTo(target);
    }
  }

  bool pageUp() => _dispatch(up: true);
  bool pageDown() => _dispatch(up: false);

  bool _dispatch({required bool up}) {
    for (var i = _entries.length - 1; i >= 0; i--) {
      final e = _entries[i];
      if (!e.isActive() || !e.controller.hasClients) continue;
      jumpPage(
        e.controller,
        up: up,
        reverse: e.reverse,
        fraction: e.fraction,
      );
      return true;
    }
    return false;
  }
}

class _PageEntry {
  final ScrollController controller;
  final bool reverse;
  final bool Function() isActive;
  final double fraction;

  _PageEntry({
    required this.controller,
    required this.reverse,
    required this.isActive,
    required this.fraction,
  });
}

/// Registers a [ScrollController] with [EinkPageDispatcher] while mounted.
/// Zero visual impact in both normal and E-ink mode.
class EinkPageHost extends StatefulWidget {
  final ScrollController controller;
  final bool reverse;
  final Widget child;

  const EinkPageHost({
    super.key,
    required this.controller,
    this.reverse = false,
    required this.child,
  });

  @override
  State<EinkPageHost> createState() => _EinkPageHostState();
}

class _EinkPageHostState extends State<EinkPageHost> {
  VoidCallback? _unregister;

  @override
  void initState() {
    super.initState();
    _unregister = EinkPageDispatcher.instance.register(
      controller: widget.controller,
      reverse: widget.reverse,
      isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
    );
  }

  @override
  void didUpdateWidget(covariant EinkPageHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.reverse != widget.reverse) {
      _unregister?.call();
      _unregister = EinkPageDispatcher.instance.register(
        controller: widget.controller,
        reverse: widget.reverse,
        isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
      );
    }
  }

  @override
  void dispose() {
    _unregister?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Compact tap-to-page pill shown ONLY when E-ink mode is active.
/// Styled in dark-palette tokens so [EinkTheme.outerFilter] renders it as a
/// crisp pure-white pill with a 1px pure-black border and black arrows.
class EinkPageButtons extends StatelessWidget {
  final ScrollController controller;
  final bool reverse;
  final VoidCallback? onOpenDashboard;
  final VoidCallback? onClearGhosting;

  const EinkPageButtons({
    super.key,
    required this.controller,
    this.reverse = false,
    this.onOpenDashboard,
    this.onClearGhosting,
  });

  @override
  Widget build(BuildContext context) {
    if (!EinkScope.isEnabled(context)) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onClearGhosting != null) ...[
            _PageTapBtn(
              tooltip: '清残影',
              icon: Icons.layers_clear_outlined,
              onTap: onClearGhosting!,
            ),
            Container(width: 1, height: 16, color: Colors.white),
          ],
          if (onOpenDashboard != null) ...[
            _PageTapBtn(
              tooltip: '桌边常驻看板',
              icon: Icons.schedule_rounded,
              onTap: onOpenDashboard!,
            ),
            Container(width: 1, height: 16, color: Colors.white),
          ],
          _PageTapBtn(
            tooltip: '上一页',
            icon: Icons.keyboard_arrow_up_rounded,
            onTap: () => EinkPageDispatcher.jumpPage(
              controller,
              up: true,
              reverse: reverse,
            ),
          ),
          Container(width: 1, height: 16, color: Colors.white),
          _PageTapBtn(
            tooltip: '下一页',
            icon: Icons.keyboard_arrow_down_rounded,
            onTap: () => EinkPageDispatcher.jumpPage(
              controller,
              up: false,
              reverse: reverse,
            ),
          ),
        ],
      ),
    );
  }
}

/// Drop-in replacement for indeterminate [CircularProgressIndicator].
/// Renders the exact unmodified spinning indicator outside E-ink mode;
/// in E-ink mode, renders a static high-contrast arc (same stroke/color/size)
/// so Flutter never fires 60fps repeat ticks that cause ghosting and drain.
class EinkCircularIndicator extends StatelessWidget {
  final double strokeWidth;
  final Color? color;
  final Animation<Color?>? valueColor;
  final Color? backgroundColor;
  final String? semanticsLabel;

  const EinkCircularIndicator({
    super.key,
    this.strokeWidth = 4.0,
    this.color,
    this.valueColor,
    this.backgroundColor,
    this.semanticsLabel,
  });

  @override
  Widget build(BuildContext context) {
    final eink = EinkScope.isEnabled(context);
    return CircularProgressIndicator(
      value: eink ? 0.72 : null,
      strokeWidth: strokeWidth,
      color: color,
      valueColor: valueColor,
      backgroundColor: backgroundColor,
      semanticsLabel: semanticsLabel ?? (eink ? '加载中' : null),
    );
  }
}

/// Drop-in replacement for indeterminate [LinearProgressIndicator].
/// Renders the exact unmodified animated bar outside E-ink mode;
/// in E-ink mode, renders a crisp static bar with zero ticker overhead.
class EinkLinearIndicator extends StatelessWidget {
  final double? minHeight;
  final Color? color;
  final Animation<Color?>? valueColor;
  final Color? backgroundColor;
  final String? semanticsLabel;

  const EinkLinearIndicator({
    super.key,
    this.minHeight,
    this.color,
    this.valueColor,
    this.backgroundColor,
    this.semanticsLabel,
  });

  @override
  Widget build(BuildContext context) {
    final eink = EinkScope.isEnabled(context);
    return LinearProgressIndicator(
      value: eink ? 0.65 : null,
      minHeight: minHeight,
      color: color,
      valueColor: valueColor,
      backgroundColor: backgroundColor,
      semanticsLabel: semanticsLabel ?? (eink ? '加载中' : null),
    );
  }
}

/// One-shot full-screen waveform pulse (90ms black -> 130ms white) to wash
/// away residual E-ink ghosting with zero background timer or state cost.
/// Strictly a no-op outside E-ink mode.
class EinkFlashOverlay {
  EinkFlashOverlay._();
  static bool _flashing = false;

  static void flash(BuildContext context) {
    if (_flashing || !EinkScope.isEnabled(context)) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _flashing = true;
    // Under EinkTheme.outerFilter, Colors.white renders pure black (#000000)
    // and Colors.black renders pure white (#FFFFFF).
    var phaseColor = Colors.white;
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => IgnorePointer(
        child: ColoredBox(
          color: phaseColor,
          child: const SizedBox.expand(),
        ),
      ),
    );
    overlay.insert(entry);
    Timer(const Duration(milliseconds: 90), () {
      if (!entry.mounted) {
        _flashing = false;
        return;
      }
      phaseColor = Colors.black;
      entry.markNeedsBuild();
      Timer(const Duration(milliseconds: 130), () {
        if (entry.mounted) entry.remove();
        _flashing = false;
      });
    });
  }
}

class _PageTapBtn extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  const _PageTapBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 34,
          height: 30,
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
  }
}
