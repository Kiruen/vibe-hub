import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';

class RemoteImageThumb extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final ChatAttachment attachment;

  const RemoteImageThumb({
    super.key,
    required this.client,
    required this.hostId,
    required this.attachment,
  });

  @override
  State<RemoteImageThumb> createState() => _RemoteImageThumbState();
}

class _RemoteImageThumbState extends State<RemoteImageThumb> {
  Uint8List? _bytes;
  bool _loading = true;
  bool _missing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant RemoteImageThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hostId != oldWidget.hostId ||
        widget.attachment.path != oldWidget.attachment.path ||
        widget.attachment.url != oldWidget.attachment.url ||
        widget.attachment.localBytes != oldWidget.attachment.localBytes) {
      _bytes = null;
      _loading = true;
      _missing = false;
      _load();
    }
  }

  Future<void> _load() async {
    final att = widget.attachment;
    if (att.localBytes != null && att.localBytes!.isNotEmpty) {
      if (mounted) {
        setState(() {
          _bytes = Uint8List.fromList(att.localBytes!);
          _loading = false;
        });
      }
      return;
    }
    if (att.url != null && att.url!.startsWith('data:image/')) {
      try {
        final comma = att.url!.indexOf(',');
        if (comma > 0) {
          final b = base64Decode(att.url!.substring(comma + 1));
          if (mounted) {
            setState(() {
              _bytes = b;
              _loading = false;
            });
          }
          return;
        }
      } catch (_) {}
    }
    if (att.path != null && att.path!.isNotEmpty) {
      try {
        final data = await widget.client.readMedia(widget.hostId, att.path!);
        if (!mounted) return;
        setState(() {
          _bytes = data;
          _missing = data == null;
          _loading = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _missing = true;
          _loading = false;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _missing = true;
        _loading = false;
      });
    }
  }

  void _openLightbox(Uint8List bytes) {
    openImageLightbox(context, bytes: bytes, title: widget.attachment.name,
        remotePath: widget.attachment.path ?? widget.attachment.url);
  }

  void _openThumbMenu() {
    showImageContextMenu(
      context: context,
      title: widget.attachment.name,
      bytes: _bytes,
      remotePath: widget.attachment.path ?? widget.attachment.url,
      onViewFull: _bytes != null ? () => _openLightbox(_bytes!) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final att = widget.attachment;
    if (att.url != null &&
        (att.url!.startsWith('http://') || att.url!.startsWith('https://'))) {
      return GestureDetector(
        onLongPress: _openThumbMenu,
        onSecondaryTap: _openThumbMenu,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240, maxHeight: 280),
            child: EinkPhotoGuard(
              child: Image.network(
                att.url!,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => _expiredCard(att.name),
              ),
            ),
          ),
        ),
      );
    }

    if (_loading) {
      return Container(
        width: 190,
        height: 120,
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C1F),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF2E2E32), width: 0.8),
        ),
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: EinkCircularIndicator(
              strokeWidth: 2,
              color: Color(0xFFA5B4FC),
            ),
          ),
        ),
      );
    }

    if (_missing || _bytes == null) {
      return _expiredCard(att.name);
    }

    return GestureDetector(
      onTap: () => _openLightbox(_bytes!),
      onLongPress: _openThumbMenu,
      onSecondaryTap: _openThumbMenu,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240, maxHeight: 280),
          child: EinkPhotoGuard(
            child: Image.memory(
              _bytes!,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => _expiredCard(att.name),
              gaplessPlayback: true,
            ),
          ),
        ),
      ),
    );
  }

  Widget _expiredCard(String name) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C1F),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF2E2E32), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image_outlined,
              size: 16, color: Color(0xFF8E8E93)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

const MethodChannel _imageAppChannel = MethodChannel('com.capable.vibe_hub/app');

String _formatImageMenuSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

Future<void> _saveImageToDownloads(
  BuildContext context,
  String name,
  Uint8List bytes, {
  String? mime,
}) async {
  try {
    if (Platform.isAndroid) {
      try {
        final saved = await _imageAppChannel.invokeMethod<String>(
          'saveImage',
          {'name': name, 'mime': mime, 'bytes': bytes},
        );
        if (saved != null && saved.isNotEmpty) {
          if (context.mounted) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text('已保存到 $saved',
                      style: const TextStyle(color: Colors.white)),
                  duration: const Duration(seconds: 2),
                  backgroundColor: const Color(0xFF27272E),
                ),
              );
          }
          return;
        }
      } on MissingPluginException {
        // Fallback below for desktop/tests or older shells.
      } on PlatformException {
        // Fallback below for API < 29 or MediaStore failure.
      }
    }
    final safeName =
        name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    final fileName =
        safeName.isEmpty ? 'image_${DateTime.now().millisecondsSinceEpoch}.png' : safeName;
    Directory? dir;
    if (Platform.isAndroid) {
      dir = Directory('/storage/emulated/0/Download');
    } else if (Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'];
      if (home != null) dir = Directory('$home\\Downloads');
    } else {
      final home = Platform.environment['HOME'];
      if (home != null) dir = Directory('$home/Downloads');
    }
    if (dir == null || !await dir.exists()) {
      dir = Directory.systemTemp;
    }
    final outPath = '${dir.path}${Platform.pathSeparator}CodexHub_$fileName';
    await File(outPath).writeAsBytes(bytes);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('已保存到 $outPath', style: const TextStyle(color: Colors.white)),
            duration: const Duration(seconds: 2),
            backgroundColor: const Color(0xFF27272E),
          ),
        );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('保存失败: $e', style: const TextStyle(color: Color(0xFFFEE2E2))),
            backgroundColor: const Color(0xFF3B1A1F),
          ),
        );
    }
  }
}

Future<void> _shareImageBytes(
  BuildContext context,
  String name,
  Uint8List bytes, {
  String? mime,
}) async {
  try {
    await _imageAppChannel.invokeMethod<bool>(
      'shareImage',
      {'name': name, 'mime': mime, 'bytes': bytes},
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('分享失败: $e', style: const TextStyle(color: Color(0xFFFEE2E2))),
            backgroundColor: const Color(0xFF3B1A1F),
          ),
        );
    }
  }
}

void showImageContextMenu({
  required BuildContext context,
  required String title,
  Uint8List? bytes,
  int? fileSizeBytes,
  String? mime,
  String? remotePath,
  Future<Uint8List?> Function()? loadBytes,
  VoidCallback? onViewFull,
  VoidCallback? onOpenExternal,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  HapticFeedback.mediumImpact();
  final sizeLabel = _formatImageMenuSize(bytes?.length ?? fileSizeBytes ?? 0);
  final hasImageData = bytes != null || loadBytes != null;

  Future<Uint8List?> resolveBytes() async {
    if (bytes != null) return bytes;
    if (loadBytes == null) return null;
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('正在获取图片…', style: TextStyle(color: Colors.white)),
            duration: Duration(seconds: 2),
            backgroundColor: Color(0xFF27272E),
          ),
        );
    }
    try {
      final loaded = await loadBytes();
      if (loaded == null && context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('获取图片失败', style: TextStyle(color: Color(0xFFFEE2E2))),
              backgroundColor: Color(0xFF3B1A1F),
            ),
          );
      }
      return loaded;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('获取图片失败: $e',
                  style: const TextStyle(color: Color(0xFFFEE2E2))),
              backgroundColor: const Color(0xFF3B1A1F),
            ),
          );
      }
      return null;
    }
  }

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1C1C1F),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFF3A3A3C),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Row(
              children: [
                const Icon(Icons.image_outlined,
                    size: 17, color: Color(0xFFA5B4FC)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (sizeLabel.isNotEmpty)
                  Text(
                    sizeLabel,
                    style: const TextStyle(
                        color: Color(0xFF8E8E93), fontSize: 12),
                  ),
              ],
            ),
          ),
          if (onViewFull != null)
            ListTile(
              leading: const Icon(Icons.zoom_in_rounded,
                  color: Colors.white, size: 20),
              title: const Text('查看高清原图',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                onViewFull();
              },
            ),
          if (hasImageData)
            ListTile(
              leading: const Icon(Icons.download_rounded,
                  color: Color(0xFF34D399), size: 20),
              title: Text(
                Platform.isAndroid ? '保存到相册' : '保存到本地 (Download)',
                style: const TextStyle(color: Colors.white, fontSize: 14.5),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                final data = await resolveBytes();
                if (data == null || !context.mounted) return;
                await _saveImageToDownloads(context, title, data, mime: mime);
              },
            ),
          if (hasImageData && Platform.isAndroid)
            ListTile(
              leading: const Icon(Icons.share_rounded,
                  color: Color(0xFF93C5FD), size: 20),
              title: const Text('分享图片',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () async {
                Navigator.pop(ctx);
                final data = await resolveBytes();
                if (data == null || !context.mounted) return;
                await _shareImageBytes(context, title, data, mime: mime);
              },
            ),
          if (onOpenExternal != null)
            ListTile(
              leading: const Icon(Icons.open_in_new_rounded,
                  color: Color(0xFF93C5FD), size: 20),
              title: const Text('外部打开 / 下载',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                onOpenExternal();
              },
            ),
          ListTile(
            leading:
                const Icon(Icons.copy_rounded, color: Colors.white, size: 20),
            title: const Text('复制图片文件名',
                style: TextStyle(color: Colors.white, fontSize: 14.5)),
            onTap: () async {
              Navigator.pop(ctx);
              await Clipboard.setData(ClipboardData(text: title));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('已复制文件名', style: TextStyle(color: Colors.white)),
                    duration: Duration(seconds: 1),
                    backgroundColor: Color(0xFF27272E),
                  ),
                );
            },
          ),
          if (remotePath != null && remotePath.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.link_rounded,
                  color: Color(0xFF60A5FA), size: 20),
              title: const Text('复制路径 / 链接',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              subtitle: Text(
                remotePath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Color(0xFF71717A), fontSize: 11.5),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await Clipboard.setData(ClipboardData(text: remotePath));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('已复制路径', style: TextStyle(color: Colors.white)),
                      duration: Duration(seconds: 1),
                      backgroundColor: Color(0xFF27272E),
                    ),
                  );
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

void openImageLightbox(BuildContext context,
    {required Uint8List bytes, required String title, String? remotePath}) {
  HapticFeedback.lightImpact();
  Navigator.of(context).push(PageRouteBuilder(
    opaque: false,
    barrierColor: Colors.black87,
    pageBuilder: (_, __, ___) =>
        _ImageLightbox(bytes: bytes, title: title, remotePath: remotePath),
  ));
}

class _ImageLightbox extends StatelessWidget {
  final Uint8List bytes;
  final String title;
  final String? remotePath;

  const _ImageLightbox({
    required this.bytes,
    required this.title,
    this.remotePath,
  });

  void _openMenu(BuildContext context) {
    showImageContextMenu(
      context: context,
      title: title,
      bytes: bytes,
      remotePath: remotePath,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          title,
          style: const TextStyle(fontSize: 14, color: Color(0xFFD4D4D8)),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.more_vert_rounded),
            tooltip: '图片菜单',
            onPressed: () => _openMenu(context),
          ),
        ],
      ),
      body: GestureDetector(
        onLongPress: () => _openMenu(context),
        onSecondaryTap: () => _openMenu(context),
        child: Center(
          child: InteractiveViewer(
            minScale: 0.6,
            maxScale: 5.0,
            child: EinkPhotoGuard(
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.broken_image_outlined, size: 40, color: Colors.white38),
                      SizedBox(height: 8),
                      Text('图片解码失败', style: TextStyle(color: Colors.white54)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FileAttachmentChip extends StatelessWidget {
  final ChatAttachment attachment;

  const FileAttachmentChip({super.key, required this.attachment});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C1F),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF2F2F34), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.insert_drive_file_outlined,
              size: 16, color: Color(0xFFA5B4FC)),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFFE4E4E7),
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Collapsible quote/annotation pill (matches Codex Desktop's "💬 1 条注释").
class AnnotationPill extends StatefulWidget {
  final List<String> annotations;

  const AnnotationPill({super.key, required this.annotations});

  @override
  State<AnnotationPill> createState() => _AnnotationPillState();
}

class _AnnotationPillState extends State<AnnotationPill> {
  static final _wsRe = RegExp(r'\s+');
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (widget.annotations.isEmpty) return const SizedBox.shrink();
    final preview = widget.annotations.first.replaceAll(_wsRe, ' ');
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _expanded = !_expanded);
      },
      child: AnimatedContainer(
        duration: EinkTheme.animDurationFor(
          context,
          const Duration(milliseconds: 160),
        ),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        margin: const EdgeInsets.only(bottom: 6),
        padding: EdgeInsets.symmetric(
            horizontal: 12, vertical: _expanded ? 10 : 7),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C1F),
          borderRadius: BorderRadius.circular(_expanded ? 14 : 18),
          border: Border.all(color: const Color(0xFF2E2E33), width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.format_quote_rounded,
                    size: 15, color: Color(0xFFA1A1AA)),
                const SizedBox(width: 6),
                Text(
                  '${widget.annotations.length} 条注释',
                  style: const TextStyle(
                    color: Color(0xFFD4D4D8),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (!_expanded) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF8E8E93),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: const Color(0xFF8E8E93),
                ),
              ],
            ),
            if (_expanded) ...[
              const SizedBox(height: 8),
              ...widget.annotations.map((text) => Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.only(left: 10),
                    decoration: const BoxDecoration(
                      border: Border(
                        left: BorderSide(color: Color(0xFF52525B), width: 2.5),
                      ),
                    ),
                    child: Text(
                      text,
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 13,
                        height: 1.45,
                      ),
                    ),
                  )),
            ],
          ],
        ),
      ),
    );
  }
}

class QuickQuestionData {
  final String id;
  final String question;
  final List<String> options;
  final PromptRequest? rpcPrompt;

  const QuickQuestionData({
    required this.id,
    required this.question,
    required this.options,
    this.rpcPrompt,
  });
}

/// Interactive "问题" card right above the composer, matching Codex Desktop.
class InteractiveQuestionCard extends StatefulWidget {
  final QuickQuestionData data;
  final ValueChanged<String> onSubmit;
  final VoidCallback onSkip;

  const InteractiveQuestionCard({
    super.key,
    required this.data,
    required this.onSubmit,
    required this.onSkip,
  });

  @override
  State<InteractiveQuestionCard> createState() =>
      _InteractiveQuestionCardState();
}

class _InteractiveQuestionCardState extends State<InteractiveQuestionCard> {
  int? _selectedIndex;
  final TextEditingController _customCtrl = TextEditingController();

  @override
  void didUpdateWidget(covariant InteractiveQuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data.id != oldWidget.data.id) {
      _selectedIndex = null;
      _customCtrl.clear();
    }
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final custom = _customCtrl.text.trim();
    if (custom.isNotEmpty) {
      HapticFeedback.lightImpact();
      widget.onSubmit(custom);
      return;
    }
    if (_selectedIndex != null &&
        _selectedIndex! >= 0 &&
        _selectedIndex! < widget.data.options.length) {
      HapticFeedback.lightImpact();
      widget.onSubmit(widget.data.options[_selectedIndex!]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSend =
        _selectedIndex != null || _customCtrl.text.trim().isNotEmpty;

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A1D),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF2E2E33), width: 0.9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.help_outline_rounded,
                  size: 16, color: Color(0xFFA1A1AA)),
              const SizedBox(width: 6),
              const Text(
                '问题',
                style: TextStyle(
                  color: Color(0xFFD4D4D8),
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '关闭',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: EdgeInsets.zero,
                onPressed: widget.onSkip,
                icon: const Icon(Icons.close_rounded,
                    size: 18, color: Color(0xFF8E8E93)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            widget.data.question,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFF4F4F5),
              fontSize: 14,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 10),
          ...List.generate(widget.data.options.length, (i) {
            final selected = _selectedIndex == i;
            return GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() {
                  _selectedIndex = i;
                  _customCtrl.clear();
                });
              },
              child: AnimatedContainer(
                duration: EinkTheme.animDurationFor(
                  context,
                  const Duration(milliseconds: 120),
                ),
                margin: const EdgeInsets.only(bottom: 7),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: selected
                      ? const Color(0xFF2E2E35)
                      : const Color(0xFF131316),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected
                        ? const Color(0xFFA5B4FC)
                        : const Color(0xFF27272B),
                    width: selected ? 1.1 : 0.8,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFFA5B4FC)
                            : const Color(0xFF27272B),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          color: selected ? Colors.black : const Color(0xFFA1A1AA),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.data.options[i],
                        style: TextStyle(
                          color: selected ? Colors.white : const Color(0xFFE4E4E7),
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 2),
          Row(
            children: [
              const Icon(Icons.edit_outlined,
                  size: 15, color: Color(0xFF8E8E93)),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _customCtrl,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: const InputDecoration(
                    hintText: '或自行撰写回复',
                    hintStyle:
                        TextStyle(color: Color(0xFF71717A), fontSize: 13.5),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 8),
                  ),
                  onChanged: (v) {
                    if (v.isNotEmpty && _selectedIndex != null) {
                      setState(() => _selectedIndex = null);
                    } else {
                      setState(() {});
                    }
                  },
                  onSubmitted: (_) {
                    if (canSend) _submit();
                  },
                ),
              ),
              TextButton(
                onPressed: widget.onSkip,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFFA1A1AA),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                child: const Text('跳过', style: TextStyle(fontSize: 13)),
              ),
              const SizedBox(width: 4),
              ElevatedButton(
                onPressed: canSend ? _submit : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  disabledBackgroundColor: const Color(0xFF2D2D32),
                  disabledForegroundColor: const Color(0xFF71717A),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  minimumSize: const Size(0, 34),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                child: const Text('发送',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
