import '../models/codex_models.dart';
import '../models/harness_spec.dart';
import '../services/active_thread_runs.dart';
import '../services/codex_client.dart';
import '../services/thread_ai_categories.dart';
import '../widgets/meta_sheets.dart' show formatTagLabel;

enum HomeDimension {
  time('时间'),
  project('项目'),
  tag('标签'),
  ai('AI 分类'),
  host('主机'),
  assistant('harness'),
  status('运行状态'),
  read('阅读状态'),
  favorite('收藏'),
  draft('草稿'),
  note('笔记'),
  directory('工作目录'),
  origin('会话来源'),
  created('创建时间');

  const HomeDimension(this.label);

  static const primary = [time, project, tag, ai];
  final String label;
}

enum HomeThreadBucket {
  running('正在运行'),
  pinned('置顶'),
  conversations('会话');

  const HomeThreadBucket(this.label);
  final String label;
}

enum HomeGroupShortcut { overview, pinned }

class _Group {
  final String id;
  final String title;
  final int order;
  final String? hostId;
  final String? subtitle;
  final HostProjectRef? project;
  final List<String> aiPath;
  final bool hasAiChildren;
  final int depth;

  const _Group(
    this.id,
    this.title, {
    this.order = 0,
    this.hostId,
    this.subtitle,
    this.project,
    this.aiPath = const [],
    this.hasAiChildren = false,
    this.depth = 0,
  });
}

class HomeThreadSection {
  HomeThreadSection._(this._group, this.key);

  final _Group _group;
  final String key;
  final List<CodexThread> threads = [];
  final Map<HomeThreadBucket, List<CodexThread>> buckets = {};
  int unreadCount = 0;
  int activeCount = 0;
  int? _latestUpdate;

  String get title => _group.title;
  String? get hostId => _group.hostId;
  String? get subtitle => _group.subtitle;
  HostProjectRef? get projectRef => _group.project;
  List<String> get aiPath => _group.aiPath;
  bool get hasAiChildren => _group.hasAiChildren;
  int get depth => _group.depth;
}

int _millis(int timestamp) =>
    timestamp > 1000000000000 ? timestamp : timestamp * 1000;

int compareHomeThreadRecency(CodexThread a, CodexThread b) {
  final recent = _millis(b.updatedAt).compareTo(_millis(a.updatedAt));
  if (recent != 0) return recent;
  final host = a.hostId.compareTo(b.hostId);
  return host == 0 ? a.id.compareTo(b.id) : host;
}

List<HomeThreadSection> buildHomeThreadSections(
  Iterable<CodexThread> threads, {
  required HomeDimension dimension,
  required CodexClient client,
  required DateTime now,
  HomeGroupShortcut? shortcut,
  ActiveThreadRuns? activeRuns,
  List<String> aiPath = const [],
  Set<String> favoriteKeys = const {},
  Set<String> draftKeys = const {},
  Set<String> noteKeys = const {},
}) {
  final runs = activeRuns ?? ActiveThreadRuns(
    threads,
    isHostAvailable: (hostId) => client.transportForHost(hostId) != ActiveTransport.disconnected,
  );
  DateTime midnight(int daysAgo) =>
      DateTime(now.year, now.month, now.day - daysAgo);
  final today = midnight(0);
  final yesterday = midnight(1);
  final week = midnight(7);
  final month = midnight(30);
  _Group timeGroup(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(_millis(timestamp));
    if (!date.isBefore(today)) return const _Group('today', '今天');
    if (!date.isBefore(yesterday)) {
      return const _Group('yesterday', '昨天', order: 1);
    }
    if (!date.isBefore(week)) return const _Group('week', '过去 7 天', order: 2);
    if (!date.isBefore(month)) {
      return const _Group('month', '过去 30 天', order: 3);
    }
    return const _Group('earlier', '更早', order: 4);
  }

  final projects = <String, _Group>{};
  if (dimension == HomeDimension.project) {
    for (final (order, ref) in client.allHostProjects.indexed) {
      final meta = client.getProjectMeta(ref.hostId, ref.project.id);
      projects[ref.key] = _Group(
        ref.key,
        meta.alias ?? ref.project.name,
        order: order,
        hostId: ref.hostId,
        subtitle: meta.note,
        project: ref,
      );
    }
  }

  final byKey = <String, HomeThreadSection>{};
  final shortcutKey = switch (shortcut) {
    HomeGroupShortcut.overview => '${dimension.name}:overview',
    HomeGroupShortcut.pinned =>
      dimension == HomeDimension.time
          ? 'pinned'
          : '${dimension.name}:shared:pinned',
    null => null,
  };
  final ordered =
      threads.map((thread) {
        final meta = client.getThreadMeta(thread.hostId, thread.id);
        final running = runs.isRunning(thread);
        final pinned = meta.pinned ?? thread.pinned;
        final bucket = running
            ? HomeThreadBucket.running
            : pinned
            ? HomeThreadBucket.pinned
            : HomeThreadBucket.conversations;
        return (
          thread: thread,
          meta: meta,
          pinned: pinned,
          running: running,
          bucket: bucket,
          updated: _millis(thread.updatedAt),
        );
      }).toList()..sort((a, b) {
        final byBucket = a.bucket.index.compareTo(b.bucket.index);
        if (byBucket != 0) return byBucket;
        return compareHomeThreadRecency(a.thread, b.thread);
      });

  // Extension contract for maintainers and AI agents:
  // Dimension rules return memberships. They never sort threads or handle layout.
  // A thread can belong to several groups, such as tags. Add future smart
  // groups through membership rules with explicit order, independently of buckets.
  // Apply shortcuts before expanding memberships so the overview counts each thread once.
  // Buckets can overlap within each group (running, pinned, and conversations).
  // `section.threads`, `unreadCount`, and `activeCount` still count each thread once.
  // Persist bucket enum names, not indices.
  // Keep ids stable across renames. Time and project retain old collapse keys.
  // Precompute which AI tree nodes have descendant children at each prefix.
  final aiChildrenByParent = <String, Set<String>>{};
  if (dimension == HomeDimension.ai) {
    for (final row in ordered) {
      final segs = aiCategorySegments(row.meta.aiCategory);
      for (var i = 0; i < segs.length - 1; i++) {
        final parentKey = aiCategoryPathKey(segs.sublist(0, i + 1));
        aiChildrenByParent
            .putIfAbsent(parentKey, () => <String>{})
            .add(segs[i + 1].toLowerCase());
      }
    }
  }

  for (final row in ordered) {
    final thread = row.thread;
    final meta = row.meta;
    final unread = client.isThreadUnread(thread);
    final localKey = '${thread.hostId}_${thread.id}';

    // Strict tree invariant: when drilled into an AI category node, only
    // descendants of `aiPath` are eligible to appear.
    if (dimension == HomeDimension.ai &&
        aiPath.isNotEmpty &&
        !isAiCategoryDescendant(meta.aiCategory, aiPath)) {
      continue;
    }

    void add(String key, _Group group) {
      final section = byKey.putIfAbsent(
        key,
        () => HomeThreadSection._(group, key),
      );
      section.threads.add(thread);
      if (row.running) {
        section.buckets.putIfAbsent(HomeThreadBucket.running, () => []).add(thread);
      }
      if (row.pinned) {
        section.buckets.putIfAbsent(HomeThreadBucket.pinned, () => []).add(thread);
      }
      section.buckets.putIfAbsent(HomeThreadBucket.conversations, () => []).add(thread);
      if (section._latestUpdate == null ||
          row.updated > section._latestUpdate!) {
        section._latestUpdate = row.updated;
      }
      if (unread) section.unreadCount++;
    }

    if (shortcut == HomeGroupShortcut.overview) {
      add(
        shortcutKey!,
        _Group(
          'overview',
          aiPath.isEmpty ? '全部' : '${aiPath.last} · 全部',
          order: -1,
          aiPath: aiPath,
        ),
      );
    } else if (shortcut == HomeGroupShortcut.pinned && row.pinned) {
      add(shortcutKey!, const _Group('pinned', '置顶', order: -1));
    }

    final groups = switch (dimension) {
      HomeDimension.time => [timeGroup(thread.updatedAt)],
      HomeDimension.project => [
        projects['${thread.hostId}::${thread.projectId ?? '__none__'}'] ??
            _Group(
              '${thread.hostId}::${thread.projectId ?? '__none__'}',
              '其他会话',
              order: projects.length,
              hostId: thread.hostId,
            ),
      ],
      HomeDimension.tag =>
        meta.tags.isEmpty
            ? [const _Group('none', '无标签', order: 1)]
            : [
                for (final tag in meta.tags.toSet())
                  _Group('tag:$tag', formatTagLabel(tag)),
              ],
      HomeDimension.ai => () {
        final segs = aiCategorySegments(meta.aiCategory);
        if (segs.isEmpty) {
          return const [_Group('none', '待分类', order: 2)];
        }
        if (shortcut == HomeGroupShortcut.overview) {
          if (segs.length > aiPath.length) {
            final childPath = segs.sublist(0, aiPath.length + 1);
            final childKey = aiCategoryPathKey(childPath);
            final hasChildren = aiChildrenByParent[childKey]?.isNotEmpty ?? false;
            return [
              _Group(
                'category:$childKey',
                childPath.last,
                aiPath: childPath,
                hasAiChildren: hasChildren,
                depth: aiPath.length,
              ),
            ];
          }
          return [
            _Group(
              'direct:${aiCategoryPathKey(aiPath)}',
              '当前层级',
              order: 1,
              aiPath: aiPath,
              depth: aiPath.length,
            ),
          ];
        }
        final fullKey = aiCategoryPathKey(segs);
        return [
          _Group(
            'category:$fullKey',
            segs.last,
            aiPath: segs,
            hasAiChildren: aiChildrenByParent[fullKey]?.isNotEmpty ?? false,
            depth: segs.length - 1,
          ),
        ];
      }(),
      HomeDimension.host => [
        _Group(thread.hostId, client.hostShortLabel(thread.hostId)),
      ],
      HomeDimension.assistant => [_assistantGroup(thread)],
      HomeDimension.status => [
        if (row.running)
          const _Group('running', '运行中')
        else if (thread.isActive)
          const _Group('offline', '状态待同步', order: 4)
        else if (thread.status == 'paused')
          const _Group('paused', '已暂停', order: 2)
        else if (thread.status == 'stopped')
          const _Group('stopped', '已终止', order: 3)
        else
          const _Group('idle', '空闲', order: 1),
      ],
      HomeDimension.read => [_twoGroups(unread, '未读', '已读')],
      HomeDimension.favorite => [
        _twoGroups(favoriteKeys.contains(localKey), '已收藏', '未收藏'),
      ],
      HomeDimension.draft => [
        _twoGroups(draftKeys.contains(localKey), '有草稿', '无草稿'),
      ],
      HomeDimension.note => [
        _twoGroups(
          noteKeys.contains(localKey) ||
              (meta.note?.trim().isNotEmpty ?? false),
          '有笔记',
          '无笔记',
        ),
      ],
      HomeDimension.directory => [_directoryGroup(thread)],
      HomeDimension.origin => [
        _twoGroups(thread.forkedFrom != null, '分支会话', '原始会话'),
      ],
      HomeDimension.created => [
        thread.createdAt > 0
            ? timeGroup(thread.createdAt)
            : const _Group('unknown', '时间未知', order: 5),
      ],
    };

    for (final group in groups) {
      final key = switch (dimension) {
        HomeDimension.time => group.id,
        HomeDimension.project => 'proj:${group.id}',
        _ => '${dimension.name}:group:${group.id}',
      };
      add(key, group);
    }
  }

  for (final section in byKey.values) {
    section.activeCount = runs.count(section.buckets[HomeThreadBucket.running] ?? const []);
    for (final list in section.buckets.values) {
      list.sort(compareHomeThreadRecency);
    }
  }
  return byKey.values.toList()..sort((a, b) {
    final order = a._group.order.compareTo(b._group.order);
    if (order != 0) return order;
    // In vertical AI mode, sort by tree path so children stay directly under ancestors.
    if (dimension == HomeDimension.ai && shortcut != HomeGroupShortcut.overview) {
      final pathCmp = aiCategoryPathKey(a.aiPath)
          .compareTo(aiCategoryPathKey(b.aiPath));
      if (pathCmp != 0) return pathCmp;
    }
    final recent = b._latestUpdate!.compareTo(a._latestUpdate!);
    return recent == 0 ? a.key.compareTo(b.key) : recent;
  });
}

_Group _twoGroups(bool matches, String yes, String no) =>
    matches ? _Group('yes', yes) : _Group('no', no, order: 1);

_Group _assistantGroup(CodexThread thread) {
  final spec = HarnessRegistry.classifyThread(
    threadId: thread.id,
    provider: thread.provider,
    cwd: thread.cwd,
  );
  return _Group(spec.id, spec.label);
}

_Group _directoryGroup(CodexThread thread) {
  final cwd = thread.cwd.trim().replaceAll('\\', '/');
  if (cwd.isEmpty) return const _Group('none', '无工作目录', order: 1);
  final name = cwd
      .split('/')
      .lastWhere((part) => part.isNotEmpty, orElse: () => cwd);
  final normalized = cwd.replaceFirst(RegExp(r'/+$'), '');
  final key = RegExp(r'^([A-Za-z]:|//)').hasMatch(normalized)
      ? normalized.toLowerCase()
      : normalized;
  return _Group(
    'dir:${thread.hostId}:$key',
    name,
    hostId: thread.hostId,
    subtitle: thread.cwd,
  );
}
