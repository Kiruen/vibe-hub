import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/home_screen.dart';
import 'services/codex_client.dart';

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
    _client.init();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_client.isConnected) {
      _client.reconnectNow();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
          primary: Colors.white,
          secondary: Color(0xFFA5B4FC),
        ),
        textSelectionTheme: const TextSelectionThemeData(
          cursorColor: Color(0xFF60A5FA),
          selectionColor: Color(0x883B82F6),
          selectionHandleColor: Color(0xFF60A5FA),
        ),
        useMaterial3: true,
        splashFactory: InkRipple.splashFactory,
      ),
      builder: (context, child) {
        return ListenableBuilder(
          listenable: _client,
          builder: (context, _) {
            final sysScale =
                View.of(context).platformDispatcher.textScaleFactor;
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler:
                    TextScaler.linear(sysScale * _client.uiScale.clamp(0.5, 1.5)),
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
        );
      },
      home: HomeScreen(client: _client),
    );
  }
}
