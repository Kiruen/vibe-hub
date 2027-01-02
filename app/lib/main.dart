import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'battlefield/rts_recorder.dart';
import 'screens/home_screen.dart';
import 'services/codex_client.dart';
import 'services/eink_mode.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.black,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const CodexMobileApp());
}

class CodexMobileApp extends StatefulWidget {
  const CodexMobileApp({super.key});

  @override
  State<CodexMobileApp> createState() => _CodexMobileAppState();
}

class _CodexMobileAppState extends State<CodexMobileApp>
    with WidgetsBindingObserver {
  final CodexClient _client = CodexClient();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _client.init().catchError((Object err, StackTrace st) {
      debugPrint('CodexClient init error: $err');
    });
    // Start persistent background battle blackbox recorder immediately (default ON).
    RtsBlackboxRecorder.instance.attachToClient(_client);
    unawaited(RtsBlackboxRecorder.instance.init());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only throttle/flush when truly backgrounded; shade pulls / dialogs fire `inactive`.
    if (state == AppLifecycleState.resumed) {
      _client.setPowerState(appResumed: true);
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _client.setPowerState(appResumed: false);
      unawaited(RtsBlackboxRecorder.instance.flushNow());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(RtsBlackboxRecorder.instance.flushNow());
    RtsBlackboxRecorder.instance.detachFromClient();
    _client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VibeHub',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        canvasColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          surface: Colors.black,
          onSurface: Colors.white,
          onSurfaceVariant: Color(0xFFA1A1AA),
          inverseSurface: Color(0xFF27272E),
          onInverseSurface: Colors.white,
          primary: Colors.white,
          onPrimary: Colors.black,
          secondary: Color(0xFFA5B4FC),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF27272E),
          contentTextStyle: const TextStyle(
            color: Colors.white,
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
          ),
          actionTextColor: const Color(0xFF93C5FD),
          closeIconColor: Colors.white70,
          showCloseIcon: true,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFF3F3F46), width: 0.8),
          ),
          elevation: 6,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: const Color(0xFF18181C),
          titleTextStyle: const TextStyle(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
          contentTextStyle: const TextStyle(
            color: Color(0xFFE4E4E7),
            fontSize: 14,
            height: 1.45,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFF2E2E36), width: 0.9),
          ),
        ),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: Color(0xFF141418),
          modalBackgroundColor: Color(0xFF141418),
        ),
        popupMenuTheme: PopupMenuThemeData(
          color: const Color(0xFF1E1E24),
          textStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFF33333B), width: 0.8),
          ),
        ),
        tooltipTheme: TooltipThemeData(
          decoration: BoxDecoration(
            color: const Color(0xFF27272E),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF3F3F46), width: 0.8),
          ),
          textStyle: const TextStyle(color: Colors.white, fontSize: 12),
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFF26262C),
          thickness: 0.8,
        ),
        textSelectionTheme: const TextSelectionThemeData(
          cursorColor: Color(0xFF60A5FA),
          selectionColor: Color(0x883B82F6),
          selectionHandleColor: Color(0xFF60A5FA),
        ),
        useMaterial3: true,
        splashFactory: InkRipple.splashFactory,
      ),
      builder: (context, child) => EinkShell(
        client: _client,
        child: _UiScaleMediaQuery(
          client: _client,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: HomeScreen(client: _client),
    );
  }
}

/// Rebuilds the root [MediaQuery] only when [CodexClient.uiScale] actually changes,
/// preventing full-app tree invalidations on every WebSocket ping/status event.
class _UiScaleMediaQuery extends StatefulWidget {
  final CodexClient client;
  final Widget child;
  const _UiScaleMediaQuery({required this.client, required this.child});

  @override
  State<_UiScaleMediaQuery> createState() => _UiScaleMediaQueryState();
}

class _UiScaleMediaQueryState extends State<_UiScaleMediaQuery> {
  late double _scale;

  @override
  void initState() {
    super.initState();
    _scale = widget.client.uiScale.clamp(0.5, 1.5);
    widget.client.addListener(_onClientChanged);
  }

  @override
  void didUpdateWidget(covariant _UiScaleMediaQuery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      oldWidget.client.removeListener(_onClientChanged);
      _scale = widget.client.uiScale.clamp(0.5, 1.5);
      widget.client.addListener(_onClientChanged);
    }
  }

  void _onClientChanged() {
    final next = widget.client.uiScale.clamp(0.5, 1.5);
    if ((next - _scale).abs() > 0.001 && mounted) {
      setState(() => _scale = next);
    }
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parentScaler = MediaQuery.textScalerOf(context);
    final baseFactor = parentScaler.scale(1.0);
    return MediaQuery.withNoTextScaling(
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear((baseFactor * _scale).clamp(0.5, 2.0)),
        ),
        child: widget.child,
      ),
    );
  }
}
