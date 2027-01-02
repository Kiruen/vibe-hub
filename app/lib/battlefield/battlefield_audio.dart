import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';

/// Zero-asset procedural Modern Warfare / retro SFX synthesizer with a
/// per-sound preloaded native `SoundPool` player map.
///
/// Android `SoundPool` (`PlayerMode.lowLatency`) unloads/reloads the decoded
/// PCM sample (triggering `AudioTrack` churn & multi-MB LOS GC pauses!) every
/// time `play(DeviceFileSource(...))` switches a voice's source URL. Keeping
/// one persistent `AudioPlayer` per [BattleSfxKind] loaded once with
/// `ReleaseMode.stop` and replaying via `stop()` + `resume()` eliminates all
/// reload allocations and delivers sub-5ms shot playback without stealing
/// audio focus from music/podcasts.
class BattlefieldAudio {
  static const int _sampleRate = 22050;
  static const List<BattleSfxKind> _warmKinds = [
    BattleSfxKind.tap,
    BattleSfxKind.selectUnit,
    BattleSfxKind.orderMove,
    BattleSfxKind.sword,
    BattleSfxKind.magic,
    BattleSfxKind.hammer,
  ];

  static final AudioContext _sfxContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: false,
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.game,
      audioFocus: AndroidAudioFocus.none,
    ),
    iOS: AudioContextIOS(
      category: AVAudioSessionCategory.ambient,
    ),
  );

  final Map<BattleSfxKind, Uint8List> _wavCache = {};
  final Map<BattleSfxKind, String> _filePathCache = {};
  final Map<BattleSfxKind, int> _lastPlayedMs = {};
  final Map<BattleSfxKind, AudioPlayer> _playersByKind = {};
  final Map<BattleSfxKind, Future<AudioPlayer?>> _prepareFutures = {};
  final Set<BattleSfxKind> _playedKinds = {};
  bool _disposed = false;
  bool _preloading = false;

  /// Pre-materialize synthesized WAV files and load hot SoundPool samples once
  /// so combat SFX fire with zero unload/reload churn.
  Future<void> preload() async {
    if (_disposed || _preloading || kIsWeb) return;
    _preloading = true;
    try {
      for (final kind in BattleSfxKind.values) {
        if (_disposed) return;
        await _ensureWavFile(kind);
      }
      for (final kind in _warmKinds) {
        if (_disposed) return;
        await _ensurePlayer(kind);
      }
    } catch (e) {
      debugPrint('BattlefieldAudio preload warning: $e');
    } finally {
      _preloading = false;
    }
  }

  void play(BattleSfxKind kind, BattlefieldSettings settings) {
    if (_disposed || !settings.sfxEnabled || settings.sfxVolume <= 0.01) return;

    final isUi = kind == BattleSfxKind.tap ||
        kind == BattleSfxKind.confirm ||
        kind == BattleSfxKind.switchMode ||
        kind == BattleSfxKind.selectUnit ||
        kind == BattleSfxKind.orderMove;
    final isAlert = kind == BattleSfxKind.alert ||
        kind == BattleSfxKind.victory ||
        kind == BattleSfxKind.error ||
        kind == BattleSfxKind.buildComplete;
    final isBattle = !isUi && !isAlert;

    if (isUi && !settings.sfxUiEnabled) return;
    if (isAlert && !settings.sfxAlertEnabled) return;
    if (isBattle && !settings.sfxBattleEnabled) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final minGap = isUi ? 55 : settings.sfxCooldownMs;
    final last = _lastPlayedMs[kind] ?? 0;
    if (nowMs - last < minGap) return;
    _lastPlayedMs[kind] = nowMs;

    unawaited(_playAsync(kind, settings, isUi));
  }

  Future<void> _playAsync(
    BattleSfxKind kind,
    BattlefieldSettings settings,
    bool isUi,
  ) async {
    try {
      final player = await _ensurePlayer(kind);
      if (player == null || _disposed) return;

      final vol = (settings.sfxVolume * (isUi ? 0.72 : 0.92)).clamp(0.0, 1.0);
      if (kIsWeb) {
        final bytes = _wavCache.putIfAbsent(kind, () => synthesizeWav(kind));
        if (_playedKinds.contains(kind)) {
          try {
            await player.stop();
          } catch (_) {}
        }
        if (_disposed) return;
        _playedKinds.add(kind);
        await player.play(BytesSource(bytes), volume: vol);
        return;
      }

      await player.setVolume(vol);
      if (_disposed) return;
      if (_playedKinds.contains(kind)) {
        try {
          await player.stop();
        } catch (_) {}
      }
      if (_disposed) return;
      _playedKinds.add(kind);
      await player.resume();
    } catch (e) {
      debugPrint('BattlefieldAudio play failed ($kind): $e');
    }
  }

  Future<AudioPlayer?> _ensurePlayer(BattleSfxKind kind) {
    if (_disposed) return Future.value(null);
    final existing = _playersByKind[kind];
    if (existing != null) return Future.value(existing);
    final inflight = _prepareFutures[kind];
    if (inflight != null) return inflight;

    final future = () async {
      AudioPlayer? p;
      try {
        p = AudioPlayer();
        try {
          await p.setAudioContext(_sfxContext);
        } catch (e) {
          debugPrint('BattlefieldAudio setAudioContext warning: $e');
        }
        try {
          await p.setPlayerMode(
            kIsWeb ? PlayerMode.mediaPlayer : PlayerMode.lowLatency,
          );
          await p.setReleaseMode(ReleaseMode.stop);
        } catch (e) {
          debugPrint('BattlefieldAudio player init warning: $e');
        }
        if (!kIsWeb) {
          final path = await _ensureWavFile(kind);
          if (path == null || _disposed) {
            await p.dispose().catchError((_) {});
            return null;
          }
          // Load sample into SoundPool ONCE for the lifetime of this screen.
          await p.setSource(DeviceFileSource(path));
        }
        if (_disposed) {
          await p.dispose().catchError((_) {});
          return null;
        }
        _playersByKind[kind] = p;
        return p;
      } catch (e) {
        debugPrint('BattlefieldAudio prepare failed ($kind): $e');
        await p?.dispose().catchError((_) {});
        _prepareFutures.remove(kind);
        return null;
      }
    }();
    _prepareFutures[kind] = future;
    return future;
  }

  Future<String?> _ensureWavFile(BattleSfxKind kind) async {
    final cached = _filePathCache[kind];
    if (cached != null) {
      if (File(cached).existsSync()) return cached;
      _filePathCache.remove(kind);
    }
    try {
      final bytes = _wavCache.putIfAbsent(kind, () => synthesizeWav(kind));
      final dir = Directory('${Directory.systemTemp.path}/vibe_hub_bf_sfx');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final file = File('${dir.path}/${kind.name}_v3.wav');
      if (!file.existsSync() || file.lengthSync() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
      }
      _filePathCache[kind] = file.path;
      return file.path;
    } catch (e) {
      debugPrint('BattlefieldAudio cache file failed ($kind): $e');
      return null;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final p in _playersByKind.values) {
      p.dispose().catchError((_) {});
    }
    _playersByKind.clear();
    _prepareFutures.clear();
    _playedKinds.clear();
  }

  /// Pure deterministic WAV synthesizer (exposed for unit tests).
  static Uint8List synthesizeWav(BattleSfxKind kind) {
    final samples = switch (kind) {
      BattleSfxKind.tap =>
        _tone(540, 410, 0.045, wave: _Wave.triangle, amp: 0.55),
      BattleSfxKind.confirm =>
        _arpeggio([523.25, 659.25], 0.055, wave: _Wave.triangle, amp: 0.45),
      BattleSfxKind.switchMode =>
        _arpeggio([392.0, 493.88, 587.33], 0.045, wave: _Wave.square, amp: 0.30),
      BattleSfxKind.horn =>
        _arpeggio([261.63, 329.63, 392.0], 0.095, wave: _Wave.square, amp: 0.30),
      BattleSfxKind.sword => _mix(
          _noise(0.14, amp: 0.52),
          _mix(
            _tone(240, 48, 0.20, wave: _Wave.saw, amp: 0.58),
            _tone(620, 110, 0.09, wave: _Wave.square, amp: 0.30),
          ),
        ),
      BattleSfxKind.magic =>
        _arpeggio([659.25, 880.0, 1046.5, 1318.5], 0.05, wave: _Wave.sine, amp: 0.42),
      BattleSfxKind.hammer => _mix(
          _tone(200, 75, 0.085, wave: _Wave.triangle, amp: 0.65),
          _noise(0.055, amp: 0.30),
        ),
      BattleSfxKind.pigeon =>
        _tone(780, 1220, 0.09, wave: _Wave.sine, amp: 0.42),
      BattleSfxKind.alert =>
        _arpeggio([880.0, 698.46, 880.0], 0.075, wave: _Wave.square, amp: 0.32),
      BattleSfxKind.victory =>
        _arpeggio([523.25, 659.25, 783.99, 1046.5], 0.085, wave: _Wave.triangle, amp: 0.45),
      BattleSfxKind.error =>
        _arpeggio([246.94, 185.0], 0.11, wave: _Wave.saw, amp: 0.36),
      BattleSfxKind.selectUnit =>
        _arpeggio([660.0, 990.0], 0.032, wave: _Wave.square, amp: 0.28),
      BattleSfxKind.orderMove =>
        _arpeggio([587.33, 440.0, 659.25], 0.038, wave: _Wave.triangle, amp: 0.42),
      BattleSfxKind.oreDump =>
        _arpeggio([523.25, 659.25, 783.99, 1046.5], 0.042, wave: _Wave.sine, amp: 0.40),
      BattleSfxKind.radarPing =>
        _tone(1280, 1180, 0.14, wave: _Wave.sine, amp: 0.22),
      BattleSfxKind.buildComplete =>
        _arpeggio([440.0, 554.37, 659.25, 880.0], 0.055, wave: _Wave.triangle, amp: 0.46),
    };
    return _encodePcm16Wav(samples, _sampleRate);
  }

  static List<double> _tone(
    double f0,
    double f1,
    double durSec, {
    _Wave wave = _Wave.sine,
    double amp = 0.45,
  }) {
    final n = math.max(1, (durSec * _sampleRate).round());
    final out = List<double>.filled(n, 0.0);
    var phase = 0.0;
    for (var i = 0; i < n; i++) {
      final t = i / n;
      final freq = f0 + (f1 - f0) * t;
      phase += (2 * math.pi * freq) / _sampleRate;
      final env = (t < 0.08 ? t / 0.08 : 1.0) * (1.0 - t);
      out[i] = _sampleWave(phase, wave) * amp * env;
    }
    return out;
  }

  static List<double> _arpeggio(
    List<double> freqs,
    double stepSec, {
    _Wave wave = _Wave.triangle,
    double amp = 0.40,
  }) {
    final out = <double>[];
    for (final f in freqs) {
      out.addAll(_tone(f, f * 1.01, stepSec, wave: wave, amp: amp));
    }
    return out;
  }

  static List<double> _noise(double durSec, {double amp = 0.35}) {
    final n = math.max(1, (durSec * _sampleRate).round());
    final out = List<double>.filled(n, 0.0);
    var seed = 0x13579bdf;
    for (var i = 0; i < n; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      final white = (seed / 0x3fffffff) - 1.0;
      final env = 1.0 - (i / n);
      out[i] = white * amp * env * env;
    }
    return out;
  }

  static List<double> _mix(List<double> a, List<double> b) {
    final len = math.max(a.length, b.length);
    return List<double>.generate(len, (i) {
      final va = i < a.length ? a[i] : 0.0;
      final vb = i < b.length ? b[i] : 0.0;
      return (va + vb).clamp(-1.0, 1.0);
    });
  }

  static double _sampleWave(double phase, _Wave wave) {
    final s = math.sin(phase);
    return switch (wave) {
      _Wave.sine => s,
      _Wave.square => s >= 0 ? 1.0 : -1.0,
      _Wave.triangle => (2 / math.pi) * math.asin(s),
      _Wave.saw => ((phase / math.pi) % 2.0) - 1.0,
    };
  }

  static Uint8List _encodePcm16Wav(List<double> samples, int sampleRate) {
    final dataSize = samples.length * 2;
    final buf = ByteData(44 + dataSize);
    void writeAscii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        buf.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    buf.setUint32(4, 36 + dataSize, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    buf.setUint32(16, 16, Endian.little);
    buf.setUint16(20, 1, Endian.little);
    buf.setUint16(22, 1, Endian.little);
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(28, sampleRate * 2, Endian.little);
    buf.setUint16(32, 2, Endian.little);
    buf.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    buf.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < samples.length; i++) {
      final v = (samples[i].clamp(-1.0, 1.0) * 32767).round();
      buf.setInt16(44 + i * 2, v, Endian.little);
    }
    return buf.buffer.asUint8List();
  }
}

enum _Wave { sine, square, triangle, saw }
