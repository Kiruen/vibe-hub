enum ConnectionMode {
  auto,
  direct,
  relay;

  String get label {
    switch (this) {
      case ConnectionMode.auto:
        return '自动';
      case ConnectionMode.direct:
        return '直连';
      case ConnectionMode.relay:
        return '中转';
    }
  }

  static ConnectionMode fromString(String? value) {
    switch (value) {
      case 'direct':
        return ConnectionMode.direct;
      case 'relay':
        return ConnectionMode.relay;
      default:
        return ConnectionMode.auto;
    }
  }
}

enum ActiveTransport {
  disconnected,
  connecting,
  direct,
  relay,
}

int _safeFiniteInt(dynamic v, [int fallback = 0]) =>
    (v is num && v.isFinite) ? v.toInt() : fallback;

class CodexProject {
  final String id;
  final String name;
  final String path;
  final bool pinned;
  final int order;

  const CodexProject({
    required this.id,
    required this.name,
    required this.path,
    this.pinned = false,
    this.order = 9999,
  });

  factory CodexProject.fromJson(Map<String, dynamic> json) {
    return CodexProject(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      path: (json['path'] ?? '').toString(),
      pinned: json['pinned'] == true,
      order: _safeFiniteInt(json['order'], 9999),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'path': path,
        'pinned': pinned,
        'order': order,
      };
}

class BranchOrigin {
  final String threadId;
  final String title;
  final String? itemId;
  final String? runId;

  const BranchOrigin({
    required this.threadId,
    required this.title,
    this.itemId,
    this.runId,
  });

  static BranchOrigin? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final threadId = (raw['threadId'] ?? '').toString().trim();
    if (threadId.isEmpty) return null;
    final title = (raw['title'] ?? '原对话').toString().trim();
    return BranchOrigin(
      threadId: threadId,
      title: title.isEmpty ? '原对话' : title,
      itemId: raw['itemId']?.toString(),
      runId: raw['runId']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'threadId': threadId,
        'title': title,
        if (itemId != null && itemId!.isNotEmpty) 'itemId': itemId,
        if (runId != null && runId!.isNotEmpty) 'runId': runId,
      };
}

class CodexThread {
  final String id;
  final List<String> nativeThreadIds;
  final String hostId;
  final String title;
  final String preview;
  final String cwd;
  final String? projectId;
  final bool pinned;
  final String status; // active, idle, archived
  final int? activeSince; // unix seconds when current active run started
  final int updatedAt; // unix seconds
  final int createdAt; // unix seconds
  final String provider;
  final BranchOrigin? forkedFrom;

  const CodexThread({
    required this.id,
    this.nativeThreadIds = const [],
    required this.hostId,
    required this.title,
    required this.preview,
    required this.cwd,
    required this.projectId,
    required this.pinned,
    required this.status,
    this.activeSince,
    required this.updatedAt,
    required this.createdAt,
    this.provider = '',
    this.forkedFrom,
  });

  bool get isActive => status == 'active';
  bool get isArchived => status == 'archived';

  DateTime get updatedDateTime {
    final ms = updatedAt > 1000000000000 ? updatedAt : updatedAt * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  CodexThread copyWith({
    String? id,
    List<String>? nativeThreadIds,
    String? hostId,
    String? cwd,
    String? projectId,
    bool clearProjectId = false,
    String? title,
    String? preview,
    String? status,
    int? activeSince,
    bool clearActiveSince = false,
    int? updatedAt,
    bool? pinned,
    String? provider,
    BranchOrigin? forkedFrom,
  }) {
    return CodexThread(
      id: id ?? this.id,
      nativeThreadIds: nativeThreadIds ?? this.nativeThreadIds,
      hostId: hostId ?? this.hostId,
      title: title ?? this.title,
      preview: preview ?? this.preview,
      cwd: cwd ?? this.cwd,
      projectId: clearProjectId ? null : (projectId ?? this.projectId),
      pinned: pinned ?? this.pinned,
      status: status ?? this.status,
      activeSince: clearActiveSince ? null : (activeSince ?? this.activeSince),
      updatedAt: updatedAt ?? this.updatedAt,
      createdAt: createdAt,
      provider: provider ?? this.provider,
      forkedFrom: forkedFrom ?? this.forkedFrom,
    );
  }

  factory CodexThread.fromJson(Map<String, dynamic> json, [String fallbackHostId = '']) {
    final rawActiveSince = json['activeSince'];
    final rawProjectId = json['projectId']?.toString().trim();
    return CodexThread(
      id: (json['id'] ?? '').toString(),
      nativeThreadIds: json['nativeThreadIds'] is List
          ? (json['nativeThreadIds'] as List).whereType<String>().toList()
          : const [],
      hostId: (json['hostId'] ?? fallbackHostId).toString(),
      title: (json['title'] ?? '未命名会话').toString(),
      preview: (json['preview'] ?? '').toString(),
      cwd: (json['cwd'] ?? '').toString(),
      projectId: (rawProjectId == null || rawProjectId.isEmpty) ? null : rawProjectId,
      pinned: json['pinned'] == true,
      status: (json['status'] ?? 'idle').toString(),
      activeSince: (rawActiveSince is num && rawActiveSince.isFinite && rawActiveSince > 0)
          ? rawActiveSince.toInt()
          : null,
      updatedAt: _safeFiniteInt(json['updatedAt']),
      createdAt: _safeFiniteInt(json['createdAt']),
      provider: (json['provider'] ?? '').toString(),
      forkedFrom: BranchOrigin.fromJson(json['forkedFrom']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (nativeThreadIds.isNotEmpty) 'nativeThreadIds': nativeThreadIds,
        'hostId': hostId,
        'title': title,
        'preview': preview,
        'cwd': cwd,
        'projectId': projectId,
        'pinned': pinned,
        'status': status,
        if (activeSince != null) 'activeSince': activeSince,
        'updatedAt': updatedAt,
        'createdAt': createdAt,
        if (provider.isNotEmpty) 'provider': provider,
        if (forkedFrom != null) 'forkedFrom': forkedFrom!.toJson(),
      };
}

class CodexHost {
  final String id;
  final String name;
  final bool online;
  final bool chatgptLoggedIn;
  final bool geminiConfigured;
  final String defaultModel;
  final String defaultReasoningEffort;
  final int messageCount;
  final int charCount;
  final List<CodexProject> projects;
  final Map<String, CodexThread> threads;

  CodexHost({
    required this.id,
    required this.name,
    required this.online,
    this.chatgptLoggedIn = false,
    this.geminiConfigured = false,
    this.defaultModel = '',
    this.defaultReasoningEffort = '',
    this.messageCount = 0,
    this.charCount = 0,
    required this.projects,
    required this.threads,
  });

  factory CodexHost.fromJson(Map<String, dynamic> json) {
    final hostId = (json['id'] ?? '').toString();
    final projects = (json['projects'] is List ? json['projects'] as List : const [])
        .whereType<Map>()
        .map((e) => CodexProject.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final threads = <String, CodexThread>{};
    for (final raw in (json['threads'] is List ? json['threads'] as List : const [])) {
      if (raw is Map) {
        final t = CodexThread.fromJson(Map<String, dynamic>.from(raw), hostId);
        if (t.id.isNotEmpty) threads[t.id] = t;
      }
    }
    final rawMsgCount = json['totalMessages'] ?? json['messages'] ?? json['messageCount'];
    final rawCharCount = json['totalChars'] ?? json['chars'] ?? json['charCount'];
    return CodexHost(
      id: hostId,
      name: (json['name'] ?? hostId).toString(),
      online: json['online'] == true,
      chatgptLoggedIn: json['chatgptLoggedIn'] == true,
      geminiConfigured: json['geminiConfigured'] == true,
      defaultModel: (json['defaultModel'] ?? '').toString(),
      defaultReasoningEffort: (json['defaultReasoningEffort'] ?? '').toString(),
      messageCount: (rawMsgCount is num && rawMsgCount.isFinite) ? rawMsgCount.toInt() : 0,
      charCount: (rawCharCount is num && rawCharCount.isFinite) ? rawCharCount.toInt() : 0,
      projects: projects,
      threads: threads,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'online': online,
        'chatgptLoggedIn': chatgptLoggedIn,
        'geminiConfigured': geminiConfigured,
        'defaultModel': defaultModel,
        'defaultReasoningEffort': defaultReasoningEffort,
        'totalMessages': messageCount,
        'totalChars': charCount,
        'projects': projects.map((p) => p.toJson()).toList(),
        'threads': threads.values.map((t) => t.toJson()).toList(),
      };
}

class ChatAttachment {
  final String kind; // image, file
  final String name;
  final String? path;
  final String? url;
  final String? mime;
  final List<int>? localBytes;

  const ChatAttachment({
    required this.kind,
    required this.name,
    this.path,
    this.url,
    this.mime,
    this.localBytes,
  });

  bool get isImage => kind == 'image';

  factory ChatAttachment.fromJson(Map<String, dynamic> json) {
    return ChatAttachment(
      kind: (json['kind'] ?? 'file').toString(),
      name: (json['name'] ?? 'attachment').toString(),
      path: json['path']?.toString(),
      url: json['url']?.toString(),
      mime: json['mime']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'name': name,
        if (path != null) 'path': path,
        if (url != null) 'url': url,
        if (mime != null) 'mime': mime,
      };
}

class PendingAttachment {
  final String kind; // image, file
  final String name;
  final String mime;
  final List<int> bytes;

  const PendingAttachment({
    required this.kind,
    required this.name,
    required this.mime,
    required this.bytes,
  });

  bool get isImage => kind == 'image';
}

class PromptRequest {
  final String id;
  final String method;
  final Map<String, dynamic> params;

  const PromptRequest({
    required this.id,
    required this.method,
    required this.params,
  });

  factory PromptRequest.fromJson(Map<String, dynamic> json) {
    return PromptRequest(
      id: (json['id'] ?? '').toString(),
      method: (json['method'] ?? '').toString(),
      params: json['params'] is Map
          ? Map<String, dynamic>.from(json['params'] as Map)
          : const {},
    );
  }
}

class FileDiffEntry {
  final String path;
  final String name;
  final int additions;
  final int deletions;
  final String diff;

  const FileDiffEntry({
    required this.path,
    required this.name,
    required this.additions,
    required this.deletions,
    required this.diff,
  });

  factory FileDiffEntry.fromJson(Map<String, dynamic> json) {
    final p = (json['path'] ?? '').toString();
    final trimmedPath = p.replaceAll(RegExp(r'[\\/]+$'), '');
    final fallbackName = trimmedPath.isEmpty
        ? p
        : trimmedPath.split(RegExp(r'[\\/]')).last;
    final rawName = json['name']?.toString().trim() ?? '';
    return FileDiffEntry(
      path: p,
      name: rawName.isNotEmpty ? rawName : fallbackName,
      additions: _safeFiniteInt(json['additions']),
      deletions: _safeFiniteInt(json['deletions']),
      diff: (json['diff'] ?? '').toString(),
    );
  }
}

class ChatItem {
  final String id;
  final String kind; // user, assistant, plan, reasoning, tool, system
  final String text;
  final String? title;
  final String? detail;
  final String status; // streaming, completed, failed
  final List<ChatAttachment> attachments;
  final List<String> annotations;
  final List<FileDiffEntry> changes;
  final int createdAt;
  final String? clientId;

  const ChatItem({
    required this.id,
    required this.kind,
    required this.text,
    this.title,
    this.detail,
    required this.status,
    this.attachments = const [],
    this.annotations = const [],
    this.changes = const [],
    this.createdAt = 0,
    this.clientId,
  });

  bool get isStreaming => status == 'streaming';

  ChatItem copyWith({
    String? id,
    String? text,
    String? title,
    String? detail,
    String? status,
    List<ChatAttachment>? attachments,
    List<String>? annotations,
    List<FileDiffEntry>? changes,
    int? createdAt,
  }) {
    return ChatItem(
      id: id ?? this.id,
      kind: kind,
      text: text ?? this.text,
      title: title ?? this.title,
      detail: detail ?? this.detail,
      status: status ?? this.status,
      attachments: attachments ?? this.attachments,
      annotations: annotations ?? this.annotations,
      changes: changes ?? this.changes,
      createdAt: createdAt ?? this.createdAt,
      clientId: clientId,
    );
  }

  static final RegExp _quotedMessageRx =
      RegExp(r'^\s*<quoted_message>\s*([\s\S]*?)\s*</quoted_message>\s*');

  factory ChatItem.fromJson(Map<String, dynamic> json) {
    final atts = (json['attachments'] is List ? json['attachments'] as List : const [])
        .whereType<Map>()
        .map((e) => ChatAttachment.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final anns = (json['annotations'] is List ? json['annotations'] as List : const [])
        .map((e) => e.toString())
        .where((s) => s.isNotEmpty)
        .toList();
    final kindStr = (json['kind'] ?? 'assistant').toString();
    var textStr = (json['text'] ?? '').toString();
    if (kindStr == 'user' && textStr.trimLeft().startsWith('<quoted_message>')) {
      final unmatchedAnnotations = List.of(anns);
      while (true) {
        final m = _quotedMessageRx.firstMatch(textStr);
        if (m == null) break;
        final q = (m.group(1) ?? '').trim();
        if (q.isNotEmpty && !unmatchedAnnotations.remove(q)) anns.add(q);
        textStr = textStr.substring(m.end);
      }
      textStr = textStr.trim();
    }
    final chgs = (json['changes'] is List ? json['changes'] as List : const [])
        .whereType<Map>()
        .map((e) => FileDiffEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return ChatItem(
      id: (json['id'] ?? '').toString(),
      kind: kindStr,
      text: textStr,
      title: json['title']?.toString(),
      detail: json['detail']?.toString(),
      status: (json['status'] ?? 'completed').toString(),
      attachments: atts,
      annotations: anns,
      changes: chgs,
      createdAt: _safeFiniteInt(json['createdAt']),
      clientId: json['clientId']?.toString(),
    );
  }
}

class ContextUsageData {
  final int used;
  final int limit;
  final int percent;
  final int input;
  final int cachedInput;
  final int output;
  final int reasoning;
  final int sessionTotal;
  final String source;
  final bool estimated;

  const ContextUsageData({
    required this.used,
    required this.limit,
    required this.percent,
    this.input = 0,
    this.cachedInput = 0,
    this.output = 0,
    this.reasoning = 0,
    this.sessionTotal = 0,
    this.source = '',
    this.estimated = false,
  });

  double get ratio => limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;

  static ContextUsageData? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    int toSafeInt(dynamic v) => (v is num && v.isFinite) ? v.toInt() : 0;
    final used = toSafeInt(raw['used']);
    final limit = toSafeInt(raw['limit']);
    if (limit <= 0) return null;
    final rawPct = raw['percent'];
    final percent = (rawPct is num && rawPct.isFinite)
        ? rawPct.toInt().clamp(0, 100)
        : ((used / limit) * 100).round().clamp(0, 100);
    return ContextUsageData(
      used: used,
      limit: limit,
      percent: percent,
      input: toSafeInt(raw['input']),
      cachedInput: toSafeInt(raw['cachedInput']),
      output: toSafeInt(raw['output']),
      reasoning: toSafeInt(raw['reasoning']),
      sessionTotal: toSafeInt(raw['sessionTotal']),
      source: (raw['source'] ?? '').toString(),
      estimated: raw['estimated'] == true,
    );
  }
}

class ThreadSnapshotData {
  final bool autoApproveCommands;
  final String threadId;
  final String hostId;
  final String title;
  final String cwd;
  final String? projectId;
  final String status;
  final int? activeSince; // unix seconds when current active run started
  final String? provider;
  final String? model;
  final String? reasoningEffort;
  final ContextUsageData? contextUsage;
  final BranchOrigin? forkedFrom;
  final List<ChatItem> items;
  final List<PromptRequest> prompts;
  final bool more;
  final int? before;

  ThreadSnapshotData({
    this.autoApproveCommands = false,
    required this.threadId,
    required this.hostId,
    required this.title,
    required this.cwd,
    required this.projectId,
    required this.status,
    this.activeSince,
    this.provider,
    this.model,
    this.reasoningEffort,
    this.contextUsage,
    this.forkedFrom,
    required this.items,
    this.prompts = const [],
    required this.more,
    required this.before,
  });
}
