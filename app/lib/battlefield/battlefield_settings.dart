import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'battlefield_models.dart';

/// Persisted user-tunable settings for the 2D Pixel Battlefield.
class BattlefieldSettings {
  const BattlefieldSettings({
    // Audio
    this.sfxEnabled = true,
    this.sfxVolume = 0.45,
    this.sfxBattleEnabled = true,
    this.sfxUiEnabled = true,
    this.sfxAlertEnabled = true,
    this.sfxCooldownMs = 220,
    // Visual & Theme
    this.timeOfDay = BattleTimeOfDay.auto,
    this.quality = BattleQuality.balanced,
    this.labelDensity = BattleLabelDensity.auto,
    this.showSupplyLines = true,
    this.showParticles = true,
    this.showFloatingText = true,
    this.showAmbientLife = true,
    this.showMinimap = true,
    this.showClouds = true,
    this.showCoastRipples = true,
    this.einkFriendly = false,
    // Performance & Power
    this.activeFps = 60,
    this.idleFps = 8,
    this.pauseWhenIdle = true,
    // Domain Mapping & Visibility
    this.defaultLayout = BattleLayoutMode.project,
    this.showHiddenArmies = false,
    this.showArchivedArmies = false,
    this.groupT3Satellites = true,
    this.showBattleTicker = true,
    this.autoPulseAlerts = true,
    this.backgroundRecordingEnabled = true,
  });

  // Audio
  final bool sfxEnabled;
  final double sfxVolume;
  final bool sfxBattleEnabled;
  final bool sfxUiEnabled;
  final bool sfxAlertEnabled;
  final int sfxCooldownMs;

  // Visual & Theme
  final BattleTimeOfDay timeOfDay;
  final BattleQuality quality;
  final BattleLabelDensity labelDensity;
  final bool showSupplyLines;
  final bool showParticles;
  final bool showFloatingText;
  final bool showAmbientLife;
  final bool showMinimap;
  final bool showClouds;
  final bool showCoastRipples;
  final bool einkFriendly;

  // Performance & Power
  final int activeFps; // 30 | 45 | 60
  final int idleFps; // 4 | 8 | 15
  final bool pauseWhenIdle;

  // Domain Mapping & Visibility
  final BattleLayoutMode defaultLayout;
  final bool showHiddenArmies;
  final bool showArchivedArmies;
  final bool groupT3Satellites;
  final bool showBattleTicker;
  final bool autoPulseAlerts;
  final bool backgroundRecordingEnabled;

  int get effectiveMaxParticles => quality.maxParticlesCap;

  BattlefieldSettings copyWith({
    bool? sfxEnabled,
    double? sfxVolume,
    bool? sfxBattleEnabled,
    bool? sfxUiEnabled,
    bool? sfxAlertEnabled,
    int? sfxCooldownMs,
    BattleTimeOfDay? timeOfDay,
    BattleQuality? quality,
    BattleLabelDensity? labelDensity,
    bool? showSupplyLines,
    bool? showParticles,
    bool? showFloatingText,
    bool? showAmbientLife,
    bool? showMinimap,
    bool? showClouds,
    bool? showCoastRipples,
    bool? einkFriendly,
    int? activeFps,
    int? idleFps,
    bool? pauseWhenIdle,
    BattleLayoutMode? defaultLayout,
    bool? showHiddenArmies,
    bool? showArchivedArmies,
    bool? groupT3Satellites,
    bool? showBattleTicker,
    bool? autoPulseAlerts,
    bool? backgroundRecordingEnabled,
  }) {
    return BattlefieldSettings(
      sfxEnabled: sfxEnabled ?? this.sfxEnabled,
      sfxVolume: (sfxVolume ?? this.sfxVolume).clamp(0.0, 1.0),
      sfxBattleEnabled: sfxBattleEnabled ?? this.sfxBattleEnabled,
      sfxUiEnabled: sfxUiEnabled ?? this.sfxUiEnabled,
      sfxAlertEnabled: sfxAlertEnabled ?? this.sfxAlertEnabled,
      sfxCooldownMs: (sfxCooldownMs ?? this.sfxCooldownMs).clamp(80, 1500),
      timeOfDay: timeOfDay ?? this.timeOfDay,
      quality: quality ?? this.quality,
      labelDensity: labelDensity ?? this.labelDensity,
      showSupplyLines: showSupplyLines ?? this.showSupplyLines,
      showParticles: showParticles ?? this.showParticles,
      showFloatingText: showFloatingText ?? this.showFloatingText,
      showAmbientLife: showAmbientLife ?? this.showAmbientLife,
      showMinimap: showMinimap ?? this.showMinimap,
      showClouds: showClouds ?? this.showClouds,
      showCoastRipples: showCoastRipples ?? this.showCoastRipples,
      einkFriendly: einkFriendly ?? this.einkFriendly,
      activeFps: activeFps ?? this.activeFps,
      idleFps: idleFps ?? this.idleFps,
      pauseWhenIdle: pauseWhenIdle ?? this.pauseWhenIdle,
      defaultLayout: defaultLayout ?? this.defaultLayout,
      showHiddenArmies: showHiddenArmies ?? this.showHiddenArmies,
      showArchivedArmies: showArchivedArmies ?? this.showArchivedArmies,
      groupT3Satellites: groupT3Satellites ?? this.groupT3Satellites,
      showBattleTicker: showBattleTicker ?? this.showBattleTicker,
      autoPulseAlerts: autoPulseAlerts ?? this.autoPulseAlerts,
      backgroundRecordingEnabled:
          backgroundRecordingEnabled ?? this.backgroundRecordingEnabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'sfxEnabled': sfxEnabled,
        'sfxVolume': sfxVolume,
        'sfxBattleEnabled': sfxBattleEnabled,
        'sfxUiEnabled': sfxUiEnabled,
        'sfxAlertEnabled': sfxAlertEnabled,
        'sfxCooldownMs': sfxCooldownMs,
        'timeOfDay': timeOfDay.name,
        'quality': quality.name,
        'labelDensity': labelDensity.name,
        'showSupplyLines': showSupplyLines,
        'showParticles': showParticles,
        'showFloatingText': showFloatingText,
        'showAmbientLife': showAmbientLife,
        'showMinimap': showMinimap,
        'showClouds': showClouds,
        'showCoastRipples': showCoastRipples,
        'einkFriendly': einkFriendly,
        'activeFps': activeFps,
        'idleFps': idleFps,
        'pauseWhenIdle': pauseWhenIdle,
        'defaultLayout': defaultLayout.name,
        'showHiddenArmies': showHiddenArmies,
        'showArchivedArmies': showArchivedArmies,
        'groupT3Satellites': groupT3Satellites,
        'showBattleTicker': showBattleTicker,
        'autoPulseAlerts': autoPulseAlerts,
        'backgroundRecordingEnabled': backgroundRecordingEnabled,
      };

  factory BattlefieldSettings.fromJson(Map<String, dynamic> json) {
    T enumByName<T extends Enum>(List<T> values, dynamic raw, T fallback) {
      final name = raw?.toString();
      if (name == null) return fallback;
      for (final v in values) {
        if (v.name == name) return v;
      }
      return fallback;
    }

    double safeDouble(dynamic v, double fallback) =>
        (v is num && v.isFinite) ? v.toDouble() : fallback;
    int safeInt(dynamic v, int fallback) =>
        (v is num && v.isFinite) ? v.toInt() : fallback;

    return BattlefieldSettings(
      sfxEnabled: json['sfxEnabled'] is bool ? json['sfxEnabled'] as bool : true,
      sfxVolume: safeDouble(json['sfxVolume'], 0.45).clamp(0.0, 1.0),
      sfxBattleEnabled: json['sfxBattleEnabled'] is bool
          ? json['sfxBattleEnabled'] as bool
          : true,
      sfxUiEnabled:
          json['sfxUiEnabled'] is bool ? json['sfxUiEnabled'] as bool : true,
      sfxAlertEnabled: json['sfxAlertEnabled'] is bool
          ? json['sfxAlertEnabled'] as bool
          : true,
      sfxCooldownMs: safeInt(json['sfxCooldownMs'], 220).clamp(80, 1500),
      timeOfDay: enumByName(
          BattleTimeOfDay.values, json['timeOfDay'], BattleTimeOfDay.auto),
      quality: enumByName(
          BattleQuality.values, json['quality'], BattleQuality.balanced),
      labelDensity: enumByName(
          BattleLabelDensity.values, json['labelDensity'], BattleLabelDensity.auto),
      showSupplyLines: json['showSupplyLines'] is bool
          ? json['showSupplyLines'] as bool
          : true,
      showParticles:
          json['showParticles'] is bool ? json['showParticles'] as bool : true,
      showFloatingText: json['showFloatingText'] is bool
          ? json['showFloatingText'] as bool
          : true,
      showAmbientLife: json['showAmbientLife'] is bool
          ? json['showAmbientLife'] as bool
          : true,
      showMinimap:
          json['showMinimap'] is bool ? json['showMinimap'] as bool : true,
      showClouds:
          json['showClouds'] is bool ? json['showClouds'] as bool : true,
      showCoastRipples: json['showCoastRipples'] is bool
          ? json['showCoastRipples'] as bool
          : true,
      einkFriendly:
          json['einkFriendly'] is bool ? json['einkFriendly'] as bool : false,
      activeFps: safeInt(json['activeFps'], 60).clamp(30, 60),
      idleFps: safeInt(json['idleFps'], 8).clamp(4, 15),
      pauseWhenIdle:
          json['pauseWhenIdle'] is bool ? json['pauseWhenIdle'] as bool : true,
      defaultLayout: enumByName(
          BattleLayoutMode.values, json['defaultLayout'], BattleLayoutMode.project),
      showHiddenArmies: json['showHiddenArmies'] is bool
          ? json['showHiddenArmies'] as bool
          : false,
      showArchivedArmies: json['showArchivedArmies'] is bool
          ? json['showArchivedArmies'] as bool
          : false,
      groupT3Satellites: json['groupT3Satellites'] is bool
          ? json['groupT3Satellites'] as bool
          : true,
      showBattleTicker: json['showBattleTicker'] is bool
          ? json['showBattleTicker'] as bool
          : true,
      autoPulseAlerts: json['autoPulseAlerts'] is bool
          ? json['autoPulseAlerts'] as bool
          : true,
      backgroundRecordingEnabled: json['backgroundRecordingEnabled'] is bool
          ? json['backgroundRecordingEnabled'] as bool
          : true,
    );
  }
}

/// Manages loading, saving, and notifying changes to [BattlefieldSettings].
class BattlefieldSettingsController extends ChangeNotifier {
  static const _prefsKey = 'battlefield_settings_v1';

  BattlefieldSettings _value = const BattlefieldSettings();
  bool _loaded = false;

  BattlefieldSettings get value => _value;
  bool get loaded => _loaded;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _value = BattlefieldSettings.fromJson(
              Map<String, dynamic>.from(decoded));
        }
      }
    } catch (_) {
      // Fall back to defaults on corrupt storage.
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  void update(BattlefieldSettings next) {
    _value = next;
    notifyListeners();
    _save(next);
  }

  void resetDefaults() => update(const BattlefieldSettings());

  Future<void> _save(BattlefieldSettings snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(snapshot.toJson()));
    } catch (_) {}
  }
}
