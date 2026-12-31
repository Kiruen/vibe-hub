import '../models/codex_models.dart';

typedef _ThreadKey = (String hostId, String threadId);

class ActiveThreadRuns {
  ActiveThreadRuns(
    Iterable<CodexThread> threads, {
    bool Function(String hostId)? isHostAvailable,
  }) {
    final available = {
      for (final thread in threads)
        if (!thread.isArchived && (isHostAvailable?.call(thread.hostId) ?? true))
          _key(thread): thread,
    };
    final owners = <_ThreadKey, Set<_ThreadKey>>{};
    for (final owner in available.values) {
      if (owner.isActive) _runs[_key(owner)] = _key(owner);
      for (final nativeId in owner.nativeThreadIds) {
        if (nativeId.isEmpty || nativeId == owner.id) continue;
        owners.putIfAbsent((owner.hostId, nativeId), () => {}).add(_key(owner));
      }
    }

    for (final owner in available.values) {
      final ownerKey = _key(owner);
      if (owner.nativeThreadIds.isEmpty) continue;
      final linked = <CodexThread>[
        for (final id in owner.nativeThreadIds.toSet())
          if (owners[(owner.hostId, id)]?.length == 1)
            if (available[(owner.hostId, id)] case final native?) native,
      ];
      final active = linked.where((thread) => thread.isActive).toList()
        ..sort((a, b) => b.updatedDateTime.compareTo(a.updatedDateTime));
      if (active.isNotEmpty) {
        // One aggregate represents one run. Multiple active native sessions
        // have their own identities, even if the aggregate references all of them.
        _runs[ownerKey] = _key(active.first);
      } else if (owner.isActive && linked.length == 1) {
        _runs[_key(linked.single)] = ownerKey;
      }
    }
  }

  final _runs = <_ThreadKey, _ThreadKey>{};

  static _ThreadKey _key(CodexThread thread) => (thread.hostId, thread.id);

  bool isRunning(CodexThread thread) => _runs.containsKey(_key(thread));

  int count(Iterable<CodexThread> threads) => {
    for (final thread in threads)
      if (_runs[_key(thread)] case final run?) run,
  }.length;

  List<CodexThread> representatives(Iterable<CodexThread> newestFirst) {
    final byRun = <_ThreadKey, CodexThread>{};
    for (final thread in newestFirst) {
      final run = _runs[_key(thread)];
      if (run == null) continue;
      final previous = byRun[run];
      if (previous == null ||
          (previous.nativeThreadIds.isEmpty && thread.nativeThreadIds.isNotEmpty)) {
        byRun[run] = thread;
      }
    }
    return byRun.values.toList();
  }
}
