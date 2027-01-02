import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import '../jarvis/gateway.dart';
import '../models/codex_models.dart';
import 'battlefield_models.dart';
import 'rts_command_api.dart';
import 'rts_enemy_extractor.dart';
import 'rts_models.dart';

/// User-supplied optional OpenAI-compatible LLM API config.
/// ZERO secrets are bundled in the app; defaults cleanly to ultra-fast offline
/// rules with tiered escalation ONLY when local rules cannot parse an order.
class RtsAiConfig {
  const RtsAiConfig({
    this.enabled = false,
    this.preferLocalFirst = true,
    this.baseUrl = '',
    this.apiKey = '',
    this.model = 'gpt-4o-mini',
  });

  final bool enabled;
  /// When true (default), local 0-token rules run FIRST in <1ms and the LLM is
  /// only called for ambiguous/complex commands or cache misses.
  final bool preferLocalFirst;
  final String baseUrl;
  final String apiKey;
  final String model;

  bool get isReady => enabled && baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  RtsAiConfig copyWith({
    bool? enabled,
    bool? preferLocalFirst,
    String? baseUrl,
    String? apiKey,
    String? model,
  }) =>
      RtsAiConfig(
        enabled: enabled ?? this.enabled,
        preferLocalFirst: preferLocalFirst ?? this.preferLocalFirst,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
      );

  /// One-tap presets for ultra-fast, ultra-low-cost OpenAI-compatible endpoints.
  static const List<({String label, String model, String baseUrl})> fastPresets = [
    (label: 'DeepSeek', model: 'deepseek-chat', baseUrl: 'https://api.deepseek.com/v1'),
    (label: 'Qwen Turbo', model: 'qwen-turbo', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1'),
    (label: 'GLM-4-Flash', model: 'glm-4-flash', baseUrl: 'https://open.bigmodel.cn/api/paas/v4'),
    (label: 'OpenAI Mini', model: 'gpt-4o-mini', baseUrl: 'https://api.openai.com/v1'),
  ];

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'preferLocalFirst': preferLocalFirst,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
      };

  static RtsAiConfig fromJson(Map<String, dynamic> j) => RtsAiConfig(
        enabled: j['enabled'] == true,
        preferLocalFirst: j['preferLocalFirst'] != false,
        baseUrl: j['baseUrl']?.toString() ?? '',
        apiKey: j['apiKey']?.toString() ?? '',
        model: (j['model']?.toString().isNotEmpty ?? false)
            ? j['model'].toString()
            : 'gpt-4o-mini',
      );
}

/// Result metadata returned by [RtsAiDirector.dispatchNaturalOrder] including
/// exact latency and whether it consumed 0 tokens (local/cache) or hit an LLM.
class RtsAiOrderOutcome {
  const RtsAiOrderOutcome({
    required this.results,
    required this.engine,
    required this.rawPlan,
    required this.latencyMs,
    this.cacheHit = false,
    this.estimatedTokens = 0,
  });

  final List<RtsCommandResult> results;
  final String engine; // 'local' | 'cache' | model name | 'none'
  final String rawPlan;
  final int latencyMs;
  final bool cacheHit;
  final int estimatedTokens;

  String get badgeText {
    if (cacheHit) return '缓存命中 · ${latencyMs}ms · 0 Token';
    if (engine == 'local') return '本地极速 · ${latencyMs}ms · 0 Token';
    if (engine == 'none') return '空指令';
    return '$engine · ${latencyMs}ms · ~$estimatedTokens tok';
  }
}

/// Ultra-fast, ultra-cost-effective **AI Commander Director** built cleanly on
/// top of [RtsCommandApi].
///
/// Design for extreme speed & near-zero cost:
/// - **Tier 0 (0ms, 0 Token)**: deterministic Chinese/English local parser hits
///   standard RTS commands instantly without touching the network.
/// - **Tier 1 (0ms, 0 Token)**: permanent local cache for both command
///   classifications and previously parsed natural-language order plans, plus
///   short-TTL briefing cache when world counts haven't changed.
/// - **Tier 2 (compact LLM, hard 4s timeout)**: ultra-terse ~160-token prompt,
///   `temperature: 0`, strict `max_tokens`, and instant silent fallback to local
///   rules on timeout or error so the UI never stalls.
class RtsAiDirector {
  static const String _cfgKey = 'vibe_hub_rts_ai_cfg_v1';
  static const String _autoCfgKey = 'vibe_hub_rts_ai_auto_v1';
  static const String _clsCacheKey = 'vibe_hub_rts_ai_cls_cache_v1';
  static const String _orderCacheKey = 'vibe_hub_rts_ai_order_cache_v1';
  static const String _enemyCacheKey = 'vibe_hub_rts_ai_enemy_cache_v1';
  static const int _maxOrderCacheEntries = 120;
  static const int _maxEnemyCacheEntries = 240;
  static const int _minLiveLlmIntervalMs = 12000;
  static const int _minArmyLlmIntervalMs = 25000;
  static const int _minEnemyLlmIntervalMs = 20000;
  static const Set<String> _safeAutoCommands = {
    'repair_structure',
    'repair_unit',
    'attack_target',
    'move_unit',
    'harvest_resource',
    'stop_unit',
    'arrange_formation',
    'train_unit',
  };

  /// Compact one-line command catalog (~115 tokens vs ~700 tokens verbose JSON).
  static const String _compactSchema =
      'build_structure(kind:hqYard|powerPlant|radarDome|battleLab|warFactory|barracks|refinery|navalYard|helipad|turret|samSite,x?,y?,label?);'
      'damage_structure(entityId,amount);repair_structure(entityId,amount?);destroy_structure(entityId);'
      'train_unit(kind:infantry|engineer|tank|apocalypse|artillery|samVehicle|harvester|destroyer|submarine|chopper|drone,count:1..12?);'
      'move_unit(entityId,x,y);attack_target(entityId,targetId?);harvest_resource(entityId,targetId?);stop_unit(entityId?,all?);'
      'destroy_unit(entityId);spawn_resource(kind:oreIntermediate|gemFinal|intelBeacon|constructionSite|hostileTarget,x?,y?);'
      'arrange_formation(preset:perimeter|parade|reset);focus_camera(entityId?,x?,y?,zoom?);set_session_mode(mode:live|replay);query_state()';

  RtsAiConfig config = const RtsAiConfig();
  Gateway? Function()? _gatewayProvider;
  bool _preferLocalFirst = true;
  bool _autoScheduleEnabled = true;
  int _autoLocalHits = 0;
  int _autoCacheHits = 0;
  int _autoLlmCalls = 0;
  int _lastLiveLlmMs = 0;
  String? _lastAutoDecision;
  String _lastAutoEngine = 'local';
  int _lastAutoAtMs = 0;
  final Map<String, int> _lastArmyLlmMs = {};
  final Map<String, int> _lastArmyEnemyLlmMs = {};
  final Set<String> _inFlightAutoKeys = {};
  final Set<String> _inFlightEnemyKeys = {};
  void Function(String summary)? onAutoEvent;
  void Function(String armyKey, List<RealEnemySpec> enemies)?
      onVerifiedEnemiesExtracted;
  Future<String?> Function(String system, String user, int maxTokens)?
      testLlmOverride;

  final Map<String, Map<String, dynamic>> _classifyCache = {};
  final Map<String, List<Map<String, dynamic>>> _orderCache = {};
  final Map<String, List<RealEnemySpec>> _enemyCache = {};
  String? _cachedBriefing;
  String? _cachedBriefingSig;
  int _cachedBriefingTs = 0;
  bool _loaded = false;

  bool get autoScheduleEnabled => _autoScheduleEnabled;
  int get autoLocalHits => _autoLocalHits;
  int get autoCacheHits => _autoCacheHits;
  int get autoLlmCalls => _autoLlmCalls;
  int get totalAutoActions => _autoLocalHits + _autoCacheHits + _autoLlmCalls;
  String? get lastAutoDecision => _lastAutoDecision;
  String get lastAutoEngine => _lastAutoEngine;
  int get lastAutoAtMs => _lastAutoAtMs;

  Future<void> setAutoScheduleEnabled(bool enabled) async {
    _autoScheduleEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoCfgKey, enabled);
  }

  /// Attach the app's shared Jarvis [Gateway] (`JarvisSession.of(client).d.ai`)
  /// so the battlefield commander automatically shares the exact same endpoint,
  /// model, key, and Bridge proxy (`jarvis.infer`) with zero duplicate config.
  void attachGateway(Gateway? Function() provider) {
    _gatewayProvider = provider;
  }

  /// Currently attached Jarvis [Gateway], if any.
  Gateway? get attachedGateway => _gatewayProvider?.call();

  /// Whether a live Jarvis [Gateway] is attached and configured.
  bool get isUsingJarvisGateway {
    final g = attachedGateway;
    return g != null && g.enabled;
  }

  /// True when either the shared Jarvis gateway or a standalone config is ready.
  bool get hasActiveLlm => isUsingJarvisGateway || config.isReady;

  /// Whether local 0-token rules run before consulting the LLM.
  bool get preferLocalFirst =>
      _gatewayProvider != null ? _preferLocalFirst : config.preferLocalFirst;

  Future<void> setPreferLocalFirst(bool value) async {
    _preferLocalFirst = value;
    await saveConfig(config.copyWith(preferLocalFirst: value));
  }

  String get activeModelLabel {
    final g = attachedGateway;
    if (g != null && g.enabled) return g.model;
    if (config.isReady) return config.model;
    return 'local';
  }

  String get activeEngineLabel {
    final g = attachedGateway;
    if (g != null && g.enabled) {
      final mode = g.provider == 'auto' && g.proxy != null ? 'Bridge代理' : g.provider;
      return '贾维斯 · ${g.model} ($mode)';
    }
    if (config.isReady) return '独立接口 · ${config.model}';
    return _gatewayProvider != null ? '贾维斯未就绪（本地兜底）' : '纯本地 0 Token';
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    final savedAuto = prefs.getBool(_autoCfgKey);
    if (savedAuto != null) _autoScheduleEnabled = savedAuto;
    final rawCfg = prefs.getString(_cfgKey);
    if (rawCfg != null && rawCfg.isNotEmpty) {
      try {
        config = RtsAiConfig.fromJson(jsonDecode(rawCfg) as Map<String, dynamic>);
        _preferLocalFirst = config.preferLocalFirst;
      } catch (_) {}
    }
    final rawCache = prefs.getString(_clsCacheKey);
    if (rawCache != null && rawCache.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawCache);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.value is Map) {
              _classifyCache[e.key.toString()] =
                  Map<String, dynamic>.from(e.value as Map);
            }
          }
        }
      } catch (_) {}
    }
    final rawOrder = prefs.getString(_orderCacheKey);
    if (rawOrder != null && rawOrder.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawOrder);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.value is List) {
              _orderCache[e.key.toString()] = e.value
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList();
            }
          }
        }
      } catch (_) {}
    }
    final rawEnemy = prefs.getString(_enemyCacheKey);
    if (rawEnemy != null && rawEnemy.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawEnemy);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.value is List) {
              final list = <RealEnemySpec>[];
              for (final m in e.value.whereType<Map>()) {
                final spec = RealEnemySpec.fromJson(Map<String, dynamic>.from(m));
                if (spec != null) list.add(spec);
              }
              _enemyCache[e.key.toString()] = list;
            }
          }
        }
      } catch (_) {}
    }
  }

  Future<void> saveConfig(RtsAiConfig next) async {
    config = next;
    _preferLocalFirst = next.preferLocalFirst;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cfgKey, jsonEncode(next.toJson()));
  }

  /// Clear all local AI caches if the user wants fresh LLM responses.
  Future<void> clearCache() async {
    _classifyCache.clear();
    _orderCache.clear();
    _enemyCache.clear();
    _cachedBriefing = null;
    _cachedBriefingSig = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_clsCacheKey);
    await prefs.remove(_orderCacheKey);
    await prefs.remove(_enemyCacheKey);
  }

  int get cachedRuleCount =>
      _classifyCache.length + _orderCache.length + _enemyCache.length;

  /// Synchronous 0ms lookup of permanently cached, verbatim-verified LLM enemies
  /// associated with [items]. Deduplicates by `resolutionKey`.
  List<RealEnemySpec> getCachedVerifiedEnemiesForItems(List<ChatItem> items) {
    if (_enemyCache.isEmpty || items.isEmpty) return const [];
    final out = <RealEnemySpec>[];
    final seenResKeys = <String>{};
    for (final it in items) {
      final list = _enemyCache[it.id];
      if (list == null || list.isEmpty) continue;
      for (final e in list) {
        if (seenResKeys.add(e.resolutionKey)) {
          out.add(e);
        }
      }
    }
    return out;
  }

  /// Phase 2 (Jarvis LLM deep extraction): mines real technical blockers from
  /// uncached `reasoning` and messy `command_execution` outputs using a
  /// `<= 300`-token digest, `temperature: 0`, permanent `itemId` cache,
  /// 20s per-army cooldown, and **strict verbatim `sourceQuote` verification**
  /// (any hallucinated or unquoted candidate is silently discarded).
  Future<List<RealEnemySpec>> extractVerifiedEnemiesForItems({
    required String armyKey,
    required String armyTitle,
    required List<ChatItem> items,
    RtsCommandApi? api,
    bool ignoreCooldown = false,
  }) async {
    await load();
    if (!hasActiveLlm && testLlmOverride == null) return const [];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!ignoreCooldown &&
        nowMs - (_lastArmyEnemyLlmMs[armyKey] ?? 0) < _minEnemyLlmIntervalMs) {
      return const [];
    }

    // Focus strictly on uncached `reasoning` or failed/warning `tool` items
    // with meaningful content (never burn tokens on empty or already-cached items).
    final candidates = <ChatItem>[];
    for (final it in items.reversed) {
      if (_enemyCache.containsKey(it.id)) continue;
      final isReasoning = it.kind == 'reasoning';
      final isMessyTool = it.kind == 'tool' &&
          (it.status == 'failed' ||
              (it.detail?.toLowerCase().contains('error') ?? false) ||
              (it.detail?.toLowerCase().contains('warning') ?? false) ||
              (it.detail?.toLowerCase().contains('fail') ?? false));
      if (!isReasoning && !isMessyTool) continue;
      final rawLen = it.text.trim().length + (it.detail?.trim().length ?? 0);
      if (rawLen < 24) continue;
      candidates.add(it);
      if (candidates.length >= 2) break;
    }
    if (candidates.isEmpty) return const [];

    final batchKey = 'enemy:$armyKey:${candidates.map((c) => c.id).join(',')}';
    if (!_inFlightEnemyKeys.add(batchKey)) return const [];
    _lastArmyEnemyLlmMs[armyKey] = nowMs;

    try {
      final digest = RtsEnemyExtractor.buildCompactDigest(
        candidates,
        maxChars: 520,
      );
      if (digest.length < 24) return const [];

      const sys =
          '你是红警战场的真实阻断提取器。仅从原文中提取真实存在的具体技术阻断/风险/待解难题。'
          '仅输出JSON数组:[{label:"<=10字具体名",fullName:"完整阻断名",kind:"bunker|drone|infantry|tank",'
          'sourceQuote:"必须逐字复制原文中的连续子串(>=4字)",resolutionKey:"英文短key"}]。'
          '无真实阻断时输出[]。严禁编造或改写sourceQuote。';
      final reply = await _chatCompletion(
        system: sys,
        user: '对话=$armyTitle\n$digest',
        maxTokens: 180,
      );
      final parsed = _extractJsonArray(reply);
      final verified = <RealEnemySpec>[];
      final seenRes = <String>{};
      if (parsed != null) {
        for (final raw in parsed) {
          final spec = RtsEnemyExtractor.verifyLlmEnemyCandidate(
            raw,
            digest,
            itemId: candidates.first.id,
          );
          if (spec == null) continue;
          if (!seenRes.add(spec.resolutionKey)) continue;
          verified.add(spec);
          if (verified.length >= 3) break;
        }
      }

      // Permanently cache under every itemId in this digest (even if empty [])
      // so we never spend tokens re-parsing the same item.
      for (var i = 0; i < candidates.length; i++) {
        _enemyCache[candidates[i].id] = i == 0 ? verified : const [];
      }
      while (_enemyCache.length > _maxEnemyCacheEntries) {
        _enemyCache.remove(_enemyCache.keys.first);
      }
      final encoded = <String, dynamic>{
        for (final entry in _enemyCache.entries)
          entry.key: [for (final s in entry.value) s.toJson()],
      };
      SharedPreferences.getInstance().then((prefs) {
        prefs.setString(_enemyCacheKey, jsonEncode(encoded));
      }).catchError((_) {});

      if (verified.isNotEmpty) {
        _autoLlmCalls++;
        _lastAutoEngine = isUsingJarvisGateway
            ? '贾维斯:$activeModelLabel'
            : activeModelLabel;
        _lastAutoDecision =
            '提取真实敌军 ${verified.length} 个：${verified.map((v) => v.label).join('、')}';
        _lastAutoAtMs = DateTime.now().millisecondsSinceEpoch;
        api?.recordEvent(
          verb: 'ai_enemy_extract',
          summary: 'AI[$_lastAutoEngine] $_lastAutoDecision（$armyTitle）',
          source: 'ai',
        );
        onAutoEvent?.call(_lastAutoDecision!);
        onVerifiedEnemiesExtracted?.call(armyKey, verified);
      }
      return verified;
    } finally {
      _inFlightEnemyKeys.remove(batchKey);
    }
  }

  /// ④ Active **Event-Stream AI Scheduler** — called asynchronously on live
  /// thread events so the AI Director genuinely participates in battlefield
  /// orchestration (Tier 0 instant 0-token rules -> Tier 1 permanent cache ->
  /// Tier 2 rate-limited compact Jarvis LLM calls).
  ///
  /// Never throws and never blocks frame rendering.
  Future<void> scheduleLiveEvent({
    required BattleEventKind kind,
    required String armyKey,
    required String armyTitle,
    required RtsCommandApi api,
    String? commandSnippet,
    bool isFailed = false,
    bool allowLlm = true,
  }) async {
    if (!_autoScheduleEnabled) return;
    await load();
    final world = api.getWorld();
    final prefix = 'inl:$armyKey:';
    final anchor = world.entityById('army:$armyKey');
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cleanCmd = (commandSnippet ?? '').trim();

    // 1. Tier 0: Error / failed item -> auto repair or rally nearest idle unit
    if (kind == BattleEventKind.error || isFailed) {
      final damaged = world.allEntities
          .where((e) =>
              !e.isEnemy &&
              !e.isDying &&
              e.stats.hp > 0 &&
              e.stats.hp < e.stats.maxHp * 0.85 &&
              (e.id.startsWith(prefix) || e.id == 'army:$armyKey'))
          .firstOrNull;
      if (damaged != null) {
        api.execute(
          {
            'cmd': 'repair_structure',
            'entityId': damaged.id,
            'amount': (damaged.stats.maxHp * 0.25).round().clamp(15, 160),
          },
          source: 'ai',
        );
        _recordAuto('local', '抢修受损「${damaged.label}」', nowMs, api);
      } else {
        final threat = world.nearestMatching(
          anchor?.x ?? world.bounds.center.dx,
          anchor?.y ?? world.bounds.center.dy,
          (e) =>
              !e.isDying &&
              e.stats.hp > 0 &&
              (e.isEnemy || e.resourceKind == RtsResourceKind.hostileTarget),
          maxDist: 1600,
        );
        final defender = world.units
            .where((u) =>
                !u.isEnemy &&
                !u.isDying &&
                u.stats.attack > 0 &&
                (u.id.startsWith(prefix) || u.id == 'army:$armyKey'))
            .firstOrNull;
        if (threat != null && defender != null) {
          api.execute(
            {
              'cmd': 'attack_target',
              'entityId': defender.id,
              'targetId': threat.id,
            },
            source: 'ai',
          );
          _recordAuto('local', '调度「${defender.label}」迎击「${threat.label}」', nowMs, api);
        }
      }

      // Tier 2 LLM tactical escalation (strictly rate-limited & allowlisted)
      if (allowLlm &&
          hasActiveLlm &&
          nowMs - _lastLiveLlmMs >= _minLiveLlmIntervalMs &&
          nowMs - (_lastArmyLlmMs[armyKey] ?? 0) >= _minArmyLlmIntervalMs) {
        final dedupKey = 'err:$armyKey:${_normKey(cleanCmd)}';
        if (_inFlightAutoKeys.add(dedupKey)) {
          _lastLiveLlmMs = nowMs;
          _lastArmyLlmMs[armyKey] = nowMs;
          try {
            final summary = api.queryWorldSummary();
            final cause = cleanCmd.isEmpty ? armyTitle : cleanCmd;
            final sys =
                '红警AI自动调度器。仅输出1-2条安全JSON指令数组。允许:repair_structure/attack_target/move_unit/harvest_resource/stop_unit/arrange_formation/train_unit(count=1)。禁止destroy。状态:${_compactState(summary)}';
            final reply = await _chatCompletion(
              system: sys,
              user: '军团=$armyTitle 异常=$cause',
              maxTokens: 120,
            );
            final parsed = _extractJsonArray(reply);
            if (parsed != null && parsed.isNotEmpty) {
              final safe = _filterSafeAutoCommands(parsed);
              if (safe.isNotEmpty) {
                api.executeBatch(safe, source: 'ai');
                final engine = isUsingJarvisGateway
                    ? '贾维斯:$activeModelLabel'
                    : activeModelLabel;
                _recordAuto(
                  engine,
                  'AI排障调度 ${safe.map((c) => c['cmd']).join('+')}（$armyTitle）',
                  DateTime.now().millisecondsSinceEpoch,
                  api,
                  isLlm: true,
                );
              }
            }
          } finally {
            _inFlightAutoKeys.remove(dedupKey);
          }
        }
      }
      return;
    }

    // 2. Tier 0: Turn completed -> send idle harvesters back to ore / disengage
    if (kind == BattleEventKind.turnComplete) {
      final harvesters = world.units
          .where((u) =>
              !u.isEnemy &&
              !u.isDying &&
              u.unitKind == RtsUnitKind.harvester &&
              u.id.startsWith(prefix))
          .take(2)
          .toList();
      final vein = world.nearestMatching(
        anchor?.x ?? world.bounds.center.dx,
        anchor?.y ?? world.bounds.center.dy,
        (e) =>
            e.isResource &&
            (e.resourceKind == RtsResourceKind.oreIntermediate ||
                e.resourceKind == RtsResourceKind.gemFinal),
        maxDist: 1600,
      );
      if (harvesters.isNotEmpty && vein != null) {
        for (final h in harvesters) {
          api.execute(
            {
              'cmd': 'harvest_resource',
              'entityId': h.id,
              'targetId': vein.id,
            },
            source: 'ai',
          );
        }
        _recordAuto('local', '回合结束：派 ${harvesters.length} 辆采矿车返矿（$armyTitle）', nowMs, api);
      } else {
        api.recordEvent(
          verb: 'ai_turn_wrap',
          summary: 'AI 收尾调度：「$armyTitle」本轮完成，待命警戒',
          entityId: anchor?.id,
          source: 'ai',
        );
        _recordAuto('local', '「$armyTitle」收尾停火待命', nowMs, api, logApi: false);
      }
      return;
    }

    // 3. Tier 0: User prompt waiting -> AI triage marker
    if (kind == BattleEventKind.promptAlert) {
      api.recordEvent(
        verb: 'ai_triage',
        summary: 'AI 态势提醒：「$armyTitle」等待指令，已挂起警戒',
        entityId: anchor?.id,
        source: 'ai',
      );
      _recordAuto('local', '等待人工决策：「$armyTitle」', nowMs, api, logApi: false);
      return;
    }

    // 4. Tier 1 / Tier 2: Tool command classification & live labeling
    if (kind == BattleEventKind.toolStrike && cleanCmd.isNotEmpty) {
      final norm = _normKey(cleanCmd);
      final cached = _classifyCache[norm];
      if (cached != null) {
        final label = cached['label']?.toString() ?? '';
        if (label.isNotEmpty) {
          _applySemanticLabelToArmy(world, prefix, label);
          _autoCacheHits++;
          _lastAutoEngine = 'cache';
          _lastAutoDecision = '缓存归类：$label';
          _lastAutoAtMs = nowMs;
          api.recordEvent(
            verb: 'ai_classify_cache',
            summary: 'AI 缓存归类：$cleanCmd -> $label',
            entityId: anchor?.id,
            source: 'ai',
          );
          onAutoEvent?.call(_lastAutoDecision!);
        }
        return;
      }

      final local = _localClassify(cleanCmd);
      final isGenericFallback = local['label'] == '战术指令炮火';
      if (isGenericFallback &&
          allowLlm &&
          hasActiveLlm &&
          nowMs - _lastLiveLlmMs >= _minLiveLlmIntervalMs) {
        final dedupKey = 'cls:$norm';
        if (_inFlightAutoKeys.add(dedupKey)) {
          _lastLiveLlmMs = nowMs;
          try {
            final res = await classifyCommand(cleanCmd);
            final label = res['label']?.toString() ?? '';
            if (label.isNotEmpty) {
              _applySemanticLabelToArmy(world, prefix, label);
              final engine = isUsingJarvisGateway
                  ? '贾维斯:$activeModelLabel'
                  : activeModelLabel;
              _recordAuto(
                engine,
                '语义归类：$cleanCmd -> $label',
                DateTime.now().millisecondsSinceEpoch,
                api,
                isLlm: true,
              );
            }
          } finally {
            _inFlightAutoKeys.remove(dedupKey);
          }
        }
      }
    }
  }

  List<Map<String, dynamic>> _filterSafeAutoCommands(
    List<Map<String, dynamic>> raw,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final c in raw) {
      final verb = (c['cmd'] ?? c['verb'] ?? c['action'] ?? '').toString().trim();
      if (!_safeAutoCommands.contains(verb)) continue;
      final copy = Map<String, dynamic>.from(c)..['cmd'] = verb;
      if (verb == 'train_unit') {
        final cnt = (copy['count'] is num) ? (copy['count'] as num).toInt() : 1;
        copy['count'] = cnt.clamp(1, 1);
      }
      out.add(copy);
      if (out.length >= 2) break;
    }
    return out;
  }

  void _applySemanticLabelToArmy(RtsWorld world, String prefix, String label) {
    for (final u in world.units) {
      if (u.id.startsWith(prefix) &&
          !u.isEnemy &&
          (u.label.contains('战术指令') || u.subtitle.contains('通用'))) {
        u.subtitle = 'AI 归类：$label';
        break;
      }
    }
  }

  void _recordAuto(
    String engine,
    String summary,
    int tsMs,
    RtsCommandApi api, {
    bool isLlm = false,
    bool logApi = true,
  }) {
    if (isLlm) {
      _autoLlmCalls++;
    } else if (engine == 'cache') {
      _autoCacheHits++;
    } else {
      _autoLocalHits++;
    }
    _lastAutoEngine = engine;
    _lastAutoDecision = summary;
    _lastAutoAtMs = tsMs;
    if (logApi) {
      api.recordEvent(
        verb: isLlm ? 'ai_auto_llm' : 'ai_auto_local',
        summary: 'AI[$engine] $summary',
        source: 'ai',
      );
    }
    onAutoEvent?.call(summary);
  }

  /// ① Classify an unknown raw shell command into a clean semantic RA2 role.
  /// Permanently cached by normalized command text so each command hits LLM at most once.
  Future<Map<String, dynamic>> classifyCommand(String rawCommand) async {
    await load();
    final key = _normKey(rawCommand);
    final cached = _classifyCache[key];
    if (cached != null) return cached;

    Map<String, dynamic>? result;
    if (hasActiveLlm) {
      final reply = await _chatCompletion(
        system: 'Map dev command to RA2 JSON only: {"label":"<=8中文字","unitKind":"tank|apocalypse|artillery|harvester|chopper|drone|engineer|infantry|destroyer|submarine","role":"简述"}',
        user: rawCommand.length > 220 ? rawCommand.substring(0, 220) : rawCommand,
        maxTokens: 64,
      );
      result = _extractJsonObject(reply);
    }

    result ??= _localClassify(rawCommand);
    _classifyCache[key] = result;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_clsCacheKey, jsonEncode(_classifyCache));
    return result;
  }

  /// ② Produce a crisp 3-line commander briefing with short TTL state-hash cache.
  Future<String> summarizeBattle(RtsCommandApi api, {bool forceRefresh = false}) async {
    await load();
    final summary = api.queryWorldSummary();
    final sig = '${summary['projects']}:${summary['legions']}:${summary['activeRunning']}:${summary['failed']}:${summary['credits']}:${summary['resources']}';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        _cachedBriefing != null &&
        _cachedBriefingSig == sig &&
        now - _cachedBriefingTs < 45000) {
      return _cachedBriefing!;
    }

    String? text;
    if (hasActiveLlm) {
      final compact = _compactState(summary);
      final reply = await _chatCompletion(
        system: '红警参谋长，用3行极简中文输出：1)态势 2)资源/风险 3)建议。禁废话。',
        user: compact,
        maxTokens: 140,
      );
      if (reply != null && reply.trim().isNotEmpty) {
        text = reply.trim();
      }
    }
    text ??= _localBriefing(summary);
    _cachedBriefing = text;
    _cachedBriefingSig = sig;
    _cachedBriefingTs = now;
    return text;
  }

  /// ③ Ultra-fast tiered natural-language order execution.
  /// Runs local 0-token rules FIRST (<1ms), checks permanent order cache, and
  /// escalates to compact LLM ONLY on miss/complex orders with a hard 4s timeout.
  Future<RtsAiOrderOutcome> dispatchNaturalOrder(
    String prompt,
    RtsCommandApi api, {
    bool forceLlm = false,
  }) async {
    await load();
    final sw = Stopwatch()..start();
    final clean = prompt.trim();
    if (clean.isEmpty) {
      return const RtsAiOrderOutcome(
        results: [],
        engine: 'none',
        rawPlan: '',
        latencyMs: 0,
      );
    }

    final key = _normKey(clean);

    // Tier 0: Instant 0-token local parser (unless caller explicitly forces LLM)
    final localCmds = parseLocalNaturalOrder(clean);
    final isLocalHit =
        localCmds.isNotEmpty && !(localCmds.length == 1 && localCmds.first['cmd'] == 'query_state');
    if (isLocalHit && (preferLocalFirst || !hasActiveLlm) && !forceLlm) {
      final results = api.executeBatch(localCmds, source: 'ai');
      return RtsAiOrderOutcome(
        results: results,
        engine: 'local',
        rawPlan: jsonEncode(localCmds),
        latencyMs: sw.elapsedMilliseconds,
      );
    }

    // Tier 1: Permanent cache hit (0 tokens!)
    final cached = _orderCache[key];
    if (cached != null && !forceLlm) {
      final results = api.executeBatch(cached, source: 'ai');
      return RtsAiOrderOutcome(
        results: results,
        engine: 'cache',
        rawPlan: jsonEncode(cached),
        latencyMs: sw.elapsedMilliseconds,
        cacheHit: true,
      );
    }

    // Tier 2: Compact LLM JSON array translation (strict max_tokens & 4s timeout)
    if (hasActiveLlm) {
      final compact = _compactState(api.queryWorldSummary());
      final sys = '红警API编译器。仅输出JSON数组:[{cmd,...}]。Schema:$_compactSchema。状态:$compact';
      final reply = await _chatCompletion(
        system: sys,
        user: clean,
        maxTokens: 180,
      );
      final parsed = _extractJsonArray(reply);
      if (parsed != null && parsed.isNotEmpty) {
        _rememberOrder(key, parsed);
        final results = api.executeBatch(parsed, source: 'ai');
        final estTok = ((sys.length + clean.length + (reply?.length ?? 0)) / 2.2).ceil();
        return RtsAiOrderOutcome(
          results: results,
          engine: isUsingJarvisGateway ? '贾维斯:$activeModelLabel' : activeModelLabel,
          rawPlan: reply ?? jsonEncode(parsed),
          latencyMs: sw.elapsedMilliseconds,
          estimatedTokens: estTok,
        );
      }
    }

    // Instant fallback to local rules (including query_state)
    final results = api.executeBatch(localCmds, source: 'ai');
    return RtsAiOrderOutcome(
      results: results,
      engine: 'local',
      rawPlan: jsonEncode(localCmds),
      latencyMs: sw.elapsedMilliseconds,
    );
  }

  void _rememberOrder(String key, List<Map<String, dynamic>> cmds) {
    _orderCache[key] = cmds;
    while (_orderCache.length > _maxOrderCacheEntries) {
      _orderCache.remove(_orderCache.keys.first);
    }
    SharedPreferences.getInstance().then((prefs) {
      prefs.setString(_orderCacheKey, jsonEncode(_orderCache));
    }).catchError((_) {});
  }

  static String _normKey(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static String _compactState(Map<String, dynamic> s) {
    final p = s['power'] as Map<String, dynamic>? ?? const {};
    return 'proj=${s['projects']} leg=${s['legions']} act=${s['activeRunning']} fail=${s['failed']} '
        'enemies=${s['enemyCount'] ?? 0} shared=${s['sharedFileCount'] ?? 0} '
        'cred=${s['credits']} pwr=${p['produced']}/${p['used']} res=${s['resources']} '
        'st=${s['liveState']}';
  }

  /// Fast deterministic Chinese/English natural-language parser so the
  /// AI Commander works out-of-the-box on the phone even without an API key.
  static List<Map<String, dynamic>> parseLocalNaturalOrder(String input) {
    final lower = input.toLowerCase();
    final cmds = <Map<String, dynamic>>[];

    // Match explicit unit counters first (avoids parsing bare IDs like "101" as counts!)
    final countMatch =
        RegExp(r'(\d+)\s*(?:辆|个|架|艘|座|队|台|只)').firstMatch(input) ??
        RegExp(r'(\d+)\s*(?:tank|destroyer|sub|chopper|drone|unit|infantry|troop)', caseSensitive: false)
            .firstMatch(input);
    final count = countMatch != null
        ? (int.tryParse(countMatch.group(1)!) ?? 1).clamp(1, 8)
        : 1;

    // Formations & global stances
    if (lower.contains('扇形') || lower.contains('防线') || lower.contains('perimeter')) {
      cmds.add({'cmd': 'arrange_formation', 'preset': 'perimeter'});
    } else if (lower.contains('方阵') || lower.contains('检阅') || lower.contains('列队') || lower.contains('parade')) {
      cmds.add({'cmd': 'arrange_formation', 'preset': 'parade'});
    } else if (lower.contains('还原') || lower.contains('重置布局') || lower.contains('reset')) {
      cmds.add({'cmd': 'arrange_formation', 'preset': 'reset'});
    }
    if (lower.contains('停火') || lower.contains('全军待命') || lower.contains('stop')) {
      cmds.add({'cmd': 'stop_unit', 'all': true});
    }

    // Structures
    if (lower.contains('船坞') || lower.contains('naval')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'navalYard'});
    }
    if (lower.contains('实验') || lower.contains('lab')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'battleLab'});
    }
    if (lower.contains('发电') || lower.contains('power')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'powerPlant'});
    }
    if (lower.contains('战车工厂') || lower.contains('factory')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'warFactory'});
    }
    if (lower.contains('精炼') || lower.contains('矿厂')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'refinery'});
    }
    if (lower.contains('兵营') || lower.contains('barracks')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'barracks'});
    }
    if (lower.contains('雷达') || lower.contains('radar')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'radarDome'});
    }
    if (lower.contains('停机坪') || lower.contains('机场') || lower.contains('helipad')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'helipad'});
    }
    if (lower.contains('哨戒炮') || lower.contains('炮台') || lower.contains('turret')) {
      cmds.add({'cmd': 'build_structure', 'kind': 'turret'});
    }
    if (lower.contains('防空') && (lower.contains('阵地') || lower.contains('建') || lower.contains('造'))) {
      cmds.add({'cmd': 'build_structure', 'kind': 'samSite'});
    }

    // Units (Army / Navy / Air / Harvester)
    if (lower.contains('驱逐') || lower.contains('海军') || lower.contains('军舰') || lower.contains('destroyer')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'destroyer', 'count': count});
    }
    if (lower.contains('潜艇') || lower.contains('submarine')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'submarine', 'count': count});
    }
    if (lower.contains('天启') || lower.contains('apocalypse')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'apocalypse', 'count': count});
    } else if (lower.contains('坦克') || lower.contains('犀牛') || lower.contains('tank')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'tank', 'count': count});
    }
    if (lower.contains('火箭') || lower.contains('v3') || lower.contains('炮车')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'artillery', 'count': count});
    }
    if (lower.contains('采矿') || lower.contains('矿车') || lower.contains('harvester')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'harvester', 'count': count});
    }
    if (lower.contains('直升') || lower.contains('空军') || lower.contains('chopper')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'chopper', 'count': count});
    }
    if (lower.contains('无人') || lower.contains('飞行兵') || lower.contains('drone')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'drone', 'count': count});
    }
    if (lower.contains('工程') || lower.contains('engineer')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'engineer', 'count': count});
    }
    if (lower.contains('步兵') || lower.contains('造兵') || lower.contains('infantry')) {
      cmds.add({'cmd': 'train_unit', 'kind': 'infantry', 'count': count});
    }

    // Enemies / Resources / Targets
    if (lower.contains('磁暴堡') || lower.contains('敌方堡垒')) {
      cmds.add({'cmd': 'spawn_enemy', 'kind': 'bunker'});
    } else if (lower.contains('敌军') || lower.contains('突袭') || lower.contains('enemy')) {
      cmds.add({'cmd': 'spawn_enemy', 'kind': 'tank', 'count': count});
    } else if (lower.contains('靶堡') || lower.contains('靶标') || lower.contains('演习靶') || lower.contains('异常目标')) {
      cmds.add({'cmd': 'spawn_resource', 'kind': 'hostileTarget'});
    } else if (lower.contains('金矿') || lower.contains('宝石')) {
      cmds.add({'cmd': 'spawn_resource', 'kind': 'gemFinal'});
    } else if (lower.contains('矿脉') || lower.contains('矿石')) {
      cmds.add({'cmd': 'spawn_resource', 'kind': 'oreIntermediate'});
    }

    if (lower.contains('回放')) {
      cmds.add({'cmd': 'set_session_mode', 'mode': 'replay'});
    } else if (lower.contains('实时')) {
      cmds.add({'cmd': 'set_session_mode', 'mode': 'live'});
    }

    if (cmds.isEmpty) {
      cmds.add({'cmd': 'query_state'});
    }
    return cmds;
  }

  Map<String, dynamic> _localClassify(String raw) {
    final l = raw.toLowerCase();
    if (l.contains('docker') || l.contains('deploy') || l.contains('ssh')) {
      return {'label': '远端部署舰队', 'unitKind': 'destroyer', 'role': '远程部署/容器运维'};
    }
    if (l.contains('curl') || l.contains('http') || l.contains('fetch')) {
      return {'label': '无线电侦察', 'unitKind': 'drone', 'role': '网络请求与接口探测'};
    }
    if (l.contains('python') || l.contains('node') || l.contains('dart')) {
      return {'label': '特种脚本突击', 'unitKind': 'tank', 'role': '脚本运行与自动化任务'};
    }
    return {'label': '战术指令炮火', 'unitKind': 'artillery', 'role': '通用终端命令执行'};
  }

  String _localBriefing(Map<String, dynamic> s) {
    final power = s['power'] as Map<String, dynamic>? ?? const {};
    final low = power['low'] == true;
    final active = (s['activeRunning'] as num?)?.toInt() ?? 0;
    final failed = (s['failed'] as num?)?.toInt() ?? 0;
    final projects = (s['projects'] as num?)?.toInt() ?? 0;
    final legions = (s['legions'] as num?)?.toInt() ?? 0;
    final credits = (s['credits'] as num?)?.toInt() ?? 0;
    final enemies = (s['enemyCount'] as num?)?.toInt() ?? 0;
    final shared = (s['sharedFileCount'] as num?)?.toInt() ?? 0;
    return '1. 态势：当前统一战区共部署 $projects 个项目基地、$legions 个唯一对话军团（共享文件枢纽 $shared 处）；${active > 0 ? "$active 条战线正在激战执行" : "全军处于停火待命状态"}${enemies > 0 ? "，敌军在场 $enemies 个" : ""}。\n'
        '2. 补给与风险：资金 \$$credits，电力 ${power['produced']}/${power['used']}（${low ? "⚠ 低电告警，建议补充发电厂或压缩上下文" : "充沛"}），异常战损 $failed 处。\n'
        '3. 建议：${enemies > 0 || failed > 0 ? "优先集火清理敌军与红色异常堡垒，完成后维修受损建筑。" : "可通过「指挥台」一键扩建海军船坞/造舰，或切换「自由布阵」持久化调整防线。"}';
  }

  Future<String?> _chatCompletion({
    required String system,
    required String user,
    int maxTokens = 160,
  }) async {
    final override = testLlmOverride;
    if (override != null) {
      return override(system, user, maxTokens);
    }
    // Prefer the app's shared Jarvis Gateway (supports Bridge proxy jarvis.infer,
    // DeepSeek thinking-disabled, Ollama, and user-configured keys with zero duplication).
    final gw = attachedGateway;
    if (gw != null && gw.enabled) {
      try {
        final reply = await gw
            .complete(
              system,
              user,
              maxTokens: maxTokens,
              randomness: 0,
            )
            .timeout(const Duration(seconds: 4));
        return reply.trim().isEmpty ? null : reply;
      } catch (_) {
        return null;
      }
    }
    if (!config.isReady) return null;
    try {
      final base = config.baseUrl.trim().replaceAll(RegExp(r'/$'), '');
      final uri = Uri.parse(
        base.endsWith('/chat/completions') ? base : '$base/chat/completions',
      );
      final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 2500);
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${config.apiKey.trim()}');
      req.write(jsonEncode({
        'model': config.model,
        'temperature': 0,
        'max_tokens': maxTokens,
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': user},
        ],
      }));
      final resp = await req.close().timeout(const Duration(seconds: 4));
      final body = await resp.transform(utf8.decoder).join();
      client.close(force: true);
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final j = jsonDecode(body);
      if (j is Map && j['choices'] is List && (j['choices'] as List).isNotEmpty) {
        return j['choices'][0]['message']?['content']?.toString();
      }
    } catch (_) {}
    return null;
  }

  Map<String, dynamic>? _extractJsonObject(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'\{[\s\S]*\}').firstMatch(raw);
    if (m == null) return null;
    try {
      final d = jsonDecode(m.group(0)!);
      return d is Map ? Map<String, dynamic>.from(d) : null;
    } catch (_) {
      return null;
    }
  }

  List<Map<String, dynamic>>? _extractJsonArray(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'\[[\s\S]*\]').firstMatch(raw);
    if (m == null) return null;
    try {
      final d = jsonDecode(m.group(0)!);
      if (d is List) {
        return d
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return null;
  }
}
