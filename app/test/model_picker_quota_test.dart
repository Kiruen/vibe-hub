import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/widgets/model_picker_quota.dart';

class _QuotaClient extends Fake implements CodexClient {
  static const data = <String, dynamic>{
    'codex': {'loggedIn': true, 'primaryUsedPct': 86.25},
    'antigravity': {
      'loggedIn': true,
      'lines': [
        'Gemini\tFive hours\t05.57%',
        'Gemini\tWeek\t81%',
        'Claude\tWeek\t25%',
      ],
    },
  };

  bool refreshed = false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  int? getCachedHostQuotaAgeSeconds(String hostId) => null;

  @override
  Map<String, dynamic>? getCachedHostQuota(String hostId) {
    expect(hostId, 'host-1');
    return data;
  }

  @override
  Future<Map<String, dynamic>> fetchHostQuota(
    String hostId, {
    bool force = false,
  }) async {
    expect(hostId, 'host-1');
    if (force) refreshed = true;
    return data;
  }
}

void main() {
  testWidgets(
    'shows host quota and refreshes it without converting missing windows to zero',
    (tester) async {
      final client = _QuotaClient();
      Future<void> showProvider(String provider) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 280,
                  child: ModelPickerQuota(
                    client: client,
                    hostId: 'host-1',
                    provider: provider,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await showProvider('codex');
      expect(find.text('剩 13.75%'), findsOneWidget);
      expect(find.text('7 天'), findsNothing);
      await tester.tap(find.byTooltip('刷新额度'));
      await tester.pumpAndSettle();
      expect(client.refreshed, isTrue);

      await showProvider('antigravity');
      expect(find.text('剩 5.57%'), findsOneWidget);
      expect(find.text('剩 25.00%'), findsNothing);
      await tester.tap(find.byTooltip('展开全部额度窗口'));
      await tester.pumpAndSettle();
      expect(find.text('剩 25.00%'), findsOneWidget);
    },
  );
}
