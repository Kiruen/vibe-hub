import 'dart:math' as math;
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';

/// Zero-asset procedural 8/16-bit retro SFX synthesizer and bounded voice pool.
///
/// Generates compact PCM WAV buffers in memory once on first play, applies
/// per-effect cooldown throttling so bursty tool calls never clip or drain
/// battery, and degrades silently if audio hardware is unavailable.
class BattlefieldAudio {
  static const int _sampleRate = 22050;
  static const int _maxVoices = 3;

  final Map<BattleSfxKind, Uint8List> _wavCache = {};
  final Map<BattleSfxKind, int> _lastPlayedMs = {};
  final List<AudioPlayer> _pool = [];
  int _nextVoice = 0;
  bool _disposed = false;

  void play(BattleSfxKind kind, BattlefieldSettings settings) {
    if (_disposed || !settings.sfxEnabled || settings.sfxVolume <= 0.01) return;

    final isUi = kind == BattleSfxKind.tap ||
        kind == BattleSfxKind.confirm ||
        kind == BattleSfxKind.switchMode;
    final isAlert = kind == BattleSfxKind.alert ||
        kind == BattleSfxKind.victory ||
        kind == BattleSfxKind.error;
    final isBattle = !isUi && !isAlert;

    if (isUi && !settings.sfxUiEnabled) return;
    if (isAlert && !settings.sfxAlertEnabled) return;
    if (isBattle && !settings.sfxBattleEnabled) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final minGap = isUi ? 60 : settings.sfxCooldownMs;
    final last = _lastPlayedMs[kind] ?? 0;
    if (nowMs - last < minGap) return;
    _lastPlayedMs[kind] = nowMs;

    try {
      final bytes = _wavCache.putIfAbsent(kind, () => synthesizeWav(kind));
      final player = _acquirePlayer();
      if (player == null) return;
      final vol = (settings.sfxVolume * (isUi ? 0.65 : 0.85)).clamp(0.0, 1.0);
      player
          .stop()
          .then((_) => player.play(BytesSource(bytes), volume: vol))
          .catchError((_) {});
    } catch (_) {
      // Headless tests or devices without audio backend safely ignore.
    }
  }

  AudioPlayer? _acquirePlayer() {
    if (_disposed) return null;
    if (_pool.length < _maxVoices) {
      final p = AudioPlayer();
      p.setPlayerMode(PlayerMode.lowLatency).catchError((_) {});
      p.setReleaseMode(ReleaseMode.stop).catchError((_) {});
      _pool.add(p);
      return p;
    }
    final p = _pool[_nextVoice % _pool.length];
    _nextVoice++;
    return p;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final p in _pool) {
      p.dispose().catchError((_) {});
    }
    _pool.clear();
  }

  /// Pure deterministic WAV synthesizer (exposed for unit tests).
  static Uint8List synthesizeWav(BattleSfxKind kind) {
    final samples = switch (kind) {
      BattleSfxKind.tap => _tone(520, 400, 0.045, wave: _Wave.triangle, amp: 0.45),
      BattleSfxKind.confirm => _arpeggio([523.25, 659.25], 0.055, wave: _Wave.triangle),
      BattleSfxKind.switchMode => _arpeggio([392.0, 493.88, 587.33], 0.045, wave: _Wave.square, amp: 0.25),
      BattleSfxKind.horn => _arpeggio([261.63, 329.63, 392.0], 0.095, wave: _Wave.square, amp: 0.24),
      BattleSfxKind.sword => _mix(
          _noise(0.08, amp: 0.35),
          _tone(920, 260, 0.08, wave: _Wave.saw, amp: 0.28),
        ),
      BattleSfxKind.magic => _arpeggio([659.25, 880.0, 1046.5, 1318.5], 0.05, wave: _Wave.sine, amp: 0.36),
      BattleSfxKind.hammer => _mix(
          _tone(190, 90, 0.075, wave: _Wave.triangle, amp: 0.55),
          _noise(0.05, amp: 0.25),
        ),
      BattleSfxKind.pigeon => _tone(780, 1180, 0.09, wave: _Wave.sine, amp: 0.34),
      BattleSfxKind.alert => _arpeggio([880.0, 698.46, 880.0], 0.075, wave: _Wave.square, amp: 0.25),
      BattleSfxKind.victory => _arpeggio([523.25, 659.25, 783.99, 1046.5], 0.085, wave: _Wave.triangle, amp: 0.38),
      BattleSfxKind.error => _arpeggio([246.94, 196.0], 0.11, wave: _Wave.saw, amp: 0.3),
    };
    return _encodePcm16Wav(samples, _sampleRate);
  }

  static List<double> _tone(
    double f0,
    double f1,
    double durSec, {
    _Wave wave = _Wave.sine,
    double amp = 0.4,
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
    double amp = 0.35,
  }) {
    final out = <double>[];
    for (final f in freqs) {
      out.addAll(_tone(f, f * 1.01, stepSec, wave: wave, amp: amp));
    }
    return out;
  }

  static List<double> _noise(double durSec, {double amp = 0.3}) {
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
    buf.setUint32(16, 16, Endian.little); // PCM header size
    buf.setUint16(20, 1, Endian.little); // PCM format
    buf.setUint16(22, 1, Endian.little); // Mono
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(28, sampleRate * 2, Endian.little); // Byte rate
    buf.setUint16(32, 2, Endian.little); // Block align
    buf.setUint16(34, 16, Endian.little); // Bits per sample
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
