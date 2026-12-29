import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import '../services/codex_client.dart';

class NlsStream {
  NlsStream(this.client);
  final CodexClient client;
  WebSocket? _socket;
  String? _stopFrame;
  Completer<bool>? _drain;
  bool get draining => _drain != null;
  int _generation = 0;
  Timer? _watchdog;
  final _random = Random.secure();
  double sentenceConfidence = -1;
  int beginMs = -1, endMs = -1;
  Map? _credentials;
  bool get connected => _socket != null;
  String _id() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<Map> _token() async {
    final rawExpires = (_credentials?['expiresAt'] as num?) ?? 0;
    final expiresMs = rawExpires > 0 && rawExpires < 1000000000000
        ? rawExpires * 1000
        : rawExpires;
    if (expiresMs > DateTime.now().millisecondsSinceEpoch + 120000) {
      return _credentials!;
    }
    for (final h in client.hostList.where((h) => h.online).toList()) {
      try {
        final value = await client.request(
          h.id,
          'jarvis.nlsToken',
          {},
          timeout: const Duration(seconds: 5),
        );
        if (value['appKey'] is String && value['token'] is String) {
          _credentials = value;
          return value;
        }
      } catch (_) {}
    }
    throw StateError('NLS 未配置或 Bridge 离线');
  }

  Future<void> start({
    required Future<void> Function() ready,
    required void Function(String) partial,
    required void Function(String) sentence,
    required void Function(String) error,
  }) async {
    stop();
    final generation = _generation;
    void failed(String message) {
      if (generation != _generation) return;
      stop();
      error(message);
    }

    try {
      final cfg = await _token();
      if (generation != _generation) return;
      final uri = Uri.https('nls-gateway.cn-shanghai.aliyuncs.com', '/ws/v1', {
        'token': cfg['token'],
      });
      final http = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      WebSocket socket;
      try {
        socket =
            await WebSocket.connect(
              uri.replace(scheme: 'wss').toString(),
              customClient: http,
            ).timeout(
              const Duration(seconds: 8),
              onTimeout: () {
                throw TimeoutException('NLS');
              },
            );
      } finally {
        http.close(force: true);
      }
      if (generation != _generation) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 15);
      final task = _id();
      _stopFrame = jsonEncode({
        'header': {
          'appkey': cfg['appKey'],
          'namespace': 'SpeechTranscriber',
          'name': 'StopTranscription',
          'task_id': task,
          'message_id': _id(),
        },
        'payload': {},
      });
      int? lastSentence;
      socket.listen(
        (frame) async {
          if (generation != _generation || frame is! String) return;
          try {
            final data = jsonDecode(frame);
            final name = data['header']['name'];
            final message = data['payload']?['result']?.toString() ?? '';
            switch (name) {
              case 'TranscriptionStarted':
                _watchdog?.cancel();
                await ready();
              case 'TranscriptionResultChanged':
                partial(message);
              case 'SentenceEnd':
                beginMs =
                    (data['payload']?['begin_time'] as num?)?.toInt() ?? -1;
                endMs = (data['payload']?['time'] as num?)?.toInt() ?? -1;
                final index = data['payload']?['index'];
                if (index is int) {
                  if (lastSentence != null && index <= lastSentence!) return;
                  lastSentence = index;
                }
                final confidence = data['payload']?['confidence'];
                sentenceConfidence =
                    confidence is num && confidence >= 0 && confidence <= 1
                    ? confidence.toDouble()
                    : -1;
                if (message.trim().isEmpty) {
                  partial('');
                } else {
                  sentence(message);
                }
              case 'TaskFailed':
                _credentials = null;
                failed('NLS 服务错误 ${data["header"]["status"]}');
              case 'TranscriptionCompleted':
                if (_drain != null) {
                  _drain!.complete(true);
                  stop();
                } else {
                  failed('NLS 会话已结束');
                }
            }
          } catch (_) {
            failed('NLS 事件处理失败');
          }
        },
        onError: (_) => failed('NLS 网络异常'),
        onDone: () => failed('NLS 连接已断开'),
        cancelOnError: true,
      );
      _watchdog = Timer(const Duration(seconds: 8), () => failed('NLS 启动超时'));
      socket.add(
        jsonEncode({
          'header': {
            'appkey': cfg['appKey'],
            'namespace': 'SpeechTranscriber',
            'name': 'StartTranscription',
            'task_id': task,
            'message_id': _id(),
          },
          'payload': {
            'format': 'pcm',
            'sample_rate': 16000,
            'enable_intermediate_result': true,
            'enable_punctuation_prediction': true,
            'enable_inverse_text_normalization': true,
            'max_sentence_silence': 650,
          },
        }),
      );
    } catch (_) {
      failed('NLS 连接失败，请检查 Bridge 和网络');
    }
  }

  // A SentenceEnd is not a stream boundary: one press can span several
  // sentences. Only TranscriptionCompleted acknowledges all submitted audio.
  Future<bool> finish() async {
    final socket = _socket;
    final frame = _stopFrame;
    if (socket == null || frame == null || draining) return false;
    final done = _drain = Completer<bool>();
    try {
      socket.add(frame);
      return await done.future.timeout(
        const Duration(milliseconds: 1400),
        onTimeout: () => false,
      );
    } catch (_) {
      return false;
    } finally {
      if (identical(_socket, socket)) stop();
    }
  }

  bool audio(Uint8List bytes) {
    if (draining || _socket == null) return false;
    try {
      _socket!.add(bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  void stop() {
    final done = _drain;
    _drain = null;
    _stopFrame = null;
    if (done != null && !done.isCompleted) done.complete(false);
    _generation++;
    _watchdog?.cancel();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      unawaited(socket.close().then<void>((_) {}, onError: (_) {}));
    }
  }
}
