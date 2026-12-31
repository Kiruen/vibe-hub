import 'dart:async';
import 'dart:io';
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
import 'recordings.dart';
import 'scope.dart';

/// The voice session belongs to the client, independently of its screen.
class JarvisSession extends ChangeNotifier {
  static const voice = MethodChannel('vibe/jarvis');
  static final _sessions = Expando<JarvisSession>();
  static JarvisSession of(CodexClient client) =>
      _sessions[client] ??= JarvisSession(client);

  JarvisSession(CodexClient client,{NlsStream? stream})
    : d = Dispatcher(client),
      nls = stream ?? NlsStream(client),
      journal = JarvisJournal(client) {
    voice.setMethodCallHandler(event);
    if (const bool.fromEnvironment('JARVIS_PRIVATE_CLIPS')) {
      unawaited(_auditClips());
    }
  }

  Future<void> _auditClips() async {
    try {
      final path = await voice.invokeMethod<String>('clipDirectory');
      if (path == null || path.isEmpty) return;
      final lines = await VoiceClips(Directory(path)).diagnostics();
      for (final line in lines) {
        debugPrint('JARVIS_AUDIO $line');
      }
    } catch (_) {
      debugPrint('JARVIS_AUDIO scan-failed');
    }
  }

  Dispatcher d;
  final NlsStream nls;
  final JarvisJournal journal;
  VoiceClips? clips;
  bool _fallback = false, _usingNls = false;
  Completer<bool>? _opening;
  final _earlyFrames = <Uint8List>[];
  int _earlyBytes = 0;
  bool _pressFailed = false;
  int _pressBytes = 0, _pressPeak = 0;
  final _pressClock = Stopwatch();
  int? _firstFrameMs, _firstSignalMs, _routeMs;
  void _endOpening(bool ok) {
    final pending = _opening;
    _opening = null;
    _earlyFrames.clear();
    _earlyBytes = 0;
    pending?.complete(ok);
  }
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
  Timer? _progressTimer;
  Stopwatch? _responseClock;
  int? firstSpeechMs;
  final _levelClock = Stopwatch()..start();
  int _lastLevelMs = -100;
  DateTime? _speechEndedAt;
  Future<void>? _configuring;
  bool _queuedVoice = false;
  Completer<void>? _recognitionSettled;
  final _utterance = Utterance();
  String _inFlightText = '';
  bool _inFlightVoice = false;
  bool _executingConfirmation = false;
  String? _queuedAsk;
  int _requestSerial = 0;
  String microphone = '麦克风待命';
  int _errors = 0, _epoch = 0;
  int finalCount = 0, acceptedCount = 0;
  bool _announced = false;
  bool _starting = false, screenOpen = false;
  bool _pttMode = false, _pttWasActive = false, _pttStopAfterReply = false;
  bool _pttFinalizing = false, _pttDispatching = false;
  int _pttSeq = 0;
  Completer<void>? _pttTailCompleter;
  String _pttBuffer = '';
  bool get pushToTalkActive => _pttMode || _pttFinalizing;
  Future<void>? _initializing;
  Future<void>? _loadingGatewaySettings;
  VoidCallback? openScreen;

  bool _disposed = false;
  Future<void> _logWrites = Future.value();
  bool _logWriteQueued = false;

  @override
  void dispose() {
    _endOpening(false);
    _disposed = true;
    _epoch++;
    _progressTimer?.cancel();
    _timer?.cancel();
    _utteranceTimer?.cancel();
    nls.stop();
    journal.dispose();
    voice.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> init() => _initializing ??= _load();
  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    try {
      final path = await voice.invokeMethod<String>('clipDirectory');
      if (path != null && path.isNotEmpty) {
        const privateClips = bool.fromEnvironment('JARVIS_PRIVATE_CLIPS');
        if(privateClips && !p.containsKey('j.keepClips')) await p.setBool('j.keepClips',true);
        clips = VoiceClips(Directory(path))..setEnabled(p.getBool('j.keepClips') ?? false);
      }
    } catch (_) { /* Non-Android or older host without private storage. */ }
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
    await loadGatewaySettings();
    try {
      engines = await voice.invokeMapMethod('engines') ?? {};
      overlayAllowed = await voice.invokeMethod('overlayAllowed') == true;
    } catch (_) {}
    ready = true;
    status = '已暂停';
    changed();
  }

  Future<void> loadGatewaySettings() =>
      _loadingGatewaySettings ??= _loadGatewaySettings();

  Future<void> _loadGatewaySettings() async {
    final p = await SharedPreferences.getInstance();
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
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    for (final e in {
      'asr': asr,
      'tts': tts,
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
    await p.setInt('j.length', d.length);
    await p.setInt('j.count', d.count);
    await saveRange();
    changed();
  }

  Future<void> saveGatewaySettings() async {
    final p = await SharedPreferences.getInstance();
    for (final entry in {
      'base': d.ai.base,
      'model': d.ai.model,
      'embedding': d.ai.embedding,
      'provider': d.ai.provider,
      'embeddingBase': d.ai.embeddingBase,
    }.entries) {
      await p.setString('j.${entry.key}', entry.value);
    }
    await p.setDouble('j.temperature', d.ai.temperature);
    await p.setDouble('j.topP', d.ai.topP);
    await p.setInt('j.outputTokens', d.ai.outputTokens);
    await p.setInt('j.contextWindow', d.ai.contextWindow);
    await p.setInt('j.timeoutSeconds', d.ai.timeoutSeconds);
    await p.setBool('j.rememberKey', d.ai.rememberKey);
    try {
      final ok = await voice.invokeMethod<bool>(
        'saveModelKey',
        d.ai.rememberKey ? d.ai.key : '',
      );
      if (ok == false) {
        feedback = '密钥加密保存失败';
      }
    } catch (_) {
      feedback = '密钥加密保存失败';
    }
    changed();
  }

  Future<void> saveRange() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('j.scopeMinutes', d.range.minutes);
    await p.setStringList('j.scopeHosts', d.range.hosts.toList());
    await p.setStringList('j.scopeKinds', d.range.kinds.toList());
  }

  void changed({bool publish = true}) {
    if (_disposed) return;
    notifyListeners();
    if (publish && active) {
      final fb = feedback.isEmpty ? microphone : '$microphone · $feedback';
      unawaited(
        voice
            .invokeMethod('display', {
              'status': status,
              'heard': partial.isNotEmpty ? partial : heard,
              'feedback': fb,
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

  Future<void> configureGateway() => _configuring ??= _configureGateway()
      .whenComplete(() => _configuring = null);

  Future<void> _configureGateway() async {
    if (d.ai.provider != 'auto' || (d.ai.enabled && d.ai.proxy != null)) return;
    for (final h in d.c.hostList.where((h) => h.online).toList()) {
      try {
        final config = await d.c.request(
          h.id,
          'jarvis.config',
          {},
          timeout: const Duration(seconds: 3),
        );
        if (d.ai.provider != 'auto') return;
        if (config['base'] is! String || config['model'] is! String) continue;
        // Auto mode follows the live Bridge, including model/endpoint changes.
        d.ai.base = config['base'];
        d.ai.model = config['model'];
        d.ai.embedding = config['embedding'] ?? '';
        d.ai.proxyBase = d.ai.base;
        d.ai.proxy = (path, body) => d.c.request(h.id, 'jarvis.infer', {
          'path': path,
          'body': body,
        }, timeout: const Duration(seconds: 32));
        changed();
        return;
      } catch (_) {}
    }
  }

  Future<void> native(String method, [Map? args]) async {
    final epoch = _epoch;
    try {
      await voice.invokeMethod(method, args);
    } catch (_) {
      if (epoch == _epoch && method != 'stop') stop('语音服务不可用');
    }
  }

  void stop([String message = '已暂停']) {
    _endOpening(false);
    clips?.reset();
    ++_epoch;
    ++_pttSeq;
    _pttMode = false;
    _pttFinalizing = false;
    _pttDispatching = false;
    _pttStopAfterReply = false;
    _pttBuffer = '';
    final tail = _pttTailCompleter;
    _pttTailCompleter = null;
    if (tail != null && !tail.isCompleted) tail.complete();
    attention.lastReply = null;
    attention.wakeAt = null;
    _timer?.cancel();
    _utteranceTimer?.cancel();
    _utterance.clear();
    _speechEndedAt = null;
    _settled();
    _queuedAsk = null;
    _inFlightText = '';
    _requestSerial++;
    _progressTimer?.cancel();
    _responseClock = null;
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
    if (!active || speaking || _pttDispatching) return;
    _timer = Timer(Duration(milliseconds: delay), () {
      if (!active || speaking || _pttDispatching) return;
      if (_opening != null) return;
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
        final epoch = _epoch;
        _usingNls = true;
        clips?.reset();
        final opening = _opening = Completer<bool>();
        // Capture from the first authorized frame while token/TLS/ASR start.
        // Never wait for the network before starting AudioRecord.
        final microphone = voice.invokeMethod<bool>('pcmStart').then((ok) {
          if (ok != true && _opening == opening) nlsFailed('麦克风服务未启动');
          return ok == true;
        }, onError: (Object _) {
          if (_opening == opening) nlsFailed('NLS 麦克风启动失败');
          return false;
        });
        status = '连接阿里云 NLS';
        changed();
        unawaited(
          nls.start(
            ready: () async {
              if (!await microphone || _opening != opening || !active || epoch != _epoch) return;
              for (final frame in _earlyFrames) {
                if (!nls.audio(frame)) {
                  nlsFailed('NLS 首段发送失败');
                  return;
                }
              }
              _endOpening(true);
              status = 'NLS 聆听中';
              _nlsFailures = 0;
              feedback = '实时转写已连接';
              changed();
            },
            partial: (value) {
              if (_usingNls && active) _partial(value, streaming: true);
            },
            sentence: (value) {
              if (_usingNls && active) {
                final addressed = attention.wake.hasMatch(value.trim());
                if (!_pttMode && !_echo(value, DateTime.now()) && (addressed ||
                    !_utterance.isEmpty && attention.wake.hasMatch(_utterance.text) ||
                    attention.canInterrupt(value,nls.sentenceConfidence,DateTime.now(),pending:d.pending))) {
                  clips?.keep(nls.beginMs,nls.endMs,value,nls.sentenceConfidence);
                }
                unawaited(
                  recognized(value, nls.sentenceConfidence, streaming: true),
                );
              }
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
    _endOpening(false);
    journal.record('recognized', reason: 'nls-failure:$message');
    if (_pttMode) {
      // Never change engines halfway through a press: the native recognizer
      // cannot replay the missing prefix and may submit a different command.
      _pressFailed = true;
      _usingNls=false;
      nls.stop();
      unawaited(native('pcmStop'));
      feedback = '语音连接断了，这句不会执行。';
      changed();
      return;
    }
    _usingNls = false;
    partial = '';
    level = 0;
    if (_utterance.isEmpty) _settled();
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

  void _settled() {
    _recognitionSettled?.complete();
    _recognitionSettled = null;
  }

  bool _echo(String text, DateTime now) {
    if (!speaking &&
        (_speechEndedAt == null ||
            now.difference(_speechEndedAt!).inMilliseconds > 1200)) {
      return false;
    }
    // ASR may use another configured wake alias when it hears our own prompt.
    if (d.pending &&
        reply.contains('确认执行') &&
        RegExp(
          r'^确认执行[。！？!?]*$',
        ).hasMatch(text.trim().replaceFirst(attention.wake, ''))) {
      return true;
    }
    return Utterance.echoes(text, reply);
  }

  void _partial(String value, {bool streaming = false}) {
    if (_pttDispatching || value == partial) return;
    final now = DateTime.now();
    if (value.isNotEmpty && _echo(value, now)) return;
    if (speaking) {
      if (!attention.canInterrupt(value, -1, now, pending: d.pending)) return;
      unawaited(interruptSpeech());
    }
    partial = value;
    if (_pttMode) {
      final combined = _combinePttText(_pttBuffer, value);
      if (combined.isNotEmpty) heard = combined;
      status = value.isEmpty
          ? (_pttBuffer.isNotEmpty ? '已听清 · 松开发送' : '长按说话中')
          : '转写中 · 松开发送';
      changed();
      return;
    }
    if (!_utterance.isEmpty) {
      _scheduleUtterance(streaming: streaming);
    } else if (value.isEmpty) {
      _settled();
    }
    status = value.isEmpty
        ? '聆听中'
        : streaming
        ? 'NLS 识别中'
        : '识别中';
    changed();
  }

  String _combinePttText(String buffer, String partialText) {
    final b = buffer.trim();
    final p = partialText.trim();
    if (b.isEmpty) return p;
    if (p.isEmpty) return b;
    if (b.endsWith(p)) return b;
    return '$b $p';
  }

  /// Starts a push-to-talk capture from the floating ball (reuses full Jarvis session).
  Future<void> startPushToTalk() async {
    if (_pttFinalizing && _usingNls) {
      _endOpening(false);
      nls.stop();
      _usingNls=false;
      unawaited(native('pcmStop'));
      listen(0);
    }
    final mySeq = ++_pttSeq;
    final tail = _pttTailCompleter;
    _pttTailCompleter = null;
    if (tail != null && !tail.isCompleted) tail.complete();
    _pttFinalizing = false;
    _pttMode = true;
    _pressFailed = false;
    _pressBytes = _pressPeak = 0;
    _pressClock..reset()..start();
    _firstFrameMs = _firstSignalMs = _routeMs = null;
    clips?.beginPress();
    final resumeCapture = _pttDispatching;
    _pttWasActive = active && !_pttStopAfterReply;
    _pttStopAfterReply = false;
    _pttDispatching = false;
    _pttBuffer = '';
    partial = '';
    heard = '';
    status = '准备收音…';
    feedback = '松开发送，上滑取消';
    changed();
    await init();
    if (!_pttMode || _pttSeq != mySeq) return;
    if (speaking) await interruptSpeech();
    if (!_pttMode || _pttSeq != mySeq) return;
    if (!active) {
      await start();
    } else if (resumeCapture) {
      listen(0);
    }
    if (!_pttMode || _pttSeq != mySeq) return;
    if (!active) {
      _pttMode = false;
      status = '麦克风未就绪';
      feedback = '请检查麦克风权限后重试';
      changed();
      return;
    }
    status = '长按说话中';
    feedback = '松开发送，上滑取消';
    changed();
  }

  /// Releases push-to-talk and submits captured speech directly to Jarvis.
  /// Waits briefly for trailing final ASR output so the end of the sentence is not lost.
  Future<void> finishPushToTalk() async {
    if (!_pttMode || _pttFinalizing) return;
    // A late permission/start callback must not turn a released press into
    // continuous listening. There is no authorized audio to flush yet.
    if (!active) {
      journal.record('recognized', reason:'ptt-before-ready',
          elapsedMs:_pressClock.elapsedMilliseconds);
      stop('麦克风还没就绪，请再说一次。');
      return;
    }
    final mySeq = ++_pttSeq;
    _pttFinalizing = true;
    final stopAfter = !_pttWasActive;

    final streaming = active && (_usingNls || _pressFailed);
    var completed = !_pressFailed;
    final clock = Stopwatch()..start();
    if (streaming && !_pressFailed) {
      status = '收尾转写中…';
      changed();
      // AudioRecord delivers 100 ms frames. Let the in-flight frame reach
      // the socket before requesting a final, even if an earlier sentence ended.
      await Future<void>.delayed(const Duration(milliseconds:160));
      if (!_pttMode || _pttSeq != mySeq) return;
      // A short press can end before the handshake. Stop collecting at
      // release, flush only this press, and never send an unconfirmed draft.
      final pending = _opening;
      unawaited(native('pcmStop'));
      final ready = pending == null || await pending.future.timeout(
        const Duration(milliseconds: 1200), onTimeout: () => false);
      if (!_pttMode || _pttSeq != mySeq) return;
      completed = ready && !_pressFailed && await nls.finish();
      if (!_pttMode || _pttSeq != mySeq) return;
      if (!ready) {
        _endOpening(false);
        nls.stop();
      }
      _usingNls=false;
    } else if (!streaming && active && (_pttBuffer.trim().isEmpty || partial.trim().isNotEmpty)) {
      status = '收尾转写中…';
      feedback = '正在确认最后一句';
      changed();
      final wait = Completer<void>();
      _pttTailCompleter = wait;
      await wait.future.timeout(
        const Duration(milliseconds: 650),
        onTimeout: () {},
      );
      if (identical(_pttTailCompleter, wait)) _pttTailCompleter = null;
    }

    if (!_pttMode || _pttSeq != mySeq) return;

    final silent = streaming && _pressPeak == 0;
    final captured = streaming ? (completed && !silent ? _pttBuffer.trim() : '') : _combinePttText(_pttBuffer, partial);
    if (streaming) clips?.keepPress(captured);
    if (streaming) {
      journal.record('recognized', reason: 'pcm:${_pressBytes ~/ 32}ms:peak=$_pressPeak'
          ':frame=${_firstFrameMs??-1}:signal=${_firstSignalMs??-1}:route=${_routeMs??-1}',
          elapsedMs:_pressClock.elapsedMilliseconds);
    }
    journal.record('recognized', request:captured,
        reason: !streaming ? 'ptt-native' : !completed ? 'ptt-unconfirmed' :
            _pressBytes==0 ? 'ptt-no-frames' : silent ? 'ptt-silent' :
            captured.isEmpty ? 'ptt-empty' : 'ptt-final',
      elapsedMs:clock.elapsedMilliseconds);
    _pttMode = false;
    _pttFinalizing = false;
    _pttBuffer = '';
    partial = '';
    _utteranceTimer?.cancel();
    _utterance.clear();

    if (captured.isEmpty) {
      final message = !completed ? '连接断了，这句没执行。'
          : silent ? '麦克风没收到声音，请再说一次。'
          : '没听清，请再说一次。';
      if (active && tts != 'mute') {
        _pttStopAfterReply = stopAfter;
        speaking = true;
        reply = feedback = message;
        status = '播报中';
        changed();
        await _speak(message, ++_requestSerial, false);
        return;
      }
      if (stopAfter) {
        stop(message);
      } else {
        status = '聆听中';
        feedback = message;
        if (streaming) listen(0);
        changed();
      }
      return;
    }
    final cleaned = captured.replaceFirst(attention.wake, '').trim();
    final query = cleaned.isNotEmpty ? cleaned : captured;
    _pttStopAfterReply = stopAfter;
    _pttDispatching = true;
    _timer?.cancel();
    _usingNls = false;
    nls.stop();
    heard = query;
    status = 'Jarvis 思考中';
    feedback = '已发送语音';
    changed();
    await native('quiet');
    if (_pttSeq != mySeq || !_pttDispatching) return;
    // Releasing the button explicitly submits the utterance as one request.
    await ask(query, voiceInput: true);
  }

  /// Cancels an active push-to-talk capture without sending anything to Jarvis.
  void cancelPushToTalk() {
    if (_pttDispatching) {
      ++_pttSeq;
      ++_requestSerial;
      _pttDispatching = false;
      _pttStopAfterReply = false;
      busy = false;
      status = active ? '聆听中' : '已取消语音';
      feedback = '已取消语音';
      changed();
      return;
    }
    if (!_pttMode && !_pttFinalizing) return;
    final restart = _pttFinalizing && _usingNls;
    if(restart) {
      _endOpening(false);
      nls.stop();
      _usingNls=false;
      unawaited(native('pcmStop'));
    }
    ++_pttSeq;
    final c = _pttTailCompleter;
    _pttTailCompleter = null;
    if (c != null && !c.isCompleted) c.complete();
    final stopNow = !_pttWasActive;
    _pttMode = false;
    _pttFinalizing = false;
    _pttBuffer = '';
    partial = '';
    _utteranceTimer?.cancel();
    _utterance.clear();
    if (stopNow) {
      stop('已取消语音');
    } else {
      status = '聆听中';
      feedback = '已取消语音';
      if(restart) listen(0);
      changed();
    }
  }

  Future<void> recognized(
    String s,
    double confidence, {
    bool streaming = false,
  }) async {
    if (_pttDispatching) return;
    finalCount++;
    partial = '';
    if (_pttMode) {
      final t = s.trim();
      if (t.isNotEmpty) {
        _pttBuffer = Utterance.joinTail(_pttBuffer,t) ?? (_pttBuffer.isEmpty ? t : '$_pttBuffer $t');
        heard = _pttBuffer;
        status = _pttFinalizing ? '收尾转写中…' : '已听清 · 松开发送';
        changed();
      }
      if (_pttFinalizing) {
        final c = _pttTailCompleter;
        _pttTailCompleter = null;
        if (c != null && !c.isCompleted) c.complete();
        return;
      }
      if (!streaming && active) listen(100);
      return;
    }
    final now = DateTime.now();
    final reason = _echo(s, now)
        ? 'echo'
        : attention.guardIncomplete && Utterance.noise(s) && Utterance.joinTail(_utterance.text,s)==null
        ? 'noise'
        : attention.filter && confidence >= 0 && confidence < attention.min
        ? '识别置信度不足'
        : speaking &&
              !attention.canInterrupt(s, confidence, now, pending: d.pending)
        ? 'unaddressed'
        : null;
    if (reason != null) {
      journal.record('recognized', reason: reason, confidence: confidence);
      if (_utterance.isEmpty) {
        _settled();
      } else {
        _scheduleUtterance(streaming: streaming);
      }
      if (!speaking && !busy) {
        status = streaming ? 'NLS 聆听中' : '聆听中';
        if (reason == '识别置信度不足') feedback = reason;
      }
      if (!streaming) listen();
      changed();
      return;
    }
    if (speaking) unawaited(interruptSpeech());
    heard = s;
    final content = s.trim().replaceFirst(attention.wake, '');
    // Control commands replace earlier buffered fragments, never append to them.
    if (Utterance.cancels(content) ||
        RegExp(r'^(确认执行|停止待命|退出贾维斯|停止监听)[。！？!?]*$').hasMatch(content)) {
      _utteranceTimer?.cancel();
      _utterance.clear();
      await _consume(s, confidence, streaming: streaming);
      return;
    }
    if (streaming ||
        (attention.guardIncomplete &&
            (!_utterance.isEmpty || Utterance.isIncomplete(s)))) {
      _utterance.add(s, confidence: confidence);
      _scheduleUtterance(streaming: streaming);
      if (!streaming) listen(180);
      changed();
      return;
    }
    await _consume(s, confidence);
  }

  void _scheduleUtterance({required bool streaming}) {
    _utteranceTimer?.cancel();
    _utteranceTimer = Timer(
      Duration(
        milliseconds: partial.isNotEmpty
            ? 2800
            : attention.guardIncomplete && _utterance.incomplete
            ? 3500
            : 500,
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
            _settled();
            changed();
          });
          changed();
          return;
        }
        final confidence = _utterance.confidence;
        unawaited(
          _consume(_utterance.take(), confidence, streaming: streaming),
        );
      },
    );
  }

  Future<void> interruptSpeech() async {
    if (!speaking) return;
    speaking = false;
    _speechEndedAt = DateTime.now();
    final stopped = native('stopSpeech');
    status = '聆听中';
    attention.lastReply = DateTime.now();
    if (!_usingNls) listen(0);
    changed();
    await stopped;
  }

  Future<void> _consume(
    String s,
    double confidence, {
    bool streaming = false,
  }) async {
    _settled();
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
      if (!streaming) {
        listen();
      } else {
        status = 'NLS 聆听中';
      }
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
    if (_pttDispatching &&
        const {
          'ready',
          'speech',
          'partial',
          'heard',
          'rms',
        }.contains(call.method)) {
      return;
    }
    switch (call.method) {
      case 'microphone':
        if (_pttMode) _routeMs ??= _pressClock.elapsedMilliseconds;
        microphone = call.arguments.toString();
        changed();
      case 'pcm':
        if (_usingNls) {
          final bytes = call.arguments as Uint8List;
          if (_opening != null) {
            if (_earlyBytes + bytes.length > 32000 * 8) {
              nlsFailed('NLS 连接超时');
              return;
            }
            _earlyFrames.add(bytes);
            _earlyBytes += bytes.length;
          } else if (!nls.audio(bytes)) {
            nlsFailed('NLS 发送失败');
            return;
          }
          clips?.feed(bytes);
          final redraw = _meterDue();
          if (!redraw && !_pttMode) return;
          final samples = ByteData.sublistView(bytes);
          var peak = 0;
          for (var i = 0; i + 1 < samples.lengthInBytes; i += 2) {
            final amp = samples.getInt16(i, Endian.little).abs();
            if (amp > peak) peak = amp;
          }
          if (_pttMode) {
            _firstFrameMs ??= _pressClock.elapsedMilliseconds;
            if (peak > 0) _firstSignalMs ??= _pressClock.elapsedMilliseconds;
            _pressBytes += bytes.length;
            if (peak > _pressPeak) _pressPeak = peak;
          }
          if (redraw) _meter((peak / 8000).clamp(0, 1).toDouble());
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
        if (_meterDue()) {
          _meter(((call.arguments as num).toDouble() + 2).clamp(0, 12) / 12);
        }
      case 'partial':
        _partial(call.arguments as String);
      case 'speechStarted':
        if (!speaking || call.arguments != _requestSerial || firstSpeechMs != null) return;
        firstSpeechMs = _responseClock?.elapsedMilliseconds;
        journal.record('speech-start', reason: busy ? 'progress' : 'answer', elapsedMs: firstSpeechMs);
      case 'spoken':
        if (!speaking) return;
        speaking = false;
        _speechEndedAt = DateTime.now();
        if (call.arguments != true) feedback = '播报失败，请切换 TTS 引擎';
        if (busy) {
          status = '调度中';
          if (!_usingNls) listen();
          changed();
          return;
        }
        if (_pttStopAfterReply) {
          _pttStopAfterReply = false;
          stop(call.arguments == true ? '已完成' : '已回复');
          return;
        }
        attention.lastReply = DateTime.now();
        listen();
        changed();
      case 'heard':
        final s = call.arguments['text'] as String;
        final error = call.arguments['error'] as int;
        partial = '';
        level = 0;
        if (s.trim().isEmpty) {
          if (_utterance.isEmpty) _settled();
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

  bool _meterDue() {
    final now = _levelClock.elapsedMilliseconds;
    if (now - _lastLevelMs < 100) return false;
    _lastLevelMs = now;
    return true;
  }

  void _meter(double next) {
    if ((level - next).abs() < .02 && (next != 0 || level == 0)) return;
    level = next;
    changed(publish: false);
  }

  Future<void> ask(String s, {bool voiceInput = false}) async {
    s = s.trim();
    if (!ready || s.isEmpty) return;
    if (['停止待命', '退出贾维斯', '停止监听'].contains(s)) {
      stop();
      return;
    }
    final confirming = s.replaceFirst(RegExp(r'[。！!?？]+$'), '') == '确认执行';
    if (busy && confirming) return;
    if (speaking) unawaited(interruptSpeech());
    if (!voiceInput) {
      _utteranceTimer?.cancel();
      _utterance.clear();
      _settled();
    }
    attention.lastReply = DateTime.now();
    if (_executingConfirmation) {
      _queuedAsk = Utterance.mergeRequest(_queuedAsk ?? '', s);
      _queuedVoice = voiceInput;
      feedback = '收到新指令';
      changed();
      return;
    }
    if (busy && voiceInput && _inFlightVoice) {
      final combined = Utterance.mergeRequest(_inFlightText, s);
      if (combined == _inFlightText) return;
      journal.record('superseded', request: _inFlightText, reason: 'merged');
      s = combined;
      feedback = Utterance.cancels(s) ? '正在取消' : '已合并补充，重新调度';
    } else {
      _announced = false;
    }
    final serial = ++_requestSerial;
    final epoch = _epoch;
    _inFlightText = s;
    _inFlightVoice = voiceInput;
    _executingConfirmation = confirming && d.pending;
    _timer?.cancel();
    final duplex = active && _usingNls && nls.connected;
    busy = true;
    speaking = false;
    status = '调度中';
    level = 0;
    partial = '';
    changed();
    if (active && !duplex && voiceInput && !_pttDispatching) listen(180);
    final stopwatch = Stopwatch()..start();
    _responseClock = stopwatch;
    firstSpeechMs = null;
    _progressTimer?.cancel();
    if (active && tts != 'mute' && voiceInput && !_announced && Utterance.shouldAnnounce(s)) {
      _progressTimer = Timer(const Duration(milliseconds: 300), () {
        if (epoch != _epoch || serial != _requestSerial || !busy || !active ||
            tts == 'mute' || partial.isNotEmpty || !_utterance.isEmpty) return;
        _announced = true;
        reply = confirming ? '我在等主机回复。'
            : RegExp('用量|配额|额度').hasMatch(s) ? '我查一下额度。'
            : RegExp('变更|文件').hasMatch(s) ? '我查一下改了哪些文件。'
            : RegExp('队列|排队').hasMatch(s) ? '我看看还有几条在等。'
            : RegExp('任务|主机|机器|项目').hasMatch(s) ? '我看看哪些还在跑。'
            : '我查一下最新消息。';
        speaking = true;
        changed();
        unawaited(_speak(reply, serial, duplex));
      });
    }
    journal.record('request', request: s);
    String result;
    if (!confirming &&
        !Utterance.cancels(s) &&
        d.ai.provider == 'auto' &&
        (!d.ai.enabled || d.ai.proxy == null)) {
      // Discovery also runs at wake-up. Never block a local command on an
      // offline model host; a late config is used by the next turn.
      unawaited(configureGateway());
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
    if (voiceInput &&
        !_executingConfirmation &&
        epoch == _epoch &&
        serial == _requestSerial &&
        (partial.isNotEmpty || !_utterance.isEmpty)) {
      final recognition = _recognitionSettled ??= Completer<void>();
      await recognition.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () {},
      );
      if (_recognitionSettled == recognition) _recognitionSettled = null;
    }
    if (epoch != _epoch || serial != _requestSerial) return;
    _progressTimer?.cancel();
    _executingConfirmation = false;
    _inFlightText = '';
    busy = false;
    if (result.isEmpty && _queuedAsk == null && (_pttDispatching || _announced)) {
      result = work.decision == 'no-supported-target'
          ? '没找到对应的会话，能说个项目名吗？'
          : '没听明白，你想查什么？';
    }
    journal.record(
      'result',
      request: s,
      response: result,
      reason: work.decision,
      target: result.isEmpty ? '' : work.current?.id ?? '',
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
    if (result.isEmpty && _queuedAsk != null) {
      final next = _queuedAsk!;
      _queuedAsk = null;
      _pttDispatching = false;
      await ask(next, voiceInput: _queuedVoice);
      return;
    }
    _pttDispatching = false;
    if (result.isEmpty) {
      if (_pttStopAfterReply) {
        feedback = '未能处理这条语音';
        stop('未执行');
        return;
      }
      feedback = '已忽略无关或未说完的语音';
      status = active ? '聆听中' : '文字模式';
      if (active && !duplex) listen();
      changed();
      return;
    }
    // Discovery or a settings save can finish while the old request runs.
    if (work.ai.provider != d.ai.provider || work.ai.base != d.ai.base ||
        work.ai.model != d.ai.model ||
        (work.ai.provider == 'auto' && work.ai.proxy == null && d.ai.proxy != null)) {
      work.ai = d.ai;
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
      await ask(next, voiceInput: _queuedVoice);
      return;
    }
    speaking = active && tts != 'mute';
    if (_pttStopAfterReply && !speaking) {
      feedback = '已收到回复';
      stop('已完成');
      return;
    }
    status = speaking
        ? '播报中'
        : active
        ? '聆听中'
        : '文字模式';
    changed();
    if (speaking) {
      await _speak(result, serial, duplex);
    } else if (active) {
      attention.lastReply = DateTime.now();
      listen();
    }
  }

  Future<void> _speak(String text, int serial, bool duplex) =>
      native('speak', {
        'text': text,
        'requestId': serial,
        'rate': rate,
        'tts': tts,
        'duplex': duplex && _usingNls && nls.connected,
      });

  Future<void> _persistRecentLog() {
    if (_logWriteQueued) return _logWrites;
    _logWriteQueued = true;
    _logWrites = _logWrites.catchError((_) {}).then((_) async {
      _logWriteQueued = false;
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(
          'j.recentLog',
          jsonEncode(log.map((row) => [row.$1, row.$2]).toList()),
        );
      } catch (_) {}
    });
    return _logWrites;
  }
}
