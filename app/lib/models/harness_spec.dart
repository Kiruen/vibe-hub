import 'package:flutter/material.dart';

/// Unified Harness Specification for VibeHub.
///
/// Single source of truth for display names, accent colors, composer hints,
/// quota grouping, and capability flags across all harnesses (Codex,
/// Antigravity, T3, ChatGPT, Gemini Web, and dynamically registered future
/// harnesses such as Claude Code, DeepSeek, or WorkBuddy).
class HarnessSpec {
  final String id;
  final String label;
  final String kind; // 'coding-agent' | 'desktop-bridge' | 'web-chat'
  final Color accent;
  final String composerHint;
  final String quotaGroup;
  final bool streaming;
  final bool multiTurn;
  final bool attachments;
  final bool projectScoped;
  final bool handoffIn;
  final bool handoffOut;
  final bool queue;
  final bool rollback;
  final bool fork;
  final bool modelPicker;
  final bool reasoningEffort;
  final bool autoApprove;
  final bool webAuth;

  const HarnessSpec({
    required this.id,
    required this.label,
    required this.kind,
    required this.accent,
    required this.composerHint,
    required this.quotaGroup,
    this.streaming = false,
    this.multiTurn = true,
    this.attachments = false,
    this.projectScoped = false,
    this.handoffIn = false,
    this.handoffOut = false,
    this.queue = false,
    this.rollback = false,
    this.fork = false,
    this.modelPicker = true,
    this.reasoningEffort = false,
    this.autoApprove = false,
    this.webAuth = false,
  });

  bool get isWebChat => kind == 'web-chat';
  bool get supportsLocalCwd => projectScoped;

  factory HarnessSpec.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim().toLowerCase();
    final base = HarnessRegistry.byId(id);
    final caps = json['capabilities'] is Map
        ? Map<String, dynamic>.from(json['capabilities'] as Map)
        : const <String, dynamic>{};
    Color parseAccent(dynamic raw, Color fallback) {
      if (raw is! String) return fallback;
      final cleaned = raw.trim().replaceFirst('#', '');
      if (cleaned.length != 6 && cleaned.length != 8) return fallback;
      final val = int.tryParse(cleaned.length == 6 ? 'FF$cleaned' : cleaned, radix: 16);
      return val != null ? Color(val) : fallback;
    }

    return HarnessSpec(
      id: id.isEmpty ? base.id : id,
      label: (json['label'] as String?)?.trim().isNotEmpty == true
          ? (json['label'] as String).trim()
          : base.label,
      kind: (json['kind'] as String?)?.trim().isNotEmpty == true
          ? (json['kind'] as String).trim()
          : base.kind,
      accent: parseAccent(json['accentColor'], base.accent),
      composerHint: (json['composerHint'] as String?)?.trim().isNotEmpty == true
          ? (json['composerHint'] as String).trim()
          : '回复 ${(json['label'] as String?)?.trim() ?? base.label}',
      quotaGroup: (json['quotaGroup'] as String?)?.trim().isNotEmpty == true
          ? (json['quotaGroup'] as String).trim()
          : base.quotaGroup,
      streaming: caps['streaming'] is bool ? caps['streaming'] as bool : base.streaming,
      multiTurn: caps['multiTurn'] is bool ? caps['multiTurn'] as bool : base.multiTurn,
      attachments: caps['attachments'] is bool ? caps['attachments'] as bool : base.attachments,
      projectScoped: caps['projectScoped'] is bool ? caps['projectScoped'] as bool : base.projectScoped,
      handoffIn: caps['handoffIn'] is bool ? caps['handoffIn'] as bool : base.handoffIn,
      handoffOut: caps['handoffOut'] is bool ? caps['handoffOut'] as bool : base.handoffOut,
      queue: caps['queue'] is bool ? caps['queue'] as bool : base.queue,
      rollback: caps['rollback'] is bool ? caps['rollback'] as bool : base.rollback,
      fork: caps['fork'] is bool ? caps['fork'] as bool : base.fork,
      modelPicker: caps['modelPicker'] is bool ? caps['modelPicker'] as bool : base.modelPicker,
      reasoningEffort: caps['reasoningEffort'] is bool ? caps['reasoningEffort'] as bool : base.reasoningEffort,
      autoApprove: caps['autoApprove'] is bool ? caps['autoApprove'] as bool : base.autoApprove,
      webAuth: caps['webAuth'] is bool ? caps['webAuth'] as bool : base.webAuth,
    );
  }
}

class HarnessRegistry {
  static const HarnessSpec codex = HarnessSpec(
    id: 'codex',
    label: 'Codex',
    kind: 'coding-agent',
    accent: Color(0xFF2563EB),
    composerHint: '回复 Codex',
    quotaGroup: 'codex',
    streaming: true,
    attachments: true,
    projectScoped: true,
    handoffIn: true,
    handoffOut: true,
    queue: true,
    rollback: true,
    fork: true,
    reasoningEffort: true,
    autoApprove: true,
  );

  static const HarnessSpec antigravity = HarnessSpec(
    id: 'antigravity',
    label: 'Antigravity',
    kind: 'coding-agent',
    accent: Color(0xFF0EA5E9),
    composerHint: '回复 Antigravity',
    quotaGroup: 'antigravity',
    streaming: true,
    attachments: false,
    projectScoped: true,
    handoffIn: true,
    handoffOut: true,
    queue: true,
    rollback: true,
    fork: true,
    reasoningEffort: true,
  );

  static const HarnessSpec t3 = HarnessSpec(
    id: 't3',
    label: 'T3',
    kind: 'desktop-bridge',
    accent: Color(0xFF8B5CF6),
    composerHint: '回复 T3',
    quotaGroup: 'antigravity',
    streaming: true,
    attachments: true,
    projectScoped: true,
    handoffOut: true,
    queue: true,
    fork: true,
  );

  static const HarnessSpec chatgpt = HarnessSpec(
    id: 'chatgpt',
    label: 'ChatGPT',
    kind: 'web-chat',
    accent: Color(0xFF10A37F),
    composerHint: '回复 ChatGPT',
    quotaGroup: 'codex',
    reasoningEffort: true,
    webAuth: true,
  );

  static const HarnessSpec geminiCli = HarnessSpec(
    id: 'gemini-cli',
    label: 'Gemini CLI',
    kind: 'coding-agent',
    accent: Color(0xFF34A853),
    composerHint: '回复 Gemini CLI',
    quotaGroup: 'gemini-cli',
    streaming: true,
    attachments: false,
    projectScoped: true,
    handoffIn: true,
    handoffOut: true,
    queue: true,
    rollback: true,
    fork: true,
    autoApprove: true,
  );

  static const HarnessSpec gemini = HarnessSpec(
    id: 'gemini',
    label: 'Gemini',
    kind: 'web-chat',
    accent: Color(0xFF4285F4),
    composerHint: '回复 Gemini',
    quotaGroup: 'gemini-web',
    webAuth: true,
  );

  static const List<HarnessSpec> builtins = [
    codex,
    chatgpt,
    gemini,
    geminiCli,
    antigravity,
    t3,
  ];

  static final Map<String, HarnessSpec> _registry = {
    for (final s in builtins) s.id: s,
  };

  /// Merge dynamic harness descriptors reported by a Bridge host.
  static void registerDynamic(List<dynamic> rawList) {
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final spec = HarnessSpec.fromJson(Map<String, dynamic>.from(raw));
      if (spec.id.isNotEmpty) _registry[spec.id] = spec;
    }
  }

  static List<HarnessSpec> get draftPills => const [
        codex,
        chatgpt,
        gemini,
        geminiCli,
        antigravity,
        t3,
      ];

  static HarnessSpec byId(String? rawId) {
    final id = (rawId ?? '').trim().toLowerCase();
    return _registry[id] ??
        (id.isEmpty
            ? codex
            : HarnessSpec(
                id: id,
                label: id[0].toUpperCase() + id.substring(1),
                kind: 'coding-agent',
                accent: const Color(0xFF64748B),
                composerHint: '回复 ${id[0].toUpperCase() + id.substring(1)}',
                quotaGroup: id,
              ));
  }

  /// Canonical harness classifier shared by Home, Chat, and Stats.
  static HarnessSpec classifyThread({
    required String threadId,
    String? provider,
    String? cwd,
  }) {
    if (threadId.startsWith('t3:')) return t3;
    if (threadId.startsWith('gemini:')) return gemini;
    if (threadId.startsWith('chatgpt:')) return chatgpt;
    final p = (provider ?? '').trim().toLowerCase();
    if (p.isNotEmpty && _registry.containsKey(p)) return _registry[p]!;
    final normCwd = (cwd ?? '').replaceAll('\\', '/').toLowerCase();
    if (normCwd.endsWith('/gemini-chats') || normCwd.contains('/.codex/gemini-chats')) {
      return gemini;
    }
    if (normCwd.endsWith('/chatgpt-chats') || normCwd.contains('/.codex/chatgpt-chats')) {
      return chatgpt;
    }
    return codex;
  }
}
