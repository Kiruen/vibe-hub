import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/attachment_drafts.dart';
import '../services/eink_mode.dart';

/// Incremental result returned by native `recentSince`.
class SniffedMediaBatch {
  const SniffedMediaBatch({required this.maxId, required this.items});

  final int maxId;
  final List<Map> items;
}

typedef SniffedMediaLoader = Future<SniffedMediaBatch?> Function({
  required int sinceSec,
  required int afterId,
  required int limit,
});

/// Low-overhead, event-driven queue of newly detected screenshots and manually
/// saved system images (e.g. WeChat / QQ / browser / Downloads).
///
/// Native Android pushes `mediaChanged` via a debounced `ContentObserver` only
/// while the Activity is resumed (zero background polling). Dart keeps an
/// incremental `(maxId, lastQuerySec)` cursor and accumulates unique items so
/// multiple captures can be picked selectively into composer attachments.
class SniffedMediaStore extends ChangeNotifier {
  SniffedMediaStore({
    SniffedMediaLoader? loader,
    DateTime Function()? now,
  })  : _loader = loader ?? _defaultLoader,
        _now = now ?? DateTime.now;

  static final SniffedMediaStore shared = SniffedMediaStore();

  static const int _initialLookbackSeconds = 120;
  static const int _overlapSeconds = 5;
  static const int _batchLimit = 20;
  static const int _maxQueuedItems = 30;

  final SniffedMediaLoader _loader;
  final DateTime Function() _now;

  final List<Map> _items = <Map>[];
  final Set<int> _dismissedIds = <int>{};
  int _maxSeenId = 0;
  int _lastQuerySec = 0;
  bool _initialized = false;
  bool _busy = false;
  bool _refreshQueued = false;
  bool _channelBound = false;

  List<Map> get items => List<Map>.unmodifiable(_items);
  bool get hasItems => _items.isNotEmpty;

  static int? _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return null;
  }

  static Future<SniffedMediaBatch?> _defaultLoader({
    required int sinceSec,
    required int afterId,
    required int limit,
  }) async {
    final res = await mediaChannel.invokeMapMethod<dynamic, dynamic>(
      'recentSince',
      <String, dynamic>{
        'since': sinceSec,
        'afterId': afterId,
        'limit': limit,
      },
    );
    if (res == null) return null;
    final maxId = _asInt(res['maxId']) ?? afterId;
    final rawItems = res['items'];
    final items = <Map>[];
    if (rawItems is List) {
      for (final entry in rawItems) {
        if (entry is Map) items.add(Map<dynamic, dynamic>.from(entry));
      }
    }
    return SniffedMediaBatch(maxId: maxId, items: items);
  }

  /// Registers the `mediaChanged` listener once on the shared app channel.
  void bindChannel() {
    if (_channelBound) return;
    _channelBound = true;
    mediaChannel.setMethodCallHandler((call) async {
      if (call.method == 'mediaChanged') {
        unawaited(refresh());
      }
      return null;
    });
  }

  Future<void> refresh() async {
    if (_busy) {
      _refreshQueued = true;
      return;
    }
    _busy = true;
    try {
      final nowSec = _now().millisecondsSinceEpoch ~/ 1000;
      final sinceSec = _initialized && _lastQuerySec > 0
          ? (_lastQuerySec - _overlapSeconds).clamp(0, nowSec)
          : (nowSec - _initialLookbackSeconds).clamp(0, nowSec);
      final batch = await _loader(
        sinceSec: sinceSec,
        afterId: _initialized ? _maxSeenId : 0,
        limit: _batchLimit,
      );
      if (batch == null) return;
      _initialized = true;
      if (batch.maxId > _maxSeenId) _maxSeenId = batch.maxId;
      var newestSec = nowSec;
      final existingIds = <int>{
        for (final item in _items)
          if (_asInt(item['id']) case final id?) id,
      };
      var changed = false;
      final incoming = <Map>[];
      for (final raw in batch.items) {
        final id = _asInt(raw['id']);
        if (id == null) continue;
        if (id > _maxSeenId) _maxSeenId = id;
        final t = _asInt(raw['time']) ?? 0;
        if (t > newestSec) newestSec = t;
        if (_dismissedIds.contains(id) || existingIds.contains(id)) continue;
        existingIds.add(id);
        incoming.add(raw);
      }
      _lastQuerySec = newestSec;
      if (incoming.isNotEmpty) {
        _items.insertAll(0, incoming);
        _items.sort((a, b) {
          final bt = _asInt(b['time']) ?? 0;
          final at = _asInt(a['time']) ?? 0;
          if (bt != at) return bt.compareTo(at);
          return (_asInt(b['id']) ?? 0).compareTo(_asInt(a['id']) ?? 0);
        });
        if (_items.length > _maxQueuedItems) {
          _items.removeRange(_maxQueuedItems, _items.length);
        }
        changed = true;
      }
      if (changed) notifyListeners();
    } on PlatformException {
      // Permission revoked or Activity detached; ignore quietly.
    } finally {
      _busy = false;
      if (_refreshQueued) {
        _refreshQueued = false;
        unawaited(refresh());
      }
    }
  }

  /// Marks specific sniffed items as consumed/dismissed and removes them from
  /// the visible queue so they will not reappear.
  void dismissIds(Iterable<int> ids) {
    final target = ids.toSet();
    if (target.isEmpty) return;
    _dismissedIds.addAll(target);
    if (_dismissedIds.length > 300) {
      final keep = _dismissedIds.skip(_dismissedIds.length - 300).toSet();
      _dismissedIds
        ..clear()
        ..addAll(keep);
    }
    final before = _items.length;
    _items.removeWhere((item) {
      final id = _asInt(item['id']);
      return id != null && target.contains(id);
    });
    if (_items.length != before) notifyListeners();
  }

  void dismissItems(Iterable<Map> items) {
    dismissIds([
      for (final item in items)
        if (_asInt(item['id']) case final id?) id,
    ]);
  }

  void clearAll() {
    if (_items.isEmpty) return;
    dismissItems(List<Map>.of(_items));
  }

  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _dismissedIds.clear();
    _maxSeenId = 0;
    _lastQuerySec = 0;
    _initialized = false;
    _busy = false;
    _refreshQueued = false;
  }
}

bool _isScreenshotItem(Map item) =>
    item['shot'] == true || item['source'] == 'screenshot';

String _sniffedSourceTag(Map item) =>
    _isScreenshotItem(item) ? '截图' : '保存';

String _sniffedSummaryLabel(List<Map> items) {
  final count = items.length;
  final shotCount = items.where(_isScreenshotItem).length;
  if (count == 1) {
    return shotCount == 1 ? '刚刚截图' : '刚刚保存';
  }
  if (shotCount == count) return '新截图 · $count 张';
  if (shotCount == 0) return '新保存 · $count 张';
  return '新图片 · $count 张';
}

class PhotoThumb extends StatefulWidget {
  final int id;
  const PhotoThumb(this.id, {super.key});
  @override
  State<PhotoThumb> createState() => _PhotoThumbState();
}

class _PhotoThumbState extends State<PhotoThumb> {
  late Future<Uint8List?> image =
      mediaChannel.invokeMethod<Uint8List>('thumb', widget.id);

  @override
  void didUpdateWidget(covariant PhotoThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id) {
      image = mediaChannel.invokeMethod<Uint8List>('thumb', widget.id);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: image,
        builder: (_, snap) {
          if (snap.hasError) {
            return const ColoredBox(
              color: Color(0xff29292b),
              child: Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  size: 18,
                  color: Colors.white38,
                ),
              ),
            );
          }
          if (snap.hasData && snap.data != null) {
            return EinkPhotoGuard(
              child: Image.memory(
                snap.data!,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const ColoredBox(
                  color: Color(0xff29292b),
                  child: Center(
                    child: Icon(
                      Icons.broken_image_outlined,
                      size: 18,
                      color: Colors.white38,
                    ),
                  ),
                ),
              ),
            );
          }
          return const ColoredBox(color: Color(0xff29292b));
        },
      );
}

class ScreenshotSuggestion extends StatefulWidget {
  const ScreenshotSuggestion({
    super.key,
    required this.onSelect,
    this.remainingSlots = 10,
    this.store,
  });

  final ValueChanged<List<Map>> onSelect;
  final int remainingSlots;
  final SniffedMediaStore? store;

  @override
  State<ScreenshotSuggestion> createState() => _ScreenshotSuggestionState();
}

class _ScreenshotSuggestionState extends State<ScreenshotSuggestion>
    with WidgetsBindingObserver {
  SniffedMediaStore get _store => widget.store ?? SniffedMediaStore.shared;

  @override
  void initState() {
    super.initState();
    if (widget.store == null && Platform.isAndroid) {
      _store.bindChannel();
      WidgetsBinding.instance.addObserver(this);
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_store.refresh());
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.store != null || !Platform.isAndroid) return;
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_store.refresh());
    }
  }

  @override
  void dispose() {
    if (widget.store == null && Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  Future<void> _handleTap(List<Map> items) async {
    if (items.isEmpty) return;
    if (items.length == 1) {
      final single = items.first;
      _store.dismissItems([single]);
      widget.onSelect([single]);
      return;
    }
    final picked = await showSniffedMediaSheet(
      context,
      store: _store,
      limit: widget.remainingSlots,
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    _store.dismissItems(picked);
    widget.onSelect(picked);
  }

  @override
  Widget build(BuildContext context) {
    final eink = EinkScope.isEnabled(context);
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final items = _store.items;
        if (items.isEmpty) return const SizedBox.shrink();
        final bg = eink ? Colors.white : const Color(0xff242428);
        final fg = eink ? Colors.black : Colors.white;
        final sub = eink ? Colors.black54 : const Color(0xffa1a1aa);
        final border = eink
            ? const BorderSide(color: Colors.black54, width: 1)
            : const BorderSide(color: Color(0xFF3F3F46), width: 0.7);
        final count = items.length;
        final latest = items.first;
        final second = count > 1 ? items[1] : null;
        final latestId = SniffedMediaStore._asInt(latest['id']) ?? 0;
        final secondId =
            second == null ? null : (SniffedMediaStore._asInt(second['id']) ?? 0);

        return Padding(
          padding: const EdgeInsets.only(left: 14, bottom: 6),
          child: Material(
            color: bg,
            elevation: eink ? 0 : 4,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: border,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(10),
                  ),
                  onTap: () => unawaited(_handleTap(items)),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(5, 5, 8, 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: secondId != null ? 52 : 38,
                          height: 38,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              if (secondId != null)
                                Positioned(
                                  left: 12,
                                  top: 2,
                                  width: 34,
                                  height: 34,
                                  child: Opacity(
                                    opacity: 0.72,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: PhotoThumb(
                                        secondId,
                                        key: ValueKey(('sniff-bg', secondId)),
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned(
                                left: 0,
                                top: 0,
                                width: 38,
                                height: 38,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: PhotoThumb(
                                    latestId,
                                    key: ValueKey(('sniff', latestId)),
                                  ),
                                ),
                              ),
                              if (count > 1)
                                Positioned(
                                  right: -2,
                                  top: -3,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4.5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: eink
                                          ? Colors.black
                                          : const Color(0xFF0D9488),
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color: bg,
                                        width: 1.2,
                                      ),
                                    ),
                                    child: Text(
                                      '$count',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w700,
                                        height: 1.15,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _sniffedSummaryLabel(items),
                              style: TextStyle(
                                color: fg,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                height: 1.15,
                              ),
                            ),
                            if (count > 1)
                              Text(
                                '点选加入附件',
                                style: TextStyle(
                                  color: sub,
                                  fontSize: 10,
                                  height: 1.2,
                                ),
                              ),
                          ],
                        ),
                        if (count > 1)
                          Padding(
                            padding: const EdgeInsets.only(left: 2),
                            child: Icon(
                              Icons.chevron_right_rounded,
                              size: 16,
                              color: sub,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  width: 30,
                  height: 36,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: count > 1 ? '忽略全部新图片' : '关闭图片提示',
                    onPressed: _store.clearAll,
                    icon: Icon(Icons.close_rounded, size: 16, color: sub),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Multi-select sheet for choosing which accumulated sniffed images to attach.
Future<List<Map>?> showSniffedMediaSheet(
  BuildContext context, {
  required SniffedMediaStore store,
  required int limit,
}) {
  final selectedIds = <int>[];
  return showModalBottomSheet<List<Map>>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: EinkScope.isEnabled(context)
        ? Colors.white
        : const Color(0xff18181b),
    builder: (ctx) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) => ListenableBuilder(
          listenable: store,
          builder: (_, _) {
            final eink = EinkScope.isEnabled(sheetCtx);
            final rows = store.items;
            final rowIds = <int>{
              for (final item in rows)
                if (SniffedMediaStore._asInt(item['id']) case final id?) id,
            };
            selectedIds.removeWhere((id) => !rowIds.contains(id));
            final canAddMore = limit > 0 && selectedIds.length < limit;
            final maxPick = limit < rows.length ? limit : rows.length;
            final allSelected = maxPick > 0 && selectedIds.length >= maxPick;
            final fg = eink ? Colors.black : Colors.white;
            final sub = eink ? Colors.black54 : const Color(0xffa1a1aa);

            return SafeArea(
              child: SizedBox(
                height: MediaQuery.sizeOf(sheetCtx).height * 0.56,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '已嗅探到 ${rows.length} 张新图片',
                              style: TextStyle(
                                color: fg,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (rows.isNotEmpty && limit > 0)
                            TextButton(
                              onPressed: () => setSheetState(() {
                                if (allSelected) {
                                  selectedIds.clear();
                                } else {
                                  selectedIds
                                    ..clear()
                                    ..addAll(
                                      rows
                                          .map((e) =>
                                              SniffedMediaStore._asInt(e['id']))
                                          .whereType<int>()
                                          .take(limit),
                                    );
                                }
                              }),
                              child: Text(allSelected ? '取消全选' : '全选'),
                            ),
                          if (rows.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                store.clearAll();
                                Navigator.pop(sheetCtx);
                              },
                              child: Text(
                                '清空',
                                style: TextStyle(
                                  color: eink ? Colors.black54 : Colors.white54,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: rows.isEmpty
                          ? Center(
                              child: Text(
                                '没有待选的新图片',
                                style: TextStyle(color: sub),
                              ),
                            )
                          : GridView.builder(
                              padding: const EdgeInsets.all(10),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                mainAxisSpacing: 6,
                                crossAxisSpacing: 6,
                              ),
                              itemCount: rows.length,
                              itemBuilder: (_, i) {
                                final item = rows[i];
                                final id =
                                    SniffedMediaStore._asInt(item['id']) ?? 0;
                                final selIndex = selectedIds.indexOf(id);
                                final isSelected = selIndex >= 0;
                                final tag = _sniffedSourceTag(item);
                                return GestureDetector(
                                  key: ValueKey(('sniff-item', id)),
                                  onTap: () => setSheetState(() {
                                    if (isSelected) {
                                      selectedIds.removeAt(selIndex);
                                    } else if (canAddMore) {
                                      selectedIds.add(id);
                                    }
                                  }),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        PhotoThumb(
                                          id,
                                          key: ValueKey(('sniff-grid', id)),
                                        ),
                                        if (isSelected)
                                          Container(
                                            decoration: BoxDecoration(
                                              color: Colors.black38,
                                              border: Border.all(
                                                color: eink
                                                    ? Colors.black
                                                    : const Color(0xFF14B8A6),
                                                width: 2.2,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                          ),
                                        Positioned(
                                          left: 5,
                                          bottom: 5,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0x99000000),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              tag,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Positioned(
                                          right: 5,
                                          top: 5,
                                          child: CircleAvatar(
                                            radius: 11,
                                            backgroundColor: isSelected
                                                ? (eink
                                                    ? Colors.black
                                                    : const Color(0xFF0D9488))
                                                : Colors.black45,
                                            child: isSelected
                                                ? Text(
                                                    '${selIndex + 1}',
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  )
                                                : const Icon(
                                                    Icons.circle_outlined,
                                                    color: Colors.white,
                                                    size: 20,
                                                  ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        children: [
                          if (limit <= 0)
                            Expanded(
                              child: Text(
                                '附件已达上限（10 张）',
                                style: TextStyle(color: sub, fontSize: 12.5),
                              ),
                            )
                          else
                            Expanded(
                              child: FilledButton(
                                onPressed: selectedIds.isEmpty
                                    ? null
                                    : () {
                                        final byId = <int, Map>{
                                          for (final r in rows)
                                            if (SniffedMediaStore._asInt(
                                                r['id'])
                                                case final id?)
                                              id: r,
                                        };
                                        final chosen = <Map>[
                                          for (final id in selectedIds)
                                            if (byId[id] case final item?) item,
                                        ];
                                        Navigator.pop(sheetCtx, chosen);
                                      },
                                child: Text(
                                    '加入附件 (${selectedIds.length}/$limit)'),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

Future<List<Map>?> pickRecent(BuildContext context, int limit) async {
  if (await mediaChannel.invokeMethod<bool>('photoPermission') != true) {
    throw Exception('请允许读取照片，或使用「相册图片」选择');
  }
  final all = await mediaChannel.invokeListMethod<Map>('recent', false) ?? [];
  if (!context.mounted) return null;
  final selected = <Map>[];
  bool shots = false;
  return showModalBottomSheet<List<Map>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xff151517),
    builder: (ctx) => StatefulBuilder(
      builder: (_, update) {
        final rows = shots ? all.where((e) => e['shot'] == true).toList() : all;
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * .68,
            child: Column(
              children: [
                Row(
                  children: [
                    for (final flag in [false, true])
                      TextButton(
                        onPressed: () => update(() => shots = flag),
                        child: Text(
                          flag ? '截图' : '最近图片',
                          style: TextStyle(
                            color: shots == flag ? Colors.white : Colors.grey,
                          ),
                        ),
                      ),
                    const Spacer(),
                    TextButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, selected),
                      child: Text('添加 (${selected.length}/$limit)'),
                    ),
                  ],
                ),
                Expanded(
                  child: rows.isEmpty
                      ? const Center(child: Text('没有可用图片'))
                      : GridView.builder(
                          padding: const EdgeInsets.all(6),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 125,
                            mainAxisSpacing: 4,
                            crossAxisSpacing: 4,
                          ),
                          itemCount: rows.length,
                          itemBuilder: (_, i) {
                            final item = rows[i];
                            final index = selected.indexOf(item);
                            return GestureDetector(
                              onTap: () => update(() {
                                if (index >= 0) {
                                  selected.removeAt(index);
                                } else if (selected.length < limit) {
                                  selected.add(item);
                                }
                              }),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  PhotoThumb(
                                    item['id'],
                                    key: ValueKey(item['id']),
                                  ),
                                  if (index >= 0)
                                    const ColoredBox(color: Colors.black38),
                                  Positioned(
                                    right: 5,
                                    top: 5,
                                    child: CircleAvatar(
                                      radius: 12,
                                      backgroundColor: index >= 0
                                          ? Colors.teal
                                          : Colors.black45,
                                      child: index >= 0
                                          ? Text(
                                              '${index + 1}',
                                              style: const TextStyle(
                                                color: Colors.white,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.circle_outlined,
                                              color: Colors.white,
                                              size: 23,
                                            ),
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
          ),
        );
      },
    ),
  );
}
