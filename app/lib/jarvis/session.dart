import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/codex_client.dart';
import 'attention.dart';
import 'dispatcher.dart';
import 'nls.dart';
import 'utterance.dart';
import 'journal.dart';
import 'scope.dart';

/// The voice session belongs to the client, independently of its screen.
class JarvisSession extends ChangeNotifier {
  static const voice = MethodChannel('vibe/jarvis');
  static final _sessions = Expando<JarvisSession>();
  static JarvisSession of(CodexClient client) =>
      _sessions[client] ??= JarvisSession(client);

  JarvisSession(CodexClient client)
    : d = Dispatcher(client),
      nls = NlsStream(client),
      journal = JarvisJournal(client) {
    voice.setMethodCallHandler(event);
  }

  Dispatcher d;
  final NlsStream nls;
  final JarvisJournal journal;
  bool _fallback = false, _usingNls = false;
  int _nlsFailures = 0;
  final attention = Attention();
  final log = <(String, String)>[];
  bool active = false, busy = false, speaking = false, ready = false;
  bool overlay = true, overlayAllowed = false;
  String status = '准备中', partial = '', asr = '', tts = '';
  String heard = '', feedback = '', reply = '';
  double rate = 1, level = 0;
  Map engines = {};
  Timer? _timer;
  Timer? _utteranceTimer;
  final _utterance = Utterance();
  String _inFlightText = '';
  bool _inFlightVoice = false;
  bool _executingConfirmation = false;
  String? _queuedAsk;
  int _requestSerial = 0;
  String microphone = '麦克风待命';
  int _errors = 0, _epoch = 0;
  int finalCount = 0, acceptedCount = 0;
  bool _starting = false, screenOpen = false;
  Future<void>? _initializing;
  VoidCallback? openScreen;

  Future<void> init() => _initializing ??= _load();
  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    try {
      final saved = jsonDecode(p.getString('j.recentLog') ?? '[]') as List;
      log.addAll(
        saved
            .whereType<List>()
            .where((e) => e.length == 2)
            .take(60)
            .map((e) => (e[0].toString(), e[1].toString())),
      );
    } catch (_) {}
    await journal.init(log);
    asr = p.getString('j.asr') ?? 'auto';
    if (!(p.getBool('j.nlsMigrated') ?? false)) {
      if (asr.isEmpty) asr = 'auto';
      await p.setString('j.asr', asr);
      await p.setBool('j.nlsMigrated', true);
    }
    tts = p.getString('j.tts') ?? '';
    rate = p.getDouble('j.rate') ?? 1;
    overlay = p.getBool('j.overlay') ?? true;
    attention
      ..words = p.getString('j.wake') ?? '贾维斯,Jarvis'
      ..requireWake = p.getBool('j.require') ?? true
      ..confirmWake = p.getBool('j.confirm') ?? true
      ..filter = p.getBool('j.filter') ?? true
      ..guardIncomplete = p.getBool('j.guardIncomplete') ?? true
      ..follow = p.getBool('j.follow') ?? true
      ..seconds = p.getInt('j.seconds') ?? 12
      ..min = p.getDouble('j.min') ?? .65
      ..confirmMin = p.getDouble('j.confirmMin') ?? .85;
    d.count = p.getInt('j.count') ?? 4;
    d.range = DiscussionRange(
      minutes: p.getInt('j.scopeMinutes') ?? 10080,
      hosts: (p.getStringList('j.scopeHosts') ?? []).toSet(),
      kinds: (p.getStringList('j.scopeKinds') ?? []).toSet(),
    );
    final savedLength = p.getInt('j.length');
    d.length = savedLength ?? 80;
    if (!(p.getBool('j.conciseDefaultMigrated') ?? false)) {
      if (savedLength == 140) d.length = 80;
      await p.setInt('j.length', d.length);
      await p.setBool('j.conciseDefaultMigrated', true);
    }
    d.ai.base = p.getString('j.base') ?? '';
    d.ai.model = p.getString('j.model') ?? '';
    d.ai.embedding = p.getString('j.embedding') ?? '';
    d.ai.temperature = p.getDouble('j.temperature') ?? .1;
    d.ai.provider = p.getString('j.provider') ?? 'auto';
    d.ai.embeddingBase = p.getString('j.embeddingBase') ?? '';
    d.ai.outputTokens = p.getInt('j.outputTokens') ?? 256;
    d.ai.contextWindow = p.getInt('j.contextWindow') ?? 16384;
    d.ai.timeoutSeconds = p.getInt('j.timeoutSeconds') ?? 25;
    d.ai.topP = p.getDouble('j.topP') ?? .9;
    d.ai.rememberKey = p.getBool('j.rememberKey') ?? false;
    if (d.ai.rememberKey) {
      try {
        d.ai.key = await voice.invokeMethod<String>('readModelKey') ?? '';
      } catch (_) {}
    }
    try {
      engines = await voice.invokeMapMethod('engines') ?? {};
      overlayAllowed = await voice.invokeMethod('overlayAllowed') == true;
    } catch (_) {}
    ready = true;
    status = '已暂停';
    changed();
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    for (final e in {
      'asr': asr,
      'tts': tts,
      'base': d.ai.base,
      'model': d.ai.model,
      'embedding': d.ai.embedding,
      'provider': d.ai.provider,
      'embeddingBase': d.ai.embeddingBase,
      'wake': attention.words,
    }.entries) {
      await p.setString('j.${e.key}', e.value);
    }
    await p.setBool('j.overlay', overlay);
    await p.setBool('j.require', attention.requireWake);
    await p.setBool('j.confirm', attention.confirmWake);
    await p.setBool('j.filter', attention.filter);
    await p.setBool('j.guardIncomplete', attention.guardIncomplete);
    await p.setBool('j.follow', attention.follow);
    await p.setInt('j.seconds', attention.seconds);
    await p.setDouble('j.min', attention.min);
    await p.setDouble('j.confirmMin', attention.confirmMin);
    await p.setDouble('j.rate', rate);
    await p.setDouble('j.temperature', d.ai.temperature);
    await p.setDouble('j.topP', d.ai.topP);
    await p.setInt('j.outputTokens', d.ai.outputTokens);
    await p.setInt('j.contextWindow', d.ai.contextWindow);
    await p.setInt('j.timeoutSeconds', d.ai.timeoutSeconds);
    await p.setBool('j.rememberKey', d.ai.rememberKey);
    try {
      await voice.invokeMethod(
        'saveModelKey',
        d.ai.rememberKey ? d.ai.key : '',
      );
    } catch (_) {}
    await p.setInt('j.length', d.length);
    await p.setInt('j.count', d.count);
    await saveRange();
    changed();
  }

  Future<void> saveRange() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('j.scopeMinutes', d.range.minutes);
    await p.setStringList('j.scopeHosts', d.range.hosts.toList());
    await p.setStringList('j.scopeKinds', d.range.kinds.toList());
  }

  void changed({bool publish = true}) {
    notifyListeners();
    if (publish && active) {
      unawaited(
        voice
            .invokeMethod('display', {
              'status': status,
              'heard': partial.isNotEmpty ? partial : heard,
              'feedback': '$microphone · $feedback',
              'reply': reply,
              'pending': d.pending && !busy,
              'overlay': overlay,
              'busy': busy,
              'level': level,
            })
            .catchError((_) => null),
      );
    }
  }

  Future<void> requestOverlay() async {
    try {
      await voice.invokeMethod('requestOverlay');
    } catch (_) {}
  }

  Future<void> start() async {
    await init();
    if (active || busy || _starting) return;
    _starting = true;
    unawaited(configureGateway());
    final epoch = ++_epoch;
    try {
      final ok = await voice.invokeMethod('start');
      if (epoch != _epoch) return;
      if (ok != true) {
        stop('未获得麦克风权限');
        return;
      }
      _errors = 0;
      _fallback = false;
      _nlsFailures = 0;
      active = true;
      status = '正在连接识别服务';
      changed();
      listen(0);
    } catch (_) {
      stop('语音服务无法启动，可使用文字');
    } finally {
      _starting = false;
    }
  }

  Future<void> configureGateway() async {
    if (d.ai.provider != 'auto') return;
    if (d.ai.enabled && d.ai.proxy != null) return;
    for (final h in d.c.hostList.where((h) => h.online)) {
      try {
        final config = await d.c.request(
          h.id,
          'jarvis.config',
          {},
          timeout: const Duration(seconds: 3),
        );
        if (config['base'] is! String || config['model'] is! String) continue;
        if (d.ai.base.isEmpty) {
          d.ai.base = config['base'];
          d.ai.model = config['model'];
          d.ai.embedding = config['embedding'] ?? '';
        }
        if (d.ai.base == config['base']) {
          d.ai.proxyBase = d.ai.base;
          d.ai.proxy = (path, body) => d.c.request(h.id, 'jarvis.infer', {
            'path': path,
            'body': body,
          }, timeout: const Duration(seconds: 32));
        }
        changed();
        return;
      } catch (_) {}
    }
  }

  Future<void> native(String method, [Map? args]) async {
    try {
      await voice.invokeMethod(method, args);
    } catch (_) {
      if (method != 'stop') stop('语音服务不可用');
    }
  }

  void stop([String message = '已暂停']) {
    ++_epoch;
    attention.lastReply = null;
    attention.wakeAt = null;
    _timer?.cancel();
    _utteranceTimer?.cancel();
    _utterance.clear();
    _queuedAsk = null;
    _inFlightText = '';
    _requestSerial++;
    busy = false;
    _executingConfirmation = false;
    nls.stop();
    _usingNls = false;
    d.cancel();
    active = false;
    speaking = false;
    partial = '';
    level = 0;
    status = message;
    unawaited(native('stop'));
    changed();
  }

  void listen([int delay = 120]) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delay), () {
      if (!active || speaking) return;
      if (_usingNls && nls.connected) {
        status = 'NLS 聆听中';
        changed();
        return;
      }
      status = '连接麦克风';
      partial = '';
      level = 0;
      changed();
      if ((asr == 'auto' || asr == 'nls') && !_fallback) {
        _usingNls = true;
        status = '连接阿里云 NLS';
        changed();
        unawaited(
          nls.start(
            ready: () async {
              if (!active || !_usingNls) return;
              try {
                if (await voice.invokeMethod('pcmStart') != true) {
                  nlsFailed('麦克风服务未启动');
                  return;
                }
                if (!active || !_usingNls) return;
                status = 'NLS 聆听中';
                _nlsFailures = 0;
                feedback = '实时转写已连接';
                changed();
              } catch (_) {
                nlsFailed('NLS 麦克风启动失败');
              }
            },
            partial: (value) {
              if (_usingNls && active) {
                if (speaking &&
                    !Utterance.echoes(value, reply) &&
                    value.runes.length >= 3) {
                  unawaited(interruptSpeech());
                }
                if (speaking) return;
                // Hold the previous fragment while another sentence is being spoken.
                if (!_utterance.isEmpty) _scheduleUtterance();
                partial = value;
                status = 'NLS 识别中';
                changed();
              }
            },
            sentence: (value) {
              if (_usingNls && active)
                unawaited(recognized(value, -1, streaming: true));
            },
            error: nlsFailed,
          ),
        );
      } else {
        _usingNls = false;
        unawaited(
          native('listen', {'asr': asr == 'auto' || asr == 'nls' ? '' : asr}),
        );
      }
    });
  }

  void nlsFailed(String message) {
    if (!active || !_usingNls) return;
    _usingNls = false;
    nls.stop();
    unawaited(native('pcmStop'));
    if (++_nlsFailures <= 1) {
      feedback = '$message，重试 NLS';
      listen(600);
      changed();
      return;
    }
    feedback = '$message，已切换系统识别';
    _fallback = true;
    listen(350);
    changed();
  }

  Future<void> recognized(
    String s,
    double confidence, {
    bool streaming = false,
  }) async {
    finalCount++;
    if (speaking && Utterance.echoes(s, reply)) {
      journal.record('recognized', request: s, reason: 'echo');
      return;
    }
    if (attention.guardIncomplete && Utterance.noise(s)) {
      journal.record('recognized', request: s, reason: 'noise');
      if (!streaming) listen();
      return;
    }
    if (speaking) await interruptSpeech();
    heard = s;
    partial = '';
    if (streaming ||
        (attention.guardIncomplete &&
            (!_utterance.isEmpty || Utterance.isIncomplete(s)))) {
      _utterance.add(s);
      _scheduleUtterance();
      if (!streaming) listen(180);
      changed();
      return;
    }
    await _consume(s, confidence);
  }

  void _scheduleUtterance() {
    _utteranceTimer?.cancel();
    _utteranceTimer = Timer(
      Duration(
        milliseconds: attention.guardIncomplete && _utterance.incomplete
            ? 3500
            : 850,
      ),
      () {
        if (!active || _utterance.isEmpty) return;
        if (attention.guardIncomplete && _utterance.incomplete) {
          // Wait for the rest of the thought rather than search an incomplete sentence.
          feedback = '等待补充';
          _utteranceTimer = Timer(const Duration(seconds: 12), () {
            journal.record(
              'recognized',
              request: _utterance.take(),
              reason: 'incomplete',
            );
            feedback = '已忽略未完成句子';
            changed();
          });
          changed();
          return;
        }
        unawaited(_consume(_utterance.take(), -1, streaming: true));
      },
    );
  }

  Future<void> interruptSpeech() async {
    if (!speaking) return;
    speaking = false;
    await native('stopSpeech');
    status = '聆听中';
    attention.lastReply = DateTime.now();
    if (!_usingNls) listen(0);
    changed();
  }

  Future<void> _consume(
    String s,
    double confidence, {
    bool streaming = false,
  }) async {
    final q = attention.accept(
      s,
      confidence,
      DateTime.now(),
      pending: d.pending,
      continuing: busy && _inFlightVoice && !_executingConfirmation,
    );
    if (q == null) {
      journal.record(
        'recognized',
        request: s,
        reason: attention.lastReason,
        confidence: confidence,
      );
      feedback = attention.lastReason;
      if (!streaming)
        listen();
      else
        status = 'NLS 聆听中';
      changed();
      return;
    }
    acceptedCount++;
    journal.record(
      'recognized',
      request: s,
      reason: 'accepted',
      confidence: confidence,
    );
    attention.lastReply = DateTime.now();
    feedback = '已识别';
    await ask(q, voiceInput: true);
  }

  Future<void> event(MethodCall call) async {
    if (call.method == 'open') {
      openScreen?.call();
      return;
    }
    if (call.method == 'overlayAllowed') {
      overlayAllowed = call.arguments == true;
      changed();
      return;
    }
    if (!active) return;
    switch (call.method) {
      case 'microphone':
        microphone = call.arguments.toString();
        changed();
      case 'pcm':
        if (_usingNls) {
          final bytes = call.arguments as Uint8List;
          nls.audio(bytes);
          final samples = ByteData.sublistView(bytes);
          var peak = 0;
          for (var i = 0; i + 1 < samples.lengthInBytes; i += 2) {
            final amp = samples.getInt16(i, Endian.little).abs();
            if (amp > peak) peak = amp;
          }
          level = (peak / 8000).clamp(0, 1).toDouble();
          changed();
        }
      case 'pcmError':
        nlsFailed(call.arguments.toString());
      case 'stopped':
        stop();
      case 'confirm':
        if (d.pending && !busy) await ask('确认执行');
      case 'cancel':
        if (!busy) await ask('取消');
      case 'skipSpeech':
        await interruptSpeech();
      case 'ready':
        status = attention.requireWake
            ? '聆听中 · ${attention.names.first}'
            : '自由聆听';
        changed();
      case 'speech':
        status = '检测到说话';
        changed();
      case 'rms':
        level = ((call.arguments as num).toDouble() + 2).clamp(0, 12) / 12;
        changed();
      case 'partial':
        partial = call.arguments as String;
        status = '识别中';
        changed();
      case 'spoken':
        speaking = false;
        if (call.arguments != true) feedback = '播报失败，请切换 TTS 引擎';
        attention.lastReply = DateTime.now();
        listen();
        changed();
      case 'heard':
        final s = call.arguments['text'] as String;
        final error = call.arguments['error'] as int;
        partial = '';
        level = 0;
        if (s.trim().isEmpty) {
          if (![0, 6, 7].contains(error)) {
            _errors++;
            feedback = '识别服务异常 ($error)，正在重连';
            if (_errors >= 5) {
              stop('识别异常 $error，请切换引擎');
              return;
            }
          }
          listen(_errors == 0 ? 180 : 500 * _errors);
          changed();
          return;
        }
        _errors = 0;
        final confidence =
            (call.arguments['confidence'] as num?)?.toDouble() ?? -1;
        await recognized(s, confidence);
    }
  }

  Future<void> ask(String s, {bool voiceInput = false}) async {
    s = s.trim();
    if (!ready || s.isEmpty) return;
    if (['停止待命', '退出贾维斯', '停止监听'].contains(s)) {
      stop();
      return;
    }
    if (speaking) await interruptSpeech();
    attention.lastReply = DateTime.now();
    if (_executingConfirmation) {
      _queuedAsk = Utterance.mergeRequest(_queuedAsk ?? '', s);
      feedback = '收到新指令';
      changed();
      return;
    }
    if (busy && voiceInput && _inFlightVoice) {
      journal.record('superseded', request: _inFlightText, reason: 'merged');
      s = Utterance.mergeRequest(_inFlightText, s);
      feedback = '已合并补充，重新调度';
    }
    // Confirmation cannot be performed by a speculative or superseded turn.
    if (busy && s == '确认执行') return;
    final serial = ++_requestSerial;
    final epoch = _epoch;
    _inFlightText = s;
    _inFlightVoice = voiceInput;
    _executingConfirmation = s == '确认执行' && d.pending;
    _timer?.cancel();
    final duplex = active && _usingNls && nls.connected;
    busy = true;
    speaking = false;
    status = '调度中';
    level = 0;
    partial = '';
    changed();
    if (active && !duplex && voiceInput) listen(180);
    final stopwatch = Stopwatch()..start();
    journal.record('request', request: s);
    String result;
    if (!d.ai.enabled || (d.ai.provider == 'auto' && d.ai.proxy == null)) {
      await configureGateway();
    }
    if (epoch != _epoch || serial != _requestSerial) return;
    final work = d.fork();
    try {
      work.confirmationPrefix = attention.confirmWake
          ? attention.names.first
          : '';
      result = await work.ask(
        s,
        voice: voiceInput && attention.guardIncomplete,
      );
    } on StateError {
      result = '主机或会话不明确，请核对名称。';
    } catch (_) {
      work.cancel();
      result = '未能获取会话，请检查连接。';
    }
    // A new ASR fragment may already be forming when the RPC finishes.
    if (voiceInput && !_executingConfirmation) {
      final wait = Stopwatch()..start();
      while (epoch == _epoch &&
          serial == _requestSerial &&
          (partial.isNotEmpty || !_utterance.isEmpty) &&
          wait.elapsedMilliseconds < 4000) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    if (epoch != _epoch || serial != _requestSerial) return;
    _executingConfirmation = false;
    _inFlightText = '';
    busy = false;
    journal.record(
      'result',
      request: s,
      response: result,
      reason: work.decision,
      target: result.isEmpty ? '' : work.current?.id ?? '',
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
    if (result.isEmpty) {
      feedback = '已忽略无关或未说完的语音';
      status = active ? '聆听中' : '文字模式';
      if (active && !duplex) listen();
      changed();
      return;
    }
    d = work;
    if (work.decision == 'scope-change') unawaited(saveRange());
    log.insert(0, ('我', s));
    reply = result;
    final cache = d.ai.cached;
    log.insert(0, (
      'Jarvis · ${stopwatch.elapsedMilliseconds} ms${d.ai.degraded ? " · 本地回退" : ""}${cache == null ? "" : " · KV $cache"}',
      result,
    ));
    if (log.length > 60) log.removeRange(60, log.length);
    unawaited(_persistRecentLog());
    if (_queuedAsk != null) {
      final next = _queuedAsk!;
      _queuedAsk = null;
      await ask(next);
      return;
    }
    speaking = active && tts != 'mute';
    status = speaking
        ? '播报中'
        : active
        ? '聆听中'
        : '文字模式';
    changed();
    if (speaking) {
      await native('speak', {
        'text': result,
        'rate': rate,
        'tts': tts,
        'duplex': duplex && _usingNls && nls.connected,
      });
    } else if (active) {
      attention.lastReply = DateTime.now();
      listen();
    }
  }

  Future<void> _persistRecentLog() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        'j.recentLog',
        jsonEncode(log.map((row) => [row.$1, row.$2]).toList()),
      );
    } catch (_) {}
  }
}
