import 'codex_models.dart';

String bubbleText(ChatItem item) {
  if (item.attachments.isEmpty) return item.text;
  final tokens = item.attachments.map((a) => '[${a.name}]').join();
  final text = item.text.trim();
  return text == '请查看我发送的附件。' ||
          text.replaceAll(RegExp(r'\]\s+\['), '][') == tokens
      ? ''
      : item.text;
}

String? _normClientId(String? id) {
  final trimmed = id?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

bool _echo(ChatItem local, ChatItem remote, {bool exactOnly = false}) {
  if (!local.id.startsWith('local-') || remote.kind != 'user') return false;
  final lCid = _normClientId(local.clientId);
  final rCid = _normClientId(remote.clientId);
  if (lCid != null && rCid != null) {
    return lCid == rCid;
  }
  if (exactOnly || (lCid != null && rCid != null)) return false;
  if (lCid != null && rCid == null) {
    // Allow fuzzy fallback only when server omitted clientId completely.
  }
  if (bubbleText(local).trim() != bubbleText(remote).trim() ||
      local.attachments.length != remote.attachments.length ||
      local.annotations.join('\n') != remote.annotations.join('\n')) {
    return false;
  }
  for (var i = 0; i < local.attachments.length; i++) {
    if (local.attachments[i].name != remote.attachments[i].name) return false;
  }
  return true;
}

// Match known IDs and exact clientIds first (newest-first on fuzzy fallback):
// replaying an old identical message is not an acknowledgement.
void mergeItems(List<ChatItem> items, List<ChatItem> updates) {
  final byId = {for (final item in items) item.id: item};
  final incoming = {for (final item in updates) item.id: item};
  for (final item in incoming.values) {
    if (byId.containsKey(item.id) || item.kind != 'user') continue;
    final exactIdx = items.indexWhere((local) => _echo(local, item, exactOnly: true));
    if (exactIdx >= 0) {
      items[exactIdx] = item;
      byId[item.id] = item;
      continue;
    }
    var fuzzyIdx = -1;
    final rCid = _normClientId(item.clientId);
    for (var i = items.length - 1; i >= 0; i--) {
      final local = items[i];
      if (!local.id.startsWith('local-')) continue;
      if (rCid != null && _normClientId(local.clientId) != null) continue;
      if (_echo(local, item)) {
        fuzzyIdx = i;
        break;
      }
    }
    if (fuzzyIdx >= 0) {
      items[fuzzyIdx] = item;
      byId[item.id] = item;
    }
  }
  var next = items.length;
  for (final item in incoming.values.toList().reversed) {
    if (byId.containsKey(item.id)) {
      next = items.indexWhere((e) => e.id == item.id);
      final prev = items[next];
      items[next] = (item.createdAt <= 0 && prev.createdAt > 0)
          ? item.copyWith(createdAt: prev.createdAt)
          : item;
    } else {
      items.insert(next, item);
    }
  }
}

// The queue and the history are read independently. A delivered message
// can remain in a slightly older queue response, so history takes precedence.
List<ChatItem> pendingQueueItems(List<ChatItem> history, List<ChatItem> queued) {
  final delivered = history
      .where((item) => item.kind == 'user' && !item.id.startsWith('local-'))
      .map((item) => _normClientId(item.clientId))
      .whereType<String>()
      .toSet();
  final seen = <String>{};
  return queued.where((item) {
    final cid = _normClientId(item.clientId);
    if (cid != null && delivered.contains(cid)) return false;
    return seen.add(cid ?? item.id);
  }).toList();
}

/// Merges an anchor/quote search [fetchedPage] with the live [liveItems] tail
/// without ever discarding newer or ongoing messages.
///
/// Returns `contiguous: true` when [fetchedPage] overlaps [liveItems] (so
/// [items] holds the unified history + live tail), or `contiguous: false` when
/// [fetchedPage] is a disconnected older window (still returned in full, never
/// truncated at the matched index).
({List<ChatItem> items, bool contiguous}) mergeAnchorPage(
  List<ChatItem> liveItems,
  List<ChatItem> fetchedPage,
) {
  if (fetchedPage.isEmpty) {
    return (items: List<ChatItem>.of(liveItems), contiguous: true);
  }
  if (liveItems.isEmpty) {
    return (items: List<ChatItem>.of(fetchedPage), contiguous: false);
  }
  final liveIds = {for (final it in liveItems) it.id};
  final overlaps = fetchedPage.any((it) => liveIds.contains(it.id));
  if (!overlaps) {
    return (items: List<ChatItem>.of(fetchedPage), contiguous: false);
  }
  final merged = <ChatItem>[];
  final seen = <String>{};
  for (final it in fetchedPage) {
    if (!liveIds.contains(it.id) && seen.add(it.id)) {
      merged.add(it);
    }
  }
  for (final it in liveItems) {
    if (seen.add(it.id)) {
      merged.add(it);
    }
  }
  return (items: merged, contiguous: true);
}
