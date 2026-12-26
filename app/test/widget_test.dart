import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:vibe_hub/main.dart';
import 'package:vibe_hub/screens/settings_screen.dart';
import 'package:vibe_hub/services/codex_client.dart';

void main() {
  testWidgets(
    'Settings tabs allow direct access and preserve connection edits',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'VibeHub',
        packageName: 'com.capable.vibe_hub',
        version: '9.8.7',
        buildNumber: '432',
        buildSignature: '',
      );
      final client = CodexClient();
      addTearDown(client.dispose);
      await tester.pumpWidget(
        MaterialApp(home: SettingsScreen(client: client)),
      );
      await tester.enterText(
        find.byType(TextField).first,
        'ws://localhost:17880/ws',
      );
      for (final tab in [
        ('显示', '精确时间显示（年月日时分秒）'),
        ('备份', '一键备份到云端'),
        ('文件', '单文件透传上限'),
        ('联动', '事件产生、嗅探与 Webhook 管理'),
        ('关于', '版本'),
      ]) {
        await tester.tap(find.text(tab.$1));
        await tester.pumpAndSettle();
        expect(find.text(tab.$2), findsOneWidget);
      }
      expect(find.text('VibeHub v9.8.7 (432)'), findsOneWidget);
      await tester.tap(find.text('连接'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'ws://localhost:17880/ws',
      );
    },
  );

  testWidgets('CodexMobileApp renders VibeHub header', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const CodexMobileApp());
    expect(find.text('VibeHub'), findsOneWidget);
  });

  testWidgets(
    'HomeScreen two-stage back press shows toast first and moves to background on second press',
    (WidgetTester tester) async {
      int moveToBgCalls = 0;
      const channel = MethodChannel('com.capable.vibe_hub/app');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'moveToBackground') {
              moveToBgCalls++;
              return true;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await tester.pumpWidget(const CodexMobileApp());
      await tester.pump();

      // First system back -> shows toast, does NOT move to background
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('再按一次返回桌面（后台保活）'), findsOneWidget);
      expect(moveToBgCalls, 0);

      // Second system back within 2s -> invokes moveToBackground
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(moveToBgCalls, 1);
    },
  );
}
