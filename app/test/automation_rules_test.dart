import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/rule_models.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/widgets/automation_rules_sheet.dart';

class FakeRulesClient extends CodexClient {
  final List<Map<String, dynamic>> createdPayloads = [];
  final List<Map<String, dynamic>> rules = [];
  final List<Map<String, dynamic>> logs = [];

  @override
  Future<Map<String, dynamic>> request(
    String hostId,
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    switch (method) {
      case 'rules.meta':
        return {
          'hostId': hostId,
          'hostName': 'TestPC',
          'llmAvailable': true,
          'capclipConfigured': true,
          'config': {
            'paused': false,
            'capclipWsUrl': 'ws://127.0.0.1:8765/ws',
            'capclipGroupId': 'grp-test',
            'jarvisBase': 'http://127.0.0.1:8000/v1',
            'jarvisModel': 'qwen-test',
          },
          'triggerCategories': [
            {'id': 'time', 'label': '时间与定时', 'icon': 'schedule'},
            {'id': 'quota', 'label': '额度与限流', 'icon': 'bolt'},
            {'id': 'reply', 'label': '回复与内容', 'icon': 'regex'},
            {'id': 'llm', 'label': 'LLM 智能判断', 'icon': 'auto_awesome'},
          ],
          'actionCategories': [
            {'id': 'chat', 'label': '消息与会话', 'icon': 'send'},
            {'id': 'notify', 'label': '通知与提醒', 'icon': 'notifications'},
          ],
          'triggers': [
            {
              'type': 'time.at',
              'category': 'time',
              'label': '指定时间发送',
              'description': '到达指定时间后触发',
              'scopes': ['global', 'thread'],
              'mode': 'poll',
              'supportsQuotaPreset': true,
              'defaultConfig': {},
            },
            {
              'type': 'quota.primary_reset',
              'category': 'quota',
              'label': '小时/5h 额度恢复后',
              'description': '5h 额度恢复后触发',
              'scopes': ['global', 'thread'],
              'mode': 'poll',
              'supportsQuotaPreset': true,
              'defaultConfig': {'bufferSeconds': 30},
            },
            {
              'type': 'reply.regex',
              'category': 'reply',
              'label': '回复匹配正则',
              'description': '命中正则后触发',
              'scopes': ['global', 'thread'],
              'mode': 'event',
              'defaultConfig': {'pattern': '', 'flags': 'i'},
            },
            {
              'type': 'llm.judge_reply',
              'category': 'llm',
              'label': 'LLM 判断回复符合要求',
              'description': '复用 Jarvis 模型判定',
              'scopes': ['global', 'thread'],
              'mode': 'event',
              'defaultConfig': {'prompt': ''},
            },
          ],
          'actions': [
            {
              'type': 'chat.send_draft',
              'category': 'chat',
              'label': '发送输入框草稿',
              'description': '发送草稿和附件',
              'defaultConfig': {},
            },
            {
              'type': 'chat.new_thread',
              'category': 'chat',
              'label': '新建对话并发送消息',
              'description': '新建对话',
              'defaultConfig': {},
            },
            {
              'type': 'notify.capclip',
              'category': 'notify',
              'label': '发送 Capclip 内部通知',
              'description': '推送内部通知',
              'defaultConfig': {},
            },
          ],
          'recipes': [
            {
              'id': 'quota_5h_continue',
              'name': '5h 额度恢复后继续发送',
              'description': '额度恢复自动继续',
              'scope': 'both',
              'trigger': {
                'type': 'quota.primary_reset',
                'config': {'bufferSeconds': 30},
              },
              'actions': [
                {'type': 'chat.send_draft', 'config': {}},
              ],
              'oneShot': true,
            },
          ],
        };
      case 'rules.list':
        return {'rules': rules};
      case 'rules.logs':
        return {'logs': logs};
      case 'rules.quotaPreset':
        final resetAt =
            DateTime(2026, 12, 28, 3, 0).millisecondsSinceEpoch;
        return {
          'options': [
            {
              'id': 'primary',
              'label': '下次小时/5h 额度恢复',
              'resetAtMs': resetAt,
              'resetIso': DateTime.fromMillisecondsSinceEpoch(resetAt)
                  .toUtc()
                  .toIso8601String(),
              'suggestedAtMs': resetAt + 30000,
              'suggestedIso':
                  DateTime.fromMillisecondsSinceEpoch(resetAt + 30000)
                      .toUtc()
                      .toIso8601String(),
              'remainingSeconds': 1800,
              'bufferSeconds': 30,
              'usedPct': 96,
            },
          ],
        };
      case 'rules.create':
        createdPayloads.add(params);
        final created = {
          'id': 'rule-1',
          ...params,
          'enabled': true,
          'runCount': 0,
          'lastStatus': 'idle',
          'lastError': '',
          'attachmentCount': (params['attachments'] as List?)?.length ?? 0,
          'createdAtMs': DateTime.now().millisecondsSinceEpoch,
        };
        rules.add(created);
        return created;
      case 'rules.toggle':
        for (final r in rules) {
          if (r['id'] == params['id']) r['enabled'] = params['enabled'];
        }
        return {'ok': true};
      case 'rules.delete':
        rules.removeWhere((r) => r['id'] == params['id']);
        return {'deleted': 1};
      default:
        return {'ok': true};
    }
  }
}

void main() {
  test('encodePendingAttachmentsForRule encodes bytes to base64', () {
    final encoded = encodePendingAttachmentsForRule([
      PendingAttachment(
        kind: 'file',
        name: 'demo.txt',
        mime: 'text/plain',
        bytes: utf8.encode('hello'),
      ),
    ]);
    expect(encoded.length, 1);
    expect(encoded.first['name'], 'demo.txt');
    expect(encoded.first['dataBase64'], base64Encode(utf8.encode('hello')));
  });

  test('RuleCatalogMeta and AutomationRule parse JSON safely', () {
    final rule = AutomationRule.fromJson({
      'id': 'r1',
      'name': '测试规则',
      'scope': 'thread',
      'threadId': 't1',
      'enabled': true,
      'oneShot': true,
      'trigger': {'type': 'reply.regex', 'config': {'pattern': 'OK'}},
      'actions': [{'type': 'notify.capclip', 'config': {}}],
      'attachmentCount': 2,
      'runCount': 3,
    });
    expect(rule.triggerType, 'reply.regex');
    expect(rule.attachmentCount, 2);
    expect(rule.runCount, 3);
  });

  testWidgets('AutomationRulesSheet fetches quota preset and creates delegated rule with attachments',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2200);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = FakeRulesClient();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AutomationRulesSheet(
            client: client,
            initialHostId: 'pc-1',
            scope: 'thread',
            threadId: 't-100',
            threadTitle: '发布回归',
            cwd: 'C:/repo',
            initialDraftText: '额度恢复后继续跑测试',
            initialAttachments: [
              PendingAttachment(
                kind: 'file',
                name: 'report.txt',
                mime: 'text/plain',
                bytes: utf8.encode('data'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('对话延迟规则'), findsOneWidget);
    expect(find.text('一键获取下次小时/周额度恢复时间'), findsOneWidget);
    await tester.ensureVisible(find.text('report.txt'));
    expect(find.text('report.txt'), findsOneWidget);

    // One-click fetch next hourly/weekly quota reset time
    await tester.ensureVisible(find.text('一键获取下次小时/周额度恢复时间'));
    await tester.tap(find.text('一键获取下次小时/周额度恢复时间'));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-28 03:00'), findsOneWidget);

    // Dismiss toast snackbar sitting over bottom button, then submit rule
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    final submitBtn = find.text('创建并委托 PC 端监控');
    await tester.ensureVisible(submitBtn);
    await tester.pumpAndSettle();
    await tester.tap(submitBtn);
    await tester.pumpAndSettle();

    expect(client.createdPayloads.length, 1);
    final payload = client.createdPayloads.first;
    expect(payload['scope'], 'thread');
    expect(payload['threadId'], 't-100');
    expect(payload['draftText'], '额度恢复后继续跑测试');
    expect((payload['attachments'] as List).length, 1);
    expect(payload['trigger']['type'], 'time.at');

    // Switched to rules list tab and displays created rule
    expect(find.text('规则列表 (1)'), findsOneWidget);
    expect(find.text('手机委托'), findsNothing); // desktop test platform
    expect(find.text('单次'), findsOneWidget);
  });
}
