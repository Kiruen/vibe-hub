import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/widgets/file_preview_sheet.dart';

class _FakePreviewClient extends CodexClient {
  _FakePreviewClient({required this.pngBytes, this.streamUrl});

  final Uint8List pngBytes;
  final String? streamUrl;

  @override
  Future<Map<String, dynamic>> readTextFile(String hostId, String path) async =>
      {
        'path': path,
        'name': 'CN600-CrystalDiskInfo.png',
        'kind': 'image',
        'mime': 'image/png',
        'size': pngBytes.length,
      };

  @override
  String? fileStreamUrl(String hostId, String path, {bool download = false}) =>
      streamUrl;

  @override
  Future<Uint8List> downloadFileBytes(
    String hostId,
    String path, {
    int maxBytes = 24 * 1024 * 1024,
    int chunkSize = 512 * 1024,
    void Function(int received, int total)? onProgress,
  }) async => pngBytes;
}

void main() {
  // 1x1 transparent PNG.
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  testWidgets('long-pressing opened RPC image shows context menu', (
    tester,
  ) async {
    final client = _FakePreviewClient(pngBytes: png);
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilePreviewSheet(
              client: client,
              hostId: 'host',
              path: r'C:\tmp\CN600-CrystalDiskInfo.png',
              label: 'CN600-CrystalDiskInfo.png',
              scrollController: ScrollController(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(InteractiveViewer));
    await tester.pumpAndSettle();

    expect(find.text('查看高清原图'), findsOneWidget);
    expect(find.text('复制图片文件名'), findsOneWidget);
    expect(find.text('复制路径 / 链接'), findsOneWidget);
  });

  testWidgets(
    'long-pressing direct streamUrl image shows menu with external open',
    (tester) async {
      final client = _FakePreviewClient(
        pngBytes: png,
        streamUrl: 'http://127.0.0.1:1/test.png',
      );
      addTearDown(client.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FilePreviewSheet(
              client: client,
              hostId: 'host',
              path: r'C:\tmp\CN600-CrystalDiskInfo.png',
              label: 'CN600-CrystalDiskInfo.png',
              scrollController: ScrollController(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await tester.longPress(find.byType(InteractiveViewer));
      await tester.pumpAndSettle();

      expect(find.text('查看高清原图'), findsOneWidget);
      expect(find.text('外部打开 / 下载'), findsOneWidget);
      expect(find.text('复制图片文件名'), findsOneWidget);
      expect(find.text('复制路径 / 链接'), findsOneWidget);
    },
  );
}
