import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class QuickCommand {
  final String id;
  final String title;
  final String content;
  final String category;
  final int createdAt;
  final int updatedAt;
  final int useCount;
  final int lastUsedAt;

  const QuickCommand({
    required this.id,
    required this.title,
    required this.content,
    this.category = '通用',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.useCount = 0,
    this.lastUsedAt = 0,
  });

  QuickCommand copyWith({
    String? title,
    String? content,
    String? category,
    int? updatedAt,
    int? useCount,
    int? lastUsedAt,
  }) {
    return QuickCommand(
      id: id,
      title: title ?? this.title,
      content: content ?? this.content,
      category: category ?? this.category,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      useCount: useCount ?? this.useCount,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'content': content,
        'category': category,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'useCount': useCount,
        'lastUsedAt': lastUsedAt,
      };

  factory QuickCommand.fromJson(Map<String, dynamic> json) {
    return QuickCommand(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      category: ((json['category'] ?? '').toString().trim().isEmpty)
          ? '通用'
          : (json['category'] ?? '通用').toString().trim(),
      createdAt: (json['createdAt'] is num) ? (json['createdAt'] as num).toInt() : 0,
      updatedAt: (json['updatedAt'] is num) ? (json['updatedAt'] as num).toInt() : 0,
      useCount: (json['useCount'] is num) ? (json['useCount'] as num).toInt() : 0,
      lastUsedAt: (json['lastUsedAt'] is num) ? (json['lastUsedAt'] as num).toInt() : 0,
    );
  }
}

class QuickCommandsStore extends ChangeNotifier {
  QuickCommandsStore._();
  static final QuickCommandsStore shared = QuickCommandsStore._();

  static const _kStorageKey = 'vibe_hub_quick_commands_v1';
  static const _kInitKey = 'vibe_hub_quick_commands_init_v1';

  List<QuickCommand> _items = [];
  bool _loaded = false;
  Future<void>? _loadingFuture;

  List<QuickCommand> get items => List.unmodifiable(_items);
  bool get isLoaded => _loaded;

  List<String> get categories {
    final seen = <String>{'通用'};
    for (final item in _items) {
      final c = item.category.trim();
      if (c.isNotEmpty) seen.add(c);
    }
    return seen.toList();
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadingFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final initialized = prefs.getBool(_kInitKey) ?? false;
      final raw = prefs.getString(_kStorageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _items = decoded
              .whereType<Map>()
              .map((e) => QuickCommand.fromJson(Map<String, dynamic>.from(e)))
              .where((e) => e.id.isNotEmpty && e.content.trim().isNotEmpty)
              .toList();
        }
      } else if (!initialized) {
        final now = DateTime.now().millisecondsSinceEpoch;
        _items = [
          QuickCommand(
            id: 'qc-handoff',
            title: 'Handoff 交接摘要',
            content:
                '请帮我生成一份精简的 Handoff 上下文交接摘要（当前目标、已完成改动、关键文件路径、未完成事项与下一步建议），方便我在新对话无缝继续。',
            category: '工作流',
            createdAt: now,
            updatedAt: now,
          ),
          QuickCommand(
            id: 'qc-summary',
            title: '总结当前进展',
            content: '请用简洁要点总结目前已完成的内容、遇到的问题以及下一步计划。',
            category: '通用',
            createdAt: now,
            updatedAt: now,
          ),
          QuickCommand(
            id: 'qc-verify',
            title: '检查并跑测试',
            content: '请检查本次改动涉及的所有边界情况，运行相关测试与静态检查，并汇报结果。',
            category: '开发',
            createdAt: now,
            updatedAt: now,
          ),
        ];
        await prefs.setBool(_kInitKey, true);
        await _persist(prefs);
      }
      _loaded = true;
      notifyListeners();
    } catch (_) {
      _loaded = true;
      _loadingFuture = null;
    }
  }

  Future<void> _persist([SharedPreferences? prefs]) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    await p.setBool(_kInitKey, true);
    await p.setString(
      _kStorageKey,
      jsonEncode(_items.map((e) => e.toJson()).toList()),
    );
  }

  static String deriveTitle(String content) {
    final cleaned = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return '快捷指令';
    return cleaned.length <= 20 ? cleaned : '${cleaned.substring(0, 20)}…';
  }

  Future<QuickCommand?> add({
    required String content,
    String? title,
    String category = '通用',
  }) async {
    await ensureLoaded();
    final trimmed = content.trim();
    if (trimmed.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final item = QuickCommand(
      id: 'qc-$now-${_items.length}',
      title: (title?.trim().isNotEmpty == true)
          ? title!.trim()
          : deriveTitle(trimmed),
      content: trimmed,
      category: category.trim().isEmpty ? '通用' : category.trim(),
      createdAt: now,
      updatedAt: now,
    );
    _items = [item, ..._items];
    notifyListeners();
    await _persist();
    return item;
  }

  Future<void> update(
    String id, {
    required String title,
    required String content,
    String category = '通用',
  }) async {
    await ensureLoaded();
    final trimmed = content.trim();
    if (trimmed.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = <QuickCommand>[];
    for (final item in _items) {
      if (item.id == id) {
        next.add(item.copyWith(
          title: title.trim().isEmpty ? deriveTitle(trimmed) : title.trim(),
          content: trimmed,
          category: category.trim().isEmpty ? '通用' : category.trim(),
          updatedAt: now,
        ));
      } else {
        next.add(item);
      }
    }
    _items = next;
    notifyListeners();
    await _persist();
  }

  Future<void> remove(String id) async {
    await ensureLoaded();
    _items = _items.where((e) => e.id != id).toList();
    notifyListeners();
    await _persist();
  }

  Future<void> recordUse(String id) async {
    await ensureLoaded();
    final now = DateTime.now().millisecondsSinceEpoch;
    _items = _items
        .map((e) => e.id == id
            ? e.copyWith(useCount: e.useCount + 1, lastUsedAt: now)
            : e)
        .toList();
    notifyListeners();
    await _persist();
  }

  Future<void> reorder(int oldIndex, int newIndex) async {
    await ensureLoaded();
    if (oldIndex < 0 || oldIndex >= _items.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (newIndex < 0 || newIndex >= _items.length) return;
    final list = List<QuickCommand>.from(_items);
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    _items = list;
    notifyListeners();
    await _persist();
  }

  String exportJson() =>
      const JsonEncoder.withIndent('  ').convert(_items.map((e) => e.toJson()).toList());

  Future<int> importJson(String raw) async {
    await ensureLoaded();
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('JSON 格式应为数组');
    }
    final existingContents = _items.map((e) => e.content.trim()).toSet();
    final added = <QuickCommand>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < decoded.length; i++) {
      final entry = decoded[i];
      if (entry is! Map) continue;
      final cmd = QuickCommand.fromJson(Map<String, dynamic>.from(entry));
      final trimmed = cmd.content.trim();
      if (trimmed.isEmpty || existingContents.contains(trimmed)) continue;
      existingContents.add(trimmed);
      added.add(QuickCommand(
        id: 'qc-imp-$now-$i',
        title: cmd.title.trim().isEmpty ? deriveTitle(trimmed) : cmd.title.trim(),
        content: trimmed,
        category: cmd.category,
        createdAt: cmd.createdAt > 0 ? cmd.createdAt : now,
        updatedAt: now,
        useCount: cmd.useCount,
        lastUsedAt: cmd.lastUsedAt,
      ));
    }
    if (added.isNotEmpty) {
      _items = [...added, ..._items];
      notifyListeners();
      await _persist();
    }
    return added.length;
  }
}
