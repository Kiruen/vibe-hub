import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
}
