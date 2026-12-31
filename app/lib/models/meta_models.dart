import 'package:flutter/material.dart';

class ThreadMeta {
  final String? alias;
  final String? note;
  final List<String> tags;
  final bool? pinned;
  final bool hidden;
  final int? lastReadAt;
  final bool forceUnread;
  final bool? hideNonTextItems;
  final String? aiCategory;
  final bool aiCategoryManual;

  const ThreadMeta({
    this.alias,
    this.note,
    this.tags = const [],
    this.pinned,
    this.hidden = false,
    this.lastReadAt,
    this.forceUnread = false,
    this.hideNonTextItems,
    this.aiCategory,
    this.aiCategoryManual = false,
  });

  ThreadMeta copyWith({
    String? alias,
    String? note,
    List<String>? tags,
    bool? pinned,
    bool? hidden,
    int? lastReadAt,
    bool? forceUnread,
    bool? hideNonTextItems,
    String? aiCategory,
    bool? aiCategoryManual,
    bool clearAiCategory = false,
    bool clearAlias = false,
    bool clearNote = false,
    bool clearPinned = false,
    bool clearLastReadAt = false,
    bool clearHideNonTextItems = false,
  }) {
    return ThreadMeta(
      alias: clearAlias ? null : (alias ?? this.alias),
      note: clearNote ? null : (note ?? this.note),
      tags: tags ?? this.tags,
      pinned: clearPinned ? null : (pinned ?? this.pinned),
      hidden: hidden ?? this.hidden,
      lastReadAt: clearLastReadAt ? null : (lastReadAt ?? this.lastReadAt),
      forceUnread: forceUnread ?? this.forceUnread,
      hideNonTextItems: clearHideNonTextItems
          ? null
          : (hideNonTextItems ?? this.hideNonTextItems),
      aiCategory: clearAiCategory ? null : aiCategory ?? this.aiCategory,
      aiCategoryManual: aiCategoryManual ?? this.aiCategoryManual,
    );
  }

  factory ThreadMeta.fromJson(Map<String, dynamic> json) {
    final rawLastRead = json['lastReadAt'];
    return ThreadMeta(
      alias: json['alias']?.toString(),
      note: json['note']?.toString(),
      tags: (json['tags'] is List ? json['tags'] as List : const [])
          .map((e) => e.toString())
          .where((s) => s.isNotEmpty)
          .toList(),
      pinned: json['pinned'] is bool ? json['pinned'] as bool : null,
      hidden: json['hidden'] == true,
      lastReadAt: (rawLastRead is num && rawLastRead.isFinite)
          ? rawLastRead.toInt()
          : null,
      forceUnread: json['forceUnread'] == true,
      hideNonTextItems: json['hideNonTextItems'] is bool
          ? json['hideNonTextItems'] as bool
          : null,
      aiCategory:
          json['aiCategory'] is String &&
              (json['aiCategory'] as String).trim().isNotEmpty
          ? (json['aiCategory'] as String).trim()
          : null,
      aiCategoryManual: json['aiCategoryManual'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    if (alias != null && alias!.isNotEmpty) 'alias': alias,
    if (note != null && note!.isNotEmpty) 'note': note,
    if (tags.isNotEmpty) 'tags': tags,
    if (pinned != null) 'pinned': pinned,
    if (hidden) 'hidden': true,
    if (lastReadAt != null) 'lastReadAt': lastReadAt,
    if (forceUnread) 'forceUnread': true,
    if (hideNonTextItems != null) 'hideNonTextItems': hideNonTextItems,
    if (aiCategory != null) 'aiCategory': aiCategory,
    if (aiCategoryManual) 'aiCategoryManual': true,
  };
}

class ProjectMeta {
  final String? alias;
  final String? note;
  final List<String> tags;
  final bool? pinned;

  const ProjectMeta({this.alias, this.note, this.tags = const [], this.pinned});

  ProjectMeta copyWith({
    String? alias,
    String? note,
    List<String>? tags,
    bool? pinned,
    bool clearAlias = false,
    bool clearNote = false,
    bool clearPinned = false,
  }) {
    return ProjectMeta(
      alias: clearAlias ? null : (alias ?? this.alias),
      note: clearNote ? null : (note ?? this.note),
      tags: tags ?? this.tags,
      pinned: clearPinned ? null : (pinned ?? this.pinned),
    );
  }

  factory ProjectMeta.fromJson(Map<String, dynamic> json) {
    return ProjectMeta(
      alias: json['alias']?.toString(),
      note: json['note']?.toString(),
      tags: (json['tags'] is List ? json['tags'] as List : const [])
          .map((e) => e.toString())
          .where((s) => s.isNotEmpty)
          .toList(),
      pinned: json['pinned'] is bool ? json['pinned'] as bool : null,
    );
  }

  Map<String, dynamic> toJson() => {
    if (alias != null && alias!.isNotEmpty) 'alias': alias,
    if (note != null && note!.isNotEmpty) 'note': note,
    if (tags.isNotEmpty) 'tags': tags,
    if (pinned != null) 'pinned': pinned,
  };
}

class HostMeta {
  final String? alias;
  final String? colorHex;

  const HostMeta({this.alias, this.colorHex});

  factory HostMeta.fromJson(Map<String, dynamic> json) {
    return HostMeta(
      alias: json['alias']?.toString(),
      colorHex: json['color']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (alias != null && alias!.isNotEmpty) 'alias': alias,
    if (colorHex != null && colorHex!.isNotEmpty) 'color': colorHex,
  };
}

const List<Color> kHostPalette = [
  Color(0xFF34D399), // emerald (126)
  Color(0xFFA78BFA), // violet (168)
  Color(0xFF38BDF8), // sky
  Color(0xFFFBBF24), // amber
  Color(0xFFFB7185), // rose
  Color(0xFF2DD4BF), // teal
];

Color parseHexColor(String? hex, String fallbackKey) {
  if (hex != null && hex.startsWith('#') && hex.length == 7) {
    final val = int.tryParse(hex.substring(1), radix: 16);
    if (val != null) return Color(0xFF000000 | val);
  }
  final lower = fallbackKey.toLowerCase();
  if (lower.contains('siubtc') || lower.contains('126')) return kHostPalette[0];
  if (lower.contains('kiruen') || lower.contains('168')) return kHostPalette[1];
  final idx = fallbackKey.hashCode.abs() % kHostPalette.length;
  return kHostPalette[idx];
}

String defaultHostShortName(String hostId, String hostName) {
  final lower = hostId.toLowerCase();
  if (lower.contains('siubtc')) return '126';
  if (lower.contains('kiruen')) return '168';
  final runes = hostName.runes;
  return runes.length > 10
      ? '${String.fromCharCodes(runes.take(9))}…'
      : hostName;
}
