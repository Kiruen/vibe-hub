import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/floating_ball_service.dart';

import 'jarvis_test.dart' show Fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dashboard groups explicit aliases and keeps independent same-name chats', () {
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
  });
}
