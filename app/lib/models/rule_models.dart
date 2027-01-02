import 'dart:convert';
import 'codex_models.dart';

int _safeRuleInt(dynamic v, [int fallback = 0]) =>
    (v is num && v.isFinite) ? v.toInt() : fallback;

int? _safeRuleNullableInt(dynamic v) =>
    (v is num && v.isFinite) ? v.toInt() : null;

class RuleCategoryDef {
  final String id;
  final String label;
  final String icon;

  const RuleCategoryDef({
    required this.id,
    required this.label,
    required this.icon,
  });

  factory RuleCategoryDef.fromJson(Map<String, dynamic> json) =>
      RuleCategoryDef(
        id: (json['id'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        icon: (json['icon'] ?? '').toString(),
      );
}

class RuleTriggerDef {
  final String type;
  final String category;
  final String label;
  final String description;
  final List<String> scopes;
  final String mode;
  final bool supportsQuotaPreset;
  final Map<String, dynamic> defaultConfig;

  const RuleTriggerDef({
    required this.type,
    required this.category,
    required this.label,
    required this.description,
    required this.scopes,
    required this.mode,
    required this.supportsQuotaPreset,
    required this.defaultConfig,
  });

  factory RuleTriggerDef.fromJson(Map<String, dynamic> json) => RuleTriggerDef(
        type: (json['type'] ?? '').toString(),
        category: (json['category'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        scopes: (json['scopes'] is List ? json['scopes'] as List : const [])
            .map((e) => e.toString())
            .toList(),
        mode: (json['mode'] ?? 'poll').toString(),
        supportsQuotaPreset: json['supportsQuotaPreset'] == true,
        defaultConfig: json['defaultConfig'] is Map
            ? Map<String, dynamic>.from(json['defaultConfig'] as Map)
            : const {},
      );
}

class RuleActionDef {
  final String type;
  final String category;
  final String label;
  final String description;
  final Map<String, dynamic> defaultConfig;

  const RuleActionDef({
    required this.type,
    required this.category,
    required this.label,
    required this.description,
    required this.defaultConfig,
  });

  factory RuleActionDef.fromJson(Map<String, dynamic> json) => RuleActionDef(
        type: (json['type'] ?? '').toString(),
        category: (json['category'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        defaultConfig: json['defaultConfig'] is Map
            ? Map<String, dynamic>.from(json['defaultConfig'] as Map)
            : const {},
      );
}

class RuleRecipe {
  final String id;
  final String name;
  final String description;
  final String scope;
  final Map<String, dynamic> trigger;
  final List<Map<String, dynamic>> actions;
  final bool oneShot;

  const RuleRecipe({
    required this.id,
    required this.name,
    required this.description,
    required this.scope,
    required this.trigger,
    required this.actions,
    required this.oneShot,
  });

  factory RuleRecipe.fromJson(Map<String, dynamic> json) => RuleRecipe(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        scope: (json['scope'] ?? 'both').toString(),
        trigger: json['trigger'] is Map
            ? Map<String, dynamic>.from(json['trigger'] as Map)
            : const {},
        actions: (json['actions'] is List ? json['actions'] as List : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        oneShot: json['oneShot'] == true,
      );
}

class RuleCatalogMeta {
  final String hostId;
  final String hostName;
  final List<RuleCategoryDef> triggerCategories;
  final List<RuleCategoryDef> actionCategories;
  final List<RuleTriggerDef> triggers;
  final List<RuleActionDef> actions;
  final List<RuleRecipe> recipes;
  final Map<String, dynamic> config;
  final bool llmAvailable;
  final bool capclipConfigured;
  final int ruleCount;
  final int enabledCount;

  const RuleCatalogMeta({
    required this.hostId,
    required this.hostName,
    required this.triggerCategories,
    required this.actionCategories,
    required this.triggers,
    required this.actions,
    required this.recipes,
    required this.config,
    required this.llmAvailable,
    required this.capclipConfigured,
    required this.ruleCount,
    required this.enabledCount,
  });

  factory RuleCatalogMeta.fromJson(Map<String, dynamic> json) =>
      RuleCatalogMeta(
        hostId: (json['hostId'] ?? '').toString(),
        hostName: (json['hostName'] ?? '').toString(),
        triggerCategories: (json['triggerCategories'] is List
                ? json['triggerCategories'] as List
                : const [])
            .whereType<Map>()
            .map((e) => RuleCategoryDef.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        actionCategories: (json['actionCategories'] is List
                ? json['actionCategories'] as List
                : const [])
            .whereType<Map>()
            .map((e) => RuleCategoryDef.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        triggers: (json['triggers'] is List ? json['triggers'] as List : const [])
            .whereType<Map>()
            .map((e) => RuleTriggerDef.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        actions: (json['actions'] is List ? json['actions'] as List : const [])
            .whereType<Map>()
            .map((e) => RuleActionDef.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        recipes: (json['recipes'] is List ? json['recipes'] as List : const [])
            .whereType<Map>()
            .map((e) => RuleRecipe.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        config: json['config'] is Map
            ? Map<String, dynamic>.from(json['config'] as Map)
            : const {},
        llmAvailable: json['llmAvailable'] == true,
        capclipConfigured: json['capclipConfigured'] == true,
        ruleCount: _safeRuleInt(json['ruleCount']),
        enabledCount: _safeRuleInt(json['enabledCount']),
      );

  RuleTriggerDef? findTrigger(String type) {
    for (final t in triggers) {
      if (t.type == type) return t;
    }
    return null;
  }

  RuleActionDef? findAction(String type) {
    for (final a in actions) {
      if (a.type == type) return a;
    }
    return null;
  }
}

class AutomationRule {
  final String id;
  final String name;
  final String description;
  final String scope; // global | thread
  final String threadId;
  final String cwd;
  final bool enabled;
  final bool oneShot;
  final bool dryRun;
  final String origin;
  final String conditionMode;
  final Map<String, dynamic> trigger;
  final List<Map<String, dynamic>> actions;
  final String draftText;
  final int attachmentCount;
  final int cooldownSeconds;
  final int maxRuns;
  final int runCount;
  final String lastStatus;
  final String lastError;
  final int? lastTriggeredAtMs;
  final int createdAtMs;
  final Map<String, dynamic> runtime;

  const AutomationRule({
    required this.id,
    required this.name,
    required this.description,
    required this.scope,
    required this.threadId,
    required this.cwd,
    required this.enabled,
    required this.oneShot,
    required this.dryRun,
    required this.origin,
    required this.conditionMode,
    required this.trigger,
    required this.actions,
    required this.draftText,
    required this.attachmentCount,
    required this.cooldownSeconds,
    required this.maxRuns,
    required this.runCount,
    required this.lastStatus,
    required this.lastError,
    required this.lastTriggeredAtMs,
    required this.createdAtMs,
    this.runtime = const {},
  });

  factory AutomationRule.fromJson(Map<String, dynamic> json) => AutomationRule(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '未命名规则').toString(),
        description: (json['description'] ?? '').toString(),
        scope: (json['scope'] ?? 'global').toString(),
        threadId: (json['threadId'] ?? '').toString(),
        cwd: (json['cwd'] ?? '').toString(),
        enabled: json['enabled'] is bool ? json['enabled'] as bool : false,
        oneShot: json['oneShot'] == true,
        dryRun: json['dryRun'] == true,
        origin: (json['origin'] ?? '').toString(),
        conditionMode: (json['conditionMode'] ?? 'all').toString(),
        trigger: json['trigger'] is Map
            ? Map<String, dynamic>.from(json['trigger'] as Map)
            : const {},
        actions: (json['actions'] is List ? json['actions'] as List : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        draftText: (json['draftText'] ?? '').toString(),
        attachmentCount: _safeRuleInt(json['attachmentCount']),
        cooldownSeconds: _safeRuleInt(json['cooldownSeconds']),
        maxRuns: _safeRuleInt(json['maxRuns']),
        runCount: _safeRuleInt(json['runCount']),
        lastStatus: (json['lastStatus'] ?? 'idle').toString(),
        lastError: (json['lastError'] ?? '').toString(),
        lastTriggeredAtMs: _safeRuleNullableInt(json['lastTriggeredAtMs']),
        createdAtMs: _safeRuleInt(json['createdAtMs']),
        runtime: json['runtime'] is Map
            ? Map<String, dynamic>.from(json['runtime'] as Map)
            : const {},
      );

  String get triggerType => (trigger['type'] ?? '').toString();

  /// Estimated next scheduled fire time (ms since epoch) for countdown UX.
  int? get nextTriggerAtMs {
    final cfg = trigger['config'] is Map
        ? Map<String, dynamic>.from(trigger['config'] as Map)
        : const <String, dynamic>{};
    final bufferMs = _safeRuleInt(cfg['bufferSeconds']) * 1000;
    switch (triggerType) {
      case 'time.at':
        final runAt = _safeRuleNullableInt(cfg['runAt']);
        return runAt != null && runAt > 0 ? runAt + bufferMs : null;
      case 'time.delay':
        final target = _safeRuleNullableInt(cfg['targetAtMs']);
        if (target != null && target > 0) return target;
        final delaySec = _safeRuleInt(cfg['delaySeconds'], 60);
        return createdAtMs > 0 ? createdAtMs + delaySec * 1000 : null;
      case 'quota.primary_reset':
        final reset = _safeRuleNullableInt(runtime['lastResetPrimaryMs']);
        return reset != null && reset > 0 ? reset + bufferMs : null;
      case 'quota.secondary_reset':
        final reset = _safeRuleNullableInt(runtime['lastResetSecondaryMs']);
        return reset != null && reset > 0 ? reset + bufferMs : null;
      default:
        return null;
    }
  }
}

class RuleLogEntry {
  final String id;
  final String ruleId;
  final String ruleName;
  final String reason;
  final bool dryRun;
  final bool ok;
  final String error;
  final int ts;
  final String isoTime;

  const RuleLogEntry({
    required this.id,
    required this.ruleId,
    required this.ruleName,
    required this.reason,
    required this.dryRun,
    required this.ok,
    required this.error,
    required this.ts,
    required this.isoTime,
  });

  factory RuleLogEntry.fromJson(Map<String, dynamic> json) => RuleLogEntry(
        id: (json['id'] ?? '').toString(),
        ruleId: (json['ruleId'] ?? '').toString(),
        ruleName: (json['ruleName'] ?? '').toString(),
        reason: (json['reason'] ?? '').toString(),
        dryRun: json['dryRun'] == true,
        ok: json['ok'] == true,
        error: (json['error'] ?? '').toString(),
        ts: _safeRuleInt(json['ts']),
        isoTime: (json['isoTime'] ?? '').toString(),
      );
}

class QuotaResetOption {
  final String id;
  final String label;
  final int resetAtMs;
  final String resetIso;
  final int suggestedAtMs;
  final String suggestedIso;
  final int remainingSeconds;
  final int bufferSeconds;
  final num? usedPct;

  const QuotaResetOption({
    required this.id,
    required this.label,
    required this.resetAtMs,
    required this.resetIso,
    required this.suggestedAtMs,
    required this.suggestedIso,
    required this.remainingSeconds,
    required this.bufferSeconds,
    required this.usedPct,
  });

  factory QuotaResetOption.fromJson(Map<String, dynamic> json) =>
      QuotaResetOption(
        id: (json['id'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        resetAtMs: _safeRuleInt(json['resetAtMs']),
        resetIso: (json['resetIso'] ?? '').toString(),
        suggestedAtMs: _safeRuleInt(json['suggestedAtMs']),
        suggestedIso: (json['suggestedIso'] ?? '').toString(),
        remainingSeconds: _safeRuleInt(json['remainingSeconds']),
        bufferSeconds: _safeRuleInt(json['bufferSeconds']),
        usedPct: (json['usedPct'] is num && (json['usedPct'] as num).isFinite)
            ? json['usedPct'] as num
            : null,
      );
}

List<Map<String, dynamic>> encodePendingAttachmentsForRule(
  List<PendingAttachment> attachments,
) {
  return attachments
      .map(
        (a) => {
          'kind': a.kind,
          'name': a.name,
          'mime': a.mime,
          'dataBase64': base64Encode(a.bytes),
        },
      )
      .toList();
}
