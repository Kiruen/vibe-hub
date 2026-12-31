import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../models/thread_resources.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import 'thread_resource_thumbnail.dart';

typedef ResourcePage = ({List<ChatItem> items, bool more, int? before});

class ThreadResourceTab extends StatefulWidget {
  const ThreadResourceTab({
    super.key,
    required this.client,
    required this.hostId,
    required this.current,
    required this.older,
    required this.open,
    required this.locate,
    required this.related,
    required this.revision,
  });
  final CodexClient client;
  final String hostId;
  final ResourcePage Function() current;
  final Future<Map<String, dynamic>> Function(int) older;
  final ValueChanged<ThreadResource> open, locate;
  final List<dynamic> related;
  final int revision;
  @override
  State<ThreadResourceTab> createState() => _ResourceState();
}

class _ResourceState extends State<ThreadResourceTab> {
  final search = TextEditingController();
  final selected = <ResourceType>{};
  final cursors = <int>{};
  var index = ResourceIndex();
  int? cursor;
  bool loading = false, failed = false;
  @override
  void initState() {
    super.initState();
    start();
  }

  @override
  void didUpdateWidget(ThreadResourceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) start();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void start() {
    final page = widget.current();
    index = ResourceIndex()..scan(page.items);
    cursors.clear();
    cursor = page.before;
    failed = false;
    loading = page.more;
    if (loading) load();
  }

  Future<void> load() async {
    final active = index;
    try {
      while (mounted && index == active) {
        final pos = cursor;
        if (pos == null || cursors.contains(pos)) throw const FormatException();
        final result = await widget.older(pos);
        if (!mounted || index != active) return;
        final items = (result['items'] as List)
            .whereType<Map>()
            .map((e) => ChatItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final next = (result['before'] as num?)?.toInt();
        active.scan(items, before: pos);
        cursors.add(pos);
        cursor = next;
        setState(() => loading = result['more'] == true);
        if (!loading) return;
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    } catch (_) {
      if (mounted && index == active) {
        setState(() {
          failed = true;
          loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = ResourceIndex();
    all.entries.addAll(index.entries);
    for (final entry in widget.related.whereType<Map>()) {
      final url = entry['url']?.toString() ?? '';
      if (url.isNotEmpty && !all.entries.containsKey(url)) {
        all.add(url, name: entry['title']?.toString() ?? '');
      }
    }
    final query = search.text.trim().toLowerCase();
    final counts = <ResourceType, int>{};
    final filtered = <ThreadResource>[];
    for (final r in all.entries.values) {
      counts[r.type] = (counts[r.type] ?? 0) + 1;
      if ((selected.isEmpty || selected.contains(r.type)) && r.matches(query)) {
        filtered.add(r);
      }
    }
    filtered.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            child: TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: const Color(0xff202127),
                hintText: '搜名称、地址或时间',
                hintStyle: const TextStyle(color: Colors.white54),
                prefixIcon: const Icon(
                  Icons.search,
                  size: 19,
                  color: Colors.white60,
                ),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        icon: const Icon(Icons.clear, color: Colors.white70),
                        onPressed: () => setState(search.clear),
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (box.maxHeight >= 150)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                  for (final t in <ResourceType?>[
                    null,
                    ...ResourceType.values.where(
                      (t) => counts.containsKey(t) || selected.contains(t),
                    ),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: FilterChip(
                        visualDensity: VisualDensity.compact,
                        selected: t == null
                            ? selected.isEmpty
                            : selected.contains(t),
                        label: Text(
                          t == null
                              ? '全部 ${all.entries.length}'
                              : '${t.label} ${counts[t] ?? 0}',
                        ),
                        labelStyle: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                        checkmarkColor: const Color(0xff93c5fd),
                        backgroundColor: const Color(0xff1c1d23),
                        selectedColor: const Color(0xff203655),
                        side: BorderSide.none,
                        onSelected: (v) => setState(() {
                          if (t == null) {
                            selected.clear();
                          } else if (v) {
                            selected.add(t);
                          } else {
                            selected.remove(t);
                          }
                        }),
                      ),
                    ),
                ],
              ),
            ),
          if (loading)
            const EinkLinearIndicator(
              minHeight: 2,
              semanticsLabel: '正在检索历史消息',
            ),
          Expanded(
            child: ListView.builder(
              key: ValueKey((query, selected.map((t) => t.index).join(','))),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: filtered.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            failed
                                ? '部分历史未加载'
                                : loading
                                ? '检索历史中 · ${filtered.length} 项'
                                : filtered.isEmpty
                                ? (query.isNotEmpty || selected.isNotEmpty
                                      ? '没有匹配的资源'
                                      : '暂无资源')
                                : '${filtered.length} 项 · 已去重 · 最近优先',
                            style: const TextStyle(
                              color: Color(0xffa1a1aa),
                              fontSize: 12,
                            ),
                          ),
                        ),
                        if (failed)
                          TextButton(
                            onPressed: () {
                              setState(() {
                                failed = false;
                                loading = true;
                              });
                              load();
                            },
                            child: const Text('重试'),
                          ),
                      ],
                    ),
                  );
                }
                final r = filtered[i - 1];
                return ListTile(
                  key: ValueKey(r.target.isEmpty ? r.attachment : r.target),
                  contentPadding: const EdgeInsets.only(left: 16, right: 4),
                  dense: true,
                  leading: r.type == ResourceType.image || r.isVideo
                      ? ThreadResourceThumbnail(
                          client: widget.client,
                          hostId: widget.hostId,
                          resource: r,
                        )
                      : Icon(
                          switch (r.type) {
                            ResourceType.web => Icons.language,
                            ResourceType.image => Icons.image_outlined,
                            ResourceType.media => Icons.play_circle_outline,
                            ResourceType.file => Icons.description_outlined,
                            ResourceType.thread => Icons.forum_outlined,
                            ResourceType.html => Icons.dashboard_outlined,
                            ResourceType.email => Icons.mail_outline,
                          },
                          color: const Color(0xff93c5fd),
                          size: 20,
                        ),
                  title: Text(
                    r.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (r.target.isNotEmpty && r.name != r.target)
                        Text(
                          r.target,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                        ),
                      Text(
                        r.timeLabel,
                        style: const TextStyle(
                          color: Color(0xffa6bad3),
                          fontSize: 11.5,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  onTap: () => widget.open(r),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (r.itemId.isNotEmpty)
                        IconButton(
                          tooltip: '定位原文',
                          onPressed: () => widget.locate(r),
                          icon: const Icon(
                            Icons.my_location_outlined,
                            size: 18,
                            color: Colors.white70,
                          ),
                        ),
                      if (r.target.isNotEmpty)
                        IconButton(
                          tooltip: '复制地址',
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: r.target),
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('已复制地址'),
                                  duration: Duration(seconds: 1),
                                ),
                              );
                            }
                          },
                          icon: const Icon(
                            Icons.copy_rounded,
                            size: 17,
                            color: Colors.white60,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
