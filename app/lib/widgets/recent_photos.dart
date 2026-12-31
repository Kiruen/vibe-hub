import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/attachment_drafts.dart';
import '../services/eink_mode.dart';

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
            child: Icon(Icons.broken_image_outlined, size: 18, color: Colors.white38),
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
                child: Icon(Icons.broken_image_outlined, size: 18, color: Colors.white38),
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
  final ValueChanged<List<Map>> onSelect;
  const ScreenshotSuggestion({super.key, required this.onSelect});
  @override
  State<ScreenshotSuggestion> createState() => _ScreenshotSuggestionState();
}

class _ScreenshotSuggestionState extends State<ScreenshotSuggestion>
    with WidgetsBindingObserver {
  static const Duration _normalPollInterval = Duration(seconds: 3);
  static const Duration _einkPollInterval = Duration(seconds: 15);
  Timer? timer;
  Map? current;
  static int? dismissed;
  bool busy = false;
  bool _isEink = false;
  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _startPolling();
          unawaited(refresh());
        });
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextEink = EinkScope.isEnabled(context);
    if (nextEink != _isEink) {
      _isEink = nextEink;
      if (timer?.isActive == true) {
        _stopPolling();
        _startPolling();
      }
    }
  }

  void _startPolling() {
    if (timer?.isActive == true) return;
    final interval = _isEink ? _einkPollInterval : _normalPollInterval;
    timer = Timer.periodic(interval, (_) => refresh());
  }

  void _stopPolling() {
    timer?.cancel();
    timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Platform.isAndroid) return;
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      unawaited(refresh());
    } else {
      _stopPolling();
    }
  }

  Future<void> refresh() async {
    if (!mounted ||
        busy ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    busy = true;
    try {
      final rows = await mediaChannel.invokeListMethod<Map>('recent', true);
      final latest = rows?.firstOrNull;
      final next = latest?['id'] == dismissed ? null : latest;
      if (mounted && next?['id'] != current?['id']) {
        setState(() => current = next);
      }
    } on PlatformException {
      _stopPolling();
      if (mounted && current != null) setState(() => current = null);
    } finally {
      busy = false;
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    super.dispose();
  }

  void hide() {
    dismissed = current?['id'];
    setState(() => current = null);
  }

  @override
  Widget build(BuildContext context) {
    final shot = current;
    if (shot == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 16, bottom: 6),
      child: Material(
        color: const Color(0xff262628),
        elevation: 5,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: () {
                hide();
                widget.onSelect([shot]);
              },
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(5),
                    child: SizedBox.square(
                      dimension: 44,
                      child: PhotoThumb(shot['id'], key: ValueKey(shot['id'])),
                    ),
                  ),
                  const Text('刚刚截图'),
                ],
              ),
            ),
            IconButton(
              tooltip: '关闭截图提示',
              onPressed: hide,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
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
