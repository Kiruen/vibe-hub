import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/floating_ball_service.dart';

import 'jarvis_test.dart' show Fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dashboard font scale is bounded and restored through native settings',
    () async {
      const channel = MethodChannel('vibe/floating_ball');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var savedPercent = 100;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'updateSettings':
            savedPercent = call.arguments['panelFontPercent'] as int;
          case 'getSettings':
            return {'panelFontPercent': savedPercent};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final service = FloatingBallService.of(Fake());
      await service.updateSettings(panelFontPercent: 130);
      expect(service.panelFontPercent, 125);
      final restored = FloatingBallService.of(Fake());
      await restored.refreshStatus();
      expect(restored.panelFontPercent, 125);
      await restored.updateSettings(panelFontPercent: 80);
      expect(savedPercent, 85);
    },
  );

  test(
    'dashboard groups explicit aliases and keeps independent same-name chats',
    () {
      final client = Fake();
      final thread = client.hosts['201']!.threads['2']!;
      client.hosts['201']!.threads['2'] = thread.copyWith(status: 'active');
      client.hosts['201']!.threads['t3:linked'] = CodexThread.fromJson({
        ...thread.toJson(),
        'id': 't3:linked',
        'nativeThreadIds': ['2'],
        'status': 'active',
      });
      final service = FloatingBallService.of(client)..activeChatKey = '201::2';
      final snapshot = service.buildSnapshot();
      final rows = snapshot['threads'] as List;

      expect(rows, hasLength(4));
      expect(snapshot['activeCount'], 1);
      expect(rows.first['threadId'], 't3:linked');
      expect(rows.first['current'], isTrue);
      expect(service.isCurrentThread('201', 't3:linked'), isTrue);
      expect(service.isCurrentThread('201', '90'), isFalse);
      expect(service.isCurrentThread('202', '2'), isFalse);
    },
  );

  test(
    'floating ball deduplicates unchanged snapshots and pauses pushes when screen is off',
    () async {
      const channel = MethodChannel('vibe/floating_ball');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var updateCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'isAllowed':
            return true;
          case 'isEnabled':
            return true;
          case 'isScreenInteractive':
            return true;
          case 'updateSnapshot':
            updateCalls++;
            return null;
          case 'getSettings':
            return <String, Object?>{};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final client = Fake();
      final service = FloatingBallService.of(client);
      await service.refreshStatus();
      expect(updateCalls, 1);

      // Identical snapshot is deduplicated and not sent across MethodChannel.
      await service.pushSnapshotNow();
      expect(updateCalls, 1);

      // Screen off suppresses snapshot pushes and marks client non-interactive.
      await messenger.handlePlatformMessage(
        'vibe/floating_ball',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onScreenInteractive', {'interactive': false}),
        ),
        (_) {},
      );
      expect(client.screenInteractive, isFalse);
      await service.pushSnapshotNow(force: true);
      expect(updateCalls, 1);

      // Screen on immediately resumes and pushes fresh snapshot once.
      await messenger.handlePlatformMessage(
        'vibe/floating_ball',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onScreenInteractive', {'interactive': true}),
        ),
        (_) {},
      );
      expect(client.screenInteractive, isTrue);
      expect(updateCalls, 2);
    },
  );
}
