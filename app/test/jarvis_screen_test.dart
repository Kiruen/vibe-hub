import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/jarvis/model_settings.dart';
import 'package:vibe_hub/jarvis/screen.dart';
import 'package:vibe_hub/jarvis/session.dart';
import 'package:vibe_hub/services/codex_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CodexClient client;
  late JarvisSession session;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    client = CodexClient();
    session = JarvisSession.of(client);
  });

  tearDown(() {
    JarvisSession.voice.setMethodCallHandler(null);
    session.dispose();
    client.dispose();
  });

  Future<void> settings(WidgetTester tester) async {
    session.d.ai.provider = 'custom';
    await tester.pumpWidget(MaterialApp(home: JarvisModelSettings(session)));
  }

  void phone(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('editing an automatic endpoint preserves model and switches to direct mode', (tester) async {
    session.d.ai
      ..base = 'http://bridge.test/v1'
      ..model = 'local-model'
      ..embedding = 'local-embedding'
      ..key = 'not-for-another-host';
    await tester.pumpWidget(MaterialApp(home: JarvisModelSettings(session)));
    await tester.enterText(find.byType(TextField).first, 'http://gateway.test/v1');
    await tester.pumpAndSettle();
    expect(find.byTooltip('获取模型列表'), findsOneWidget);
    expect(find.text('local-model'), findsOneWidget);
    expect(find.text('local-embedding'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).at(2)).controller!.text,isEmpty);
    await tester.enterText(find.byType(TextField).at(1),'alternate');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(session.d.ai.provider,'custom');
    expect(session.d.ai.base,'http://gateway.test/v1');
    expect(session.d.ai.model,'alternate');
    expect(session.d.ai.proxy,isNull);
    expect((await SharedPreferences.getInstance()).getString('j.model'),'alternate');
  });

  testWidgets('model discovery validates address but does not require model', (
    tester,
  ) async {
    session.d.ai.base = 'not-an-address';
    await settings(tester);
    await tester.tap(find.byTooltip('获取模型列表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('有效的 HTTP'), findsOneWidget);
    expect(find.text('必填'), findsNothing);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('必填'), findsOneWidget);
  });

  testWidgets('wrong endpoint and orphan embedding key block saving', (
    tester,
  ) async {
    session.d.ai
      ..base = 'http://localhost:11434/v1/chat/completions'
      ..model = 'local'
      ..embeddingKey = 'test';
    await settings(tester);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('API 根地址'), findsOneWidget);
    expect(find.text('请填写独立 Embedding 地址'), findsOneWidget);
  });

  testWidgets('provider drafts are isolated and remask secrets on return', (
    tester,
  ) async {
    session.d.ai
      ..base = 'http://localhost:9001/v1'
      ..model = 'test-model'
      ..key = 'test-token';
    await settings(tester);
    TextField token() => tester.widget<TextField>(find.byType(TextField).at(2));
    expect(token().obscureText, isTrue);
    await tester.tap(find.byTooltip('显示密钥').first);
    await tester.pump();
    expect(token().obscureText, isFalse);
    Future<void> choose(String option) async {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    await choose('Ollama');
    expect(token().controller!.text, isEmpty);
    expect(find.text('http://localhost:11434/v1'), findsOneWidget);
    await choose('OpenAI 兼容接口');
    expect(token().obscureText, isTrue);
    expect(token().controller!.text, 'test-token');
    expect(find.text('test-model'), findsOneWidget);
  });

  testWidgets('off-screen invalid fields remain validated on narrow screens', (
    tester,
  ) async {
    phone(tester, const Size(320, 480));
    session.d.ai
      ..outputTokens = 384
      ..timeoutSeconds = 37
      ..contextWindow = 12288;
    await settings(tester);
    await tester.ensureVisible(find.text('测试连接'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('必填'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('busy keyboard submit preserves draft and does not dispatch', (
    tester,
  ) async {
    phone(tester, const Size(320, 260));
    session
      ..active = true
      ..busy = true;
    await tester.pumpWidget(MaterialApp(home: JarvisScreen(client)));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField), '未发送的补充');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(find.text('未发送的补充'), findsOneWidget);
    expect(session.log, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
