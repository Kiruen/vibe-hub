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

bool _echo(ChatItem local, ChatItem remote) {
  if (!local.id.startsWith('local-') || remote.kind != 'user') return false;
  if (local.clientId != null && remote.clientId != null) {
    return local.clientId == remote.clientId;
  }
  if (
      bubbleText(local).trim() != bubbleText(remote).trim() ||
      local.attachments.length != remote.attachments.length ||
      local.annotations.join('\n') != remote.annotations.join('\n')) return false;
  for (var i = 0; i < local.attachments.length; i++) {
    if (local.attachments[i].name != remote.attachments[i].name) return false;
  }
  return true;
}

// Match known IDs first: replaying an old identical message is not an acknowledgement.
void mergeItems(List<ChatItem> items, List<ChatItem> updates) {
  final byId = {for (final item in items) item.id: item};
  final incoming = {for (final item in updates) item.id: item};
  for (final item in incoming.values) {
    if (byId.containsKey(item.id) || item.kind != 'user') continue;
    final index = items.indexWhere((local) => _echo(local, item));
    if (index >= 0) {
      items[index] = item;
      byId[item.id] = item;
    }
  }
  var next = items.length;
  for (final item in incoming.values.toList().reversed) {
    if (byId.containsKey(item.id)) {
      next = items.indexWhere((e) => e.id == item.id);
      items[next] = item;
    } else {
      items.insert(next, item);
    }
  }
}

// The queue and the history are read independently. A delivered message
// can remain in a slightly older queue response, so history takes precedence.
List<ChatItem> pendingQueueItems(List<ChatItem> history, List<ChatItem> queued) {
  final delivered = history.where((item) => item.kind == 'user' &&
      !item.id.startsWith('local-')).map((item) => item.clientId).whereType<String>().toSet();
  final seen = <String>{};
  return queued.where((item) =>
      !delivered.contains(item.clientId) &&
      seen.add(item.clientId ?? item.id)).toList();
}
