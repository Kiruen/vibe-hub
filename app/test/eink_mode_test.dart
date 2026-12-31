import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/screens/eink_desk_dashboard.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/eink_mode.dart';

List<double> _applyMatrix(List<double> m, double r, double g, double b) {
  double c(int row) =>
      (m[row * 5] * r +
              m[row * 5 + 1] * g +
              m[row * 5 + 2] * b +
              m[row * 5 + 4])
          .clamp(0.0, 255.0);
  return <double>[c(0), c(1), c(2)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('vibe/eink'),
      (_) async => null,
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vibe/eink'), null);
  });

  group('EinkTheme color matrices', () {
    test('dark UI surfaces map to pure white (#FFFFFF)', () {
      for (final rgb in const <List<double>>[
        [0, 0, 0],
        [18, 18, 21], // #121215
        [28, 28, 30], // #1C1C1E
        [30, 30, 36], // #1E1E24
      ]) {
        final out = _applyMatrix(EinkTheme.outerMatrix, rgb[0], rgb[1], rgb[2]);
        expect(out[0], 255.0);
        expect(out[1], 255.0);
        expect(out[2], 255.0);
      }
    });

    test('primary and secondary text map to pure black (#000000)', () {
      for (final rgb in const <List<double>>[
        [255, 255, 255],
        [228, 228, 231], // #E4E4E7
        [161, 161, 170], // #A1A1AA
      ]) {
        final out = _applyMatrix(EinkTheme.outerMatrix, rgb[0], rgb[1], rgb[2]);
        expect(out[0], 0.0);
        expect(out[1], 0.0);
        expect(out[2], 0.0);
      }
    });

    test('card border greys remain crisp visible hairlines', () {
      for (final rgb in const <List<double>>[
        [46, 46, 52], // #2E2E34
        [63, 63, 70], // #3F3F46
      ]) {
        final out = _applyMatrix(EinkTheme.outerMatrix, rgb[0], rgb[1], rgb[2]);
        expect(out[0], greaterThan(40.0));
        expect(out[0], lessThan(240.0));
      }
    });

    test('photoGuardMatrix is exact unclipped inverse of outerMatrix', () {
      for (var lum = 0; lum <= 255; lum += 5) {
        final v = lum.toDouble();
        // Raw (unclamped) inner output must stay inside [0, 255].
        final m = EinkTheme.photoGuardMatrix;
        final innerRaw = m[0] * v + m[1] * v + m[2] * v + m[4];
        expect(innerRaw, greaterThanOrEqualTo(0.0));
        expect(innerRaw, lessThanOrEqualTo(255.0));

        final inner = _applyMatrix(EinkTheme.photoGuardMatrix, v, v, v);
        final roundTrip = _applyMatrix(
          EinkTheme.outerMatrix,
          inner[0],
          inner[1],
          inner[2],
        );
        expect((roundTrip[0] - v).abs(), lessThan(0.05));
        expect((roundTrip[1] - v).abs(), lessThan(0.05));
        expect((roundTrip[2] - v).abs(), lessThan(0.05));
      }
    });
  });

  group('EinkShell & pass-through guarantees', () {
    testWidgets('default einkMode=false is strict zero-overhead pass-through',
        (tester) async {
      final client = CodexClient();
      expect(client.einkMode, isFalse);

      bool? scopeEnabled;
      bool? disableAnimations;
      await tester.pumpWidget(
        MaterialApp(
          home: EinkShell(
            client: client,
            child: Builder(
              builder: (context) {
                scopeEnabled = EinkScope.isEnabled(context);
                disableAnimations = MediaQuery.of(context).disableAnimations;
                return const EinkPhotoGuard(child: Text('hello'));
              },
            ),
          ),
        ),
      );

      expect(scopeEnabled, isFalse);
      expect(disableAnimations, isFalse);
      expect(find.byType(ColorFiltered), findsNothing);
      expect(find.text('hello'), findsOneWidget);
      client.dispose();
    });

    testWidgets('toggling einkMode=true enables filter, no-anim, and guard',
        (tester) async {
      final client = CodexClient();
      bool? scopeEnabled;
      bool? disableAnimations;
      InteractiveInkFeatureFactory? splashFactory;

      await tester.pumpWidget(
        MaterialApp(
          home: EinkShell(
            client: client,
            child: Builder(
              builder: (context) {
                scopeEnabled = EinkScope.isEnabled(context);
                disableAnimations = MediaQuery.of(context).disableAnimations;
                splashFactory = Theme.of(context).splashFactory;
                return const EinkPhotoGuard(child: Text('photo'));
              },
            ),
          ),
        ),
      );

      await client.setEinkMode(true);
      await tester.pump();

      expect(scopeEnabled, isTrue);
      expect(disableAnimations, isTrue);
      expect(splashFactory, equals(NoSplash.splashFactory));
      // 1 for EinkShell outerFilter + 1 for EinkPhotoGuard photoGuardFilter.
      expect(find.byType(ColorFiltered), findsNWidgets(2));

      await client.setEinkMode(false);
      await tester.pump();

      expect(scopeEnabled, isFalse);
      expect(disableAnimations, isFalse);
      expect(find.byType(ColorFiltered), findsNothing);
      client.dispose();
    });

    test('eink prefs persist locally across CodexClient instances', () async {
      final c1 = CodexClient();
      await c1.setEinkMode(true);
      await c1.setEinkVolumePaging(false);
      c1.dispose();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('codex_eink_mode_v1'), isTrue);
      expect(prefs.getBool('codex_eink_volume_paging_v1'), isFalse);

      // Verify not part of cloud config backup.
      final c2 = CodexClient();
      final exported = c2.exportConfigJson();
      expect(exported.contains('eink'), isFalse);
      expect(exported.contains('codex_eink'), isFalse);
      c2.dispose();
    });
  });

  group('EinkPageDispatcher & EinkPageButtons', () {
    testWidgets('jumpPage handles normal and reverse ListViews accurately',
        (tester) async {
      final normalCtrl = ScrollController();
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 400,
            child: ListView.builder(
              controller: normalCtrl,
              itemCount: 40,
              itemBuilder: (_, i) => SizedBox(height: 100, child: Text('$i')),
            ),
          ),
        ),
      );

      expect(normalCtrl.offset, 0.0);
      EinkPageDispatcher.jumpPage(normalCtrl, up: false, reverse: false);
      await tester.pump();
      expect(normalCtrl.offset, greaterThan(300.0));
      final afterDown = normalCtrl.offset;

      EinkPageDispatcher.jumpPage(normalCtrl, up: true, reverse: false);
      await tester.pump();
      expect(normalCtrl.offset, lessThan(afterDown));
      expect(normalCtrl.offset, 0.0);

      final revCtrl = ScrollController();
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 400,
            child: ListView.builder(
              controller: revCtrl,
              reverse: true,
              itemCount: 40,
              itemBuilder: (_, i) => SizedBox(height: 100, child: Text('$i')),
            ),
          ),
        ),
      );

      // In reverse: true timeline, up jumps toward older history (higher offset).
      EinkPageDispatcher.jumpPage(revCtrl, up: true, reverse: true);
      await tester.pump();
      final revUp = revCtrl.offset;
      expect(revUp, greaterThan(300.0));

      EinkPageDispatcher.jumpPage(revCtrl, up: false, reverse: true);
      await tester.pump();
      expect(revCtrl.offset, math.max(0.0, revUp - revCtrl.position.viewportDimension * 0.88));

      normalCtrl.dispose();
      revCtrl.dispose();
    });

    testWidgets('EinkPageButtons hidden when disabled, pages when enabled',
        (tester) async {
      final client = CodexClient();
      final ctrl = ScrollController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EinkShell(
              client: client,
              child: Stack(
                children: [
                  EinkPageHost(
                    controller: ctrl,
                    child: ListView.builder(
                      controller: ctrl,
                      itemCount: 30,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 100, child: Text('row $i')),
                    ),
                  ),
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: EinkPageButtons(controller: ctrl),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsNothing);

      await client.setEinkMode(true);
      await tester.pump();

      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pump();
      expect(ctrl.offset, greaterThan(300.0));

      await tester.tap(find.byIcon(Icons.keyboard_arrow_up_rounded));
      await tester.pump();
      expect(ctrl.offset, 0.0);

      ctrl.dispose();
      client.dispose();
    });
  });

  group('EinkTheme scroll & animation helpers', () {
    testWidgets('returns normal physics and durations when einkMode=false',
        (tester) async {
      final client = CodexClient();
      ScrollPhysics? physics;
      ScrollPhysics? alwaysPhysics;
      Duration? dur;

      await tester.pumpWidget(
        MaterialApp(
          home: EinkShell(
            client: client,
            child: Builder(
              builder: (context) {
                physics = EinkTheme.scrollPhysicsFor(context);
                alwaysPhysics = EinkTheme.scrollPhysicsFor(
                  context,
                  alwaysScrollable: true,
                );
                dur = EinkTheme.animDurationFor(
                  context,
                  const Duration(milliseconds: 160),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(physics, isA<BouncingScrollPhysics>());
      expect(alwaysPhysics, isA<BouncingScrollPhysics>());
      expect(alwaysPhysics?.parent, isA<AlwaysScrollableScrollPhysics>());
      expect(dur, const Duration(milliseconds: 160));
      client.dispose();
    });

    testWidgets('returns clamping physics and zero duration when einkMode=true',
        (tester) async {
      final client = CodexClient();
      await client.setEinkMode(true);
      ScrollPhysics? physics;
      ScrollPhysics? alwaysPhysics;
      Duration? dur;

      await tester.pumpWidget(
        MaterialApp(
          home: EinkShell(
            client: client,
            child: Builder(
              builder: (context) {
                physics = EinkTheme.scrollPhysicsFor(context);
                alwaysPhysics = EinkTheme.scrollPhysicsFor(
                  context,
                  alwaysScrollable: true,
                );
                dur = EinkTheme.animDurationFor(
                  context,
                  const Duration(milliseconds: 160),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(physics, isA<ClampingScrollPhysics>());
      expect(alwaysPhysics, isA<ClampingScrollPhysics>());
      expect(alwaysPhysics?.parent, isA<AlwaysScrollableScrollPhysics>());
      expect(dur, Duration.zero);
      client.dispose();
    });
  });

  group('EinkDeskDashboardScreen power efficiency helpers', () {
    test('nextMinuteDelay aligns cleanly just past the next minute boundary',
        () {
      expect(
        EinkDeskDashboardScreen.nextMinuteDelay(DateTime(2026, 12, 31, 15, 0, 0)),
        const Duration(milliseconds: 60120),
      );
      expect(
        EinkDeskDashboardScreen.nextMinuteDelay(
          DateTime(2026, 12, 31, 15, 0, 30, 500),
        ),
        const Duration(milliseconds: 29620),
      );
      expect(
        EinkDeskDashboardScreen.nextMinuteDelay(
          DateTime(2026, 12, 31, 15, 0, 59, 990),
        ),
        const Duration(milliseconds: 130),
      );
    });

    test('buildSignature stays stable across unrelated state and changes on timeout',
        () async {
      final client = CodexClient();
      final sig1 = EinkDeskDashboardScreen.buildSignature(client);
      final sig2 = EinkDeskDashboardScreen.buildSignature(client);
      expect(sig2, sig1);

      await client.setEinkDeskTimeoutMinutes(10);
      final sig3 = EinkDeskDashboardScreen.buildSignature(client);
      expect(sig3, isNot(sig1));
      client.dispose();
    });

    testWidgets('pauses battery polling while paused and resumes cleanly',
        (tester) async {
      var batteryCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('vibe/eink'),
        (call) async {
          if (call.method == 'getBatteryInfo') {
            batteryCalls++;
            return <String, Object>{'level': 88, 'charging': false};
          }
          return null;
        },
      );

      final client = CodexClient();
      await tester.pumpWidget(
        MaterialApp(
          home: EinkDeskDashboardScreen(client: client),
        ),
      );
      await tester.pump();
      expect(batteryCalls, 1);

      // Simulate screen off / backgrounding: advancing 5 minutes should NOT poll battery.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 5));
      expect(batteryCalls, 1);

      // Resuming should immediately sync battery once and resume minute ticks.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(batteryCalls, 2);

      // Reset lifecycle state cleanly for subsequent tests.
      client.dispose();
    });
  });

  group('E-ink static indicators, flash pulse, and idle heartbeat', () {
    testWidgets(
        'EinkCircularIndicator and EinkLinearIndicator animate only outside E-ink mode',
        (tester) async {
      final client = CodexClient();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EinkShell(
              client: client,
              child: const Column(
                children: [
                  EinkCircularIndicator(strokeWidth: 2),
                  EinkLinearIndicator(minHeight: 2),
                ],
              ),
            ),
          ),
        ),
      );

      final cOff = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      final lOff = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(cOff.value, isNull);
      expect(lOff.value, isNull);

      await client.setEinkMode(true);
      await tester.pump();

      final cOn = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      final lOn = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(cOn.value, isNotNull);
      expect(lOn.value, isNotNull);
      client.dispose();
    });

    testWidgets('EinkFlashOverlay pulses black->white only in E-ink mode',
        (tester) async {
      final client = CodexClient();
      BuildContext? innerCtx;

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              EinkShell(client: client, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                innerCtx = ctx;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      // No-op when E-ink mode is disabled.
      EinkFlashOverlay.flash(innerCtx!);
      await tester.pump();
      expect(find.byType(ColoredBox), findsNothing);

      // Pulses Colors.white (rendered black) -> Colors.black (rendered white).
      await client.setEinkMode(true);
      await tester.pump();
      EinkFlashOverlay.flash(innerCtx!);
      await tester.pump();
      final phase1 = tester.widget<ColoredBox>(find.byType(ColoredBox).last);
      expect(phase1.color, Colors.white);

      await tester.pump(const Duration(milliseconds: 95));
      final phase2 = tester.widget<ColoredBox>(find.byType(ColoredBox).last);
      expect(phase2.color, Colors.black);

      await tester.pump(const Duration(milliseconds: 140));
      expect(find.byType(ColoredBox), findsNothing);
      client.dispose();
    });

    testWidgets('EinkPageButtons triggers clear-ghosting callback',
        (tester) async {
      final client = CodexClient();
      await client.setEinkMode(true);
      final ctrl = ScrollController();
      var cleared = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EinkShell(
              client: client,
              child: EinkPageButtons(
                controller: ctrl,
                onClearGhosting: () => cleared++,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.layers_clear_outlined));
      await tester.pump();
      expect(cleared, 1);

      ctrl.dispose();
      client.dispose();
    });

    test('CodexClient relaxes idle foreground heartbeat only in E-ink mode',
        () async {
      final client = CodexClient();
      expect(
        client.heartbeatIntervalForTest(isDirect: true),
        const Duration(seconds: 20),
      );
      expect(
        client.heartbeatIntervalForTest(isDirect: false),
        const Duration(seconds: 30),
      );

      await client.setEinkMode(true);
      expect(
        client.heartbeatIntervalForTest(isDirect: true),
        const Duration(seconds: 45),
      );
      expect(
        client.heartbeatIntervalForTest(isDirect: false),
        const Duration(seconds: 60),
      );

      client.setPowerState(screenInteractive: false);
      expect(client.heartbeatIntervalForTest(isDirect: true), isNull);

      client.dispose();
    });
  });
}
