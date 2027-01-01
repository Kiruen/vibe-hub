import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import '../services/codex_client.dart';
import '../models/preview_path.dart';
import '../services/eink_mode.dart';
import 'attachment_widgets.dart';
import 'codex_spinner.dart';
import 'rich_markdown.dart';

/// Opens a rich modal preview sheet for any remote file path on [hostId].
Future<void> showFilePreviewSheet({
  required BuildContext context,
  required CodexClient client,
  required String hostId,
  required String path,
  required String label,
  void Function(String text, String? href)? onTapLink,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF121215),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.80,
      minChildSize: 0.42,
      maxChildSize: 0.95,
      builder: (_, scrollController) => FilePreviewSheet(
        client: client,
        hostId: hostId,
        path: previewPath(path),
        label: label,
        scrollController: scrollController,
        onTapLink: onTapLink,
      ),
    ),
  );
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _formatDuration(Duration d) {
  if (d.inSeconds < 0) d = Duration.zero;
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// Client-side fallback classifier in case an older bridge doesn't return `kind`.
String _inferKind(Map<String, dynamic> meta, String path) {
  final rawKind = meta['kind']?.toString().trim().toLowerCase();
  if (rawKind != null && rawKind.isNotEmpty && rawKind != 'unknown') {
    return rawKind;
  }
  if (meta['isBinary'] == true) return 'binary';
  final name = (meta['name']?.toString() ?? path).toLowerCase();
  final dot = name.lastIndexOf('.');
  final ext = dot >= 0 ? name.substring(dot) : '';
  const video = {
    '.mp4', '.m4v', '.mov', '.webm', '.mkv', '.avi', '.3gp', '.flv', '.wmv',
    '.ogv', '.mts', '.m2ts',
  };
  const audio = {
    '.mp3', '.wav', '.m4a', '.aac', '.ogg', '.opus', '.flac', '.wma', '.amr',
    '.oga', '.aiff', '.aif',
  };
  const image = {
    '.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.ico', '.heic', '.heif',
    '.avif', '.tif', '.tiff',
  };
  if (video.contains(ext)) return 'video';
  if (audio.contains(ext)) return 'audio';
  if (ext == '.svg') return 'svg';
  if (image.contains(ext)) return 'image';
  if (ext == '.pdf') return 'pdf';
  if (ext == '.html' || ext == '.htm') return 'html';
  if (ext == '.md' || ext == '.markdown' || ext == '.mdx') return 'markdown';
  if ({'.json', '.jsonl', '.yaml', '.yml', '.toml', '.xml', '.csv', '.tsv'}
      .contains(ext)) {
    return 'data';
  }
  const binary = {
    '.zip', '.tar', '.gz', '.7z', '.rar', '.exe', '.dll', '.apk', '.so',
    '.dylib', '.bin', '.db', '.sqlite', '.sqlite3', '.doc', '.docx', '.xls',
    '.xlsx', '.ppt', '.pptx', '.ttf', '.otf', '.woff', '.woff2',
  };
  if (binary.contains(ext)) return 'binary';

  final content = meta['content']?.toString() ?? '';
  if (content.contains('\u0000') || content.contains('\uFFFD')) {
    final repl = '\uFFFD'.allMatches(content).length;
    if (content.contains('\u0000') ||
        (content.isNotEmpty && repl / content.length > 0.05)) {
      return 'binary';
    }
  }
  return 'text';
}

(IconData, Color, String) _kindStyle(String kind) {
  switch (kind) {
    case 'video':
      return (Icons.videocam_rounded, const Color(0xFF38BDF8), '视频');
    case 'audio':
      return (Icons.audiotrack_rounded, const Color(0xFF34D399), '音频');
    case 'image':
      return (Icons.image_rounded, const Color(0xFFC084FC), '图片');
    case 'svg':
      return (Icons.draw_rounded, const Color(0xFFC084FC), 'SVG 矢量图');
    case 'pdf':
      return (Icons.picture_as_pdf_rounded, const Color(0xFFFB7185), 'PDF 文档');
    case 'markdown':
      return (Icons.article_rounded, const Color(0xFFA5B4FC), 'Markdown');
    case 'html':
      return (Icons.html_rounded, const Color(0xFFFB923C), 'HTML 页面');
    case 'code':
      return (Icons.code_rounded, const Color(0xFFFBBF24), '代码');
    case 'data':
      return (Icons.data_object_rounded, const Color(0xFF60A5FA), '数据');
    case 'binary':
      return (Icons.insert_drive_file_rounded, const Color(0xFF94A3B8), '二进制文件');
    default:
      return (Icons.description_outlined, const Color(0xFFA5B4FC), '文本');
  }
}

class FilePreviewSheet extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final String path;
  final String label;
  final ScrollController scrollController;
  final void Function(String text, String? href)? onTapLink;

  const FilePreviewSheet({
    super.key,
    required this.client,
    required this.hostId,
    required this.path,
    required this.label,
    required this.scrollController,
    this.onTapLink,
  });

  @override
  State<FilePreviewSheet> createState() => _FilePreviewSheetState();
}

class _FilePreviewSheetState extends State<FilePreviewSheet> {
  Map<String, dynamic>? _meta;
  String _kind = 'text';
  String? _error;
  bool _loading = true;
  bool _showSource = false;
  bool _wrapLines = true;
  bool _prettyJson = false;

  @override
  void initState() {
    super.initState();
    _kind = _inferKind(const {}, widget.path);
    _loadMeta();
  }

  Future<void> _loadMeta() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.client.readTextFile(widget.hostId, widget.path);
      if (!mounted) return;
      final kind = _inferKind(res, widget.path);
      setState(() {
        _meta = res;
        _kind = kind;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final message = e.toString().replaceFirst('Exception: ', '');
        _error = message.contains('无权访问')
            ? '主机未授权此路径，请确认文件在已授权的工作区内'
            : message.contains('ENOENT') || message.contains('文件不存在')
                ? '文件已移动或删除，请回到原消息确认路径'
                : message;
        _loading = false;
      });
    }
  }

  String get _resolvedPath => _meta?['path']?.toString() ?? widget.path;
  String get _fileName => _meta?['name']?.toString() ?? widget.label;
  int get _fileSize => (_meta?['size'] as num?)?.toInt() ?? 0;
  String get _mime => _meta?['mime']?.toString() ?? '';
  String get _content => _meta?['content']?.toString() ?? '';
  bool get _truncated => _meta?['truncated'] == true;
  bool get _isJson =>
      _fileName.toLowerCase().endsWith('.json') || _mime.contains('json');

  String? _streamUrl({bool download = false}) =>
      widget.client.fileStreamUrl(widget.hostId, _resolvedPath, download: download);

  void _copy(String text, {String message = '已复制到剪贴板'}) {
    Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: const Color(0xFF27272E),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _openExternal({bool download = false}) async {
    final url = _streamUrl(download: download);
    if (url == null) {
      _copy(_resolvedPath, message: '当前为中转模式，已复制文件路径');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri != null) {
      try {
        final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!ok && mounted) {
          _copy(url, message: '无法调用外部应用，已复制链接');
        }
      } catch (_) {
        if (mounted) {
          _copy(url, message: '无法调用外部应用，已复制链接');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final (icon, accent, kindLabel) = _kindStyle(_kind);
    final isTextual =
        _kind == 'text' || _kind == 'code' || _kind == 'data' ||
        _kind == 'markdown' || _kind == 'html' || _kind == 'svg';
    final canToggleSource = _kind == 'markdown' || _kind == 'svg';

    return Column(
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
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 18, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      _loading
                          ? '正在识别文件类型...'
                          : '$kindLabel${_fileSize > 0 ? ' · ${_formatBytes(_fileSize)}' : ''}${_truncated ? ' · 已截断前256KB' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF8E8E93),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (!_loading && _error == null && canToggleSource)
                IconButton(
                  tooltip: _showSource ? '切换到预览' : '查看源码',
                  icon: Icon(
                    _showSource ? Icons.visibility_rounded : Icons.code_rounded,
                    size: 19,
                    color: _showSource ? accent : const Color(0xFFA1A1AA),
                  ),
                  onPressed: () => setState(() => _showSource = !_showSource),
                ),
              if (!_loading && _error == null && _isJson)
                IconButton(
                  tooltip: _prettyJson ? '原始文本' : '格式化 JSON',
                  icon: Icon(
                    Icons.auto_fix_high_rounded,
                    size: 18,
                    color: _prettyJson ? accent : const Color(0xFFA1A1AA),
                  ),
                  onPressed: () => setState(() => _prettyJson = !_prettyJson),
                ),
              if (!_loading &&
                  _error == null &&
                  (_kind == 'code' || _kind == 'data' || _kind == 'text' || _kind == 'html'))
                IconButton(
                  tooltip: _wrapLines ? '关闭自动换行' : '开启自动换行',
                  icon: Icon(
                    Icons.wrap_text_rounded,
                    size: 18,
                    color: _wrapLines ? accent : const Color(0xFF71717A),
                  ),
                  onPressed: () => setState(() => _wrapLines = !_wrapLines),
                ),
              if (!_loading && _error == null && _streamUrl() != null)
                IconButton(
                  tooltip: '外部打开 / 下载',
                  icon: const Icon(Icons.open_in_new_rounded,
                      size: 18, color: Color(0xFF93C5FD)),
                  onPressed: () => _openExternal(),
                ),
              if (!_loading && _error == null)
                IconButton(
                  tooltip: isTextual ? '复制内容' : '复制路径',
                  icon: const Icon(Icons.copy_rounded,
                      size: 18, color: Color(0xFFA1A1AA)),
                  onPressed: () => _copy(
                    isTextual ? _content : _resolvedPath,
                    message: isTextual ? '已复制文件内容' : '已复制文件路径',
                  ),
                ),
              IconButton(
                icon: const Icon(Icons.close_rounded,
                    size: 20, color: Color(0xFF8E8E93)),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(color: Color(0xFF232328), height: 1),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CodexArcSpinner(size: 26, strokeWidth: 2.3),
      );
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded,
                  size: 40, color: Color(0xFFFB7185)),
              const SizedBox(height: 12),
              Text(
                '无法打开文件：$_error',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 14),
              ),
              const SizedBox(height: 8),
              SelectableText(
                widget.path,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF71717A),
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: _loadMeta,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF27272A),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _copy(widget.path, message: '已复制路径'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFA1A1AA),
                      side: const BorderSide(color: Color(0xFF3F3F46)),
                    ),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制路径'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    switch (_kind) {
      case 'video':
        return _RemoteVideoPlayer(
          client: widget.client,
          hostId: widget.hostId,
          path: _resolvedPath,
          fileName: _fileName,
          fileSize: _fileSize,
          mime: _mime,
          streamUrl: _streamUrl(),
          onOpenExternal: () => _openExternal(),
          onCopyPath: () => _copy(_resolvedPath, message: '已复制文件路径'),
        );
      case 'audio':
        return _RemoteAudioPlayer(
          client: widget.client,
          hostId: widget.hostId,
          path: _resolvedPath,
          fileName: _fileName,
          fileSize: _fileSize,
          mime: _mime,
          streamUrl: _streamUrl(),
          onOpenExternal: () => _openExternal(),
          onCopyPath: () => _copy(_resolvedPath, message: '已复制文件路径'),
        );
      case 'image':
        return _RemoteImagePreview(
          client: widget.client,
          hostId: widget.hostId,
          path: _resolvedPath,
          fileName: _fileName,
          fileSize: _fileSize,
          mime: _mime,
          streamUrl: _streamUrl(),
          onOpenExternal: () => _openExternal(),
        );
      case 'svg':
        if (!_showSource) {
          return _SvgPreview(svgContent: _content, fileName: _fileName);
        }
        return _buildTextView(_content);
      case 'markdown':
        if (!_showSource) {
          return SingleChildScrollView(
            controller: widget.scrollController,
            padding: const EdgeInsets.all(16),
            child: RichMarkdownView(
              data: _content,
              fontSize: 14.5,
              selectable: true,
              onTapLink: (t, h, _) => widget.onTapLink?.call(t, h),
            ),
          );
        }
        return _buildTextView(_content);
      case 'pdf':
      case 'binary':
        return _BinaryFileCard(
          kind: _kind,
          fileName: _fileName,
          path: _resolvedPath,
          fileSize: _fileSize,
          mime: _mime,
          streamUrl: _streamUrl(),
          onOpenExternal: () => _openExternal(download: _kind != 'pdf'),
          onCopyPath: () => _copy(_resolvedPath, message: '已复制文件路径'),
        );
      case 'html':
      case 'code':
      case 'data':
      case 'text':
      default:
        var display = _content;
        if (_prettyJson && _isJson) {
          try {
            const encoder = JsonEncoder.withIndent('  ');
            display = encoder.convert(jsonDecode(_content));
          } catch (_) {
            // Keep original text if JSON is truncated/invalid
          }
        }
        return _buildTextView(display);
    }
  }

  Widget _buildTextView(String text) {
    final textWidget = SelectableText(
      text.isEmpty ? '（空文件）' : text,
      style: const TextStyle(
        color: Color(0xFFE4E4E7),
        fontFamily: 'monospace',
        fontSize: 12.5,
        height: 1.55,
      ),
    );
    if (_wrapLines) {
      return SingleChildScrollView(
        controller: widget.scrollController,
        padding: const EdgeInsets.all(16),
        child: SizedBox(width: double.infinity, child: textWidget),
      );
    }
    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: textWidget,
      ),
    );
  }
}

// ────────────────────────── Video Player ──────────────────────────

String _formatSpeed(double speed) =>
    '${speed == speed.roundToDouble() ? speed.toInt() : speed}x';

const List<double> _kPlaybackSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

Future<void> _showSpeedPickerSheet(
  BuildContext context, {
  required double currentSpeed,
  required ValueChanged<double> onSelected,
  Color accent = const Color(0xFF38BDF8),
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF18181D),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFF3A3A3C),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '播放倍速',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _kPlaybackSpeeds.map((s) {
                final selected = (s - currentSpeed).abs() < 0.01;
                return ChoiceChip(
                  label: Text(_formatSpeed(s)),
                  selected: selected,
                  onSelected: (_) {
                    onSelected(s);
                    Navigator.pop(ctx);
                  },
                  selectedColor: accent.withValues(alpha: 0.25),
                  backgroundColor: const Color(0xFF27272A),
                  side: BorderSide(
                    color: selected ? accent : const Color(0xFF3F3F46),
                  ),
                  labelStyle: TextStyle(
                    color: selected ? accent : const Color(0xFFE4E4E7),
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            const Text(
              '提示：播放时长按视频画面可临时 2x（当前 ≥2x 时为 3x）加速，松手恢复。',
              style: TextStyle(color: Color(0xFF8E8E93), fontSize: 11.5),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _buildBoostBadge(double boostSpeed) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(
        color: const Color(0xFF38BDF8).withValues(alpha: 0.65),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.fast_forward_rounded,
            color: Color(0xFF38BDF8), size: 17),
        const SizedBox(width: 5),
        Text(
          '长按 ${_formatSpeed(boostSpeed)} 加速中',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _RemoteVideoPlayer extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final String path;
  final String fileName;
  final int fileSize;
  final String mime;
  final String? streamUrl;
  final VoidCallback onOpenExternal;
  final VoidCallback onCopyPath;

  const _RemoteVideoPlayer({
    required this.client,
    required this.hostId,
    required this.path,
    required this.fileName,
    required this.fileSize,
    required this.mime,
    required this.streamUrl,
    required this.onOpenExternal,
    required this.onCopyPath,
  });

  @override
  State<_RemoteVideoPlayer> createState() => _RemoteVideoPlayerState();
}

class _RemoteVideoPlayerState extends State<_RemoteVideoPlayer> {
  VideoPlayerController? _controller;
  bool _disposed = false;
  bool _initializing = true;
  bool _downloading = false;
  int _downloaded = 0;
  int _total = 0;
  String? _error;
  String _sourceLabel = '';
  double _speed = 1.0;
  bool _longPressBoosting = false;
  double _boostSpeed = 2.0;
  bool _muted = false;
  bool _showControls = true;
  bool _dragging = false;
  double _dragSeconds = 0;

  @override
  void initState() {
    super.initState();
    _total = widget.fileSize;
    _initPlayer();
  }

  @override
  void dispose() {
    _disposed = true;
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _onTick() {
    if (!_disposed && mounted) setState(() {});
  }

  int _initGen = 0;

  Future<void> _initPlayer({bool forceCache = false}) async {
    final gen = ++_initGen;
    await _controller?.dispose();
    _controller = null;
    if (_disposed || gen != _initGen) return;
    setState(() {
      _initializing = true;
      _downloading = false;
      _error = null;
    });

    // 1. Try direct HTTP Range stream first (instant start + seek)
    if (!forceCache && widget.streamUrl != null) {
      VideoPlayerController? ctrl;
      try {
        ctrl = VideoPlayerController.networkUrl(
          Uri.parse(widget.streamUrl!),
        );
        await ctrl.initialize().timeout(const Duration(seconds: 12));
        if (_disposed || gen != _initGen) {
          await ctrl.dispose();
          return;
        }
        ctrl.addListener(_onTick);
        await ctrl.play();
        if (_disposed || !mounted || gen != _initGen) {
          ctrl.removeListener(_onTick);
          await ctrl.dispose();
          return;
        }
        setState(() {
          _controller = ctrl;
          _sourceLabel = '直连流式';
          _initializing = false;
        });
        return;
      } catch (_) {
        await ctrl?.dispose();
        // Fall through to relay chunk download cache
      }
    }

    // 2. Fallback: download via RPC chunks to temp cache file (works over relay)
    if (_disposed || gen != _initGen) return;
    setState(() {
      _downloading = true;
      _downloaded = 0;
    });
    VideoPlayerController? ctrl;
    try {
      final file = await widget.client.downloadFileToCache(
        widget.hostId,
        widget.path,
        fileName: widget.fileName,
        isCancelled: () => _disposed || gen != _initGen,
        onProgress: (got, total) {
          if (_disposed || !mounted || gen != _initGen) return;
          setState(() {
            _downloaded = got;
            if (total > 0) _total = total;
          });
        },
      );
      if (_disposed || gen != _initGen) return;
      ctrl = VideoPlayerController.file(file);
      await ctrl.initialize();
      if (_disposed || gen != _initGen) {
        await ctrl.dispose();
        return;
      }
      ctrl.addListener(_onTick);
      await ctrl.play();
      if (_disposed || !mounted || gen != _initGen) {
        ctrl.removeListener(_onTick);
        await ctrl.dispose();
        return;
      }
      setState(() {
        _controller = ctrl;
        _sourceLabel = '本地缓存';
        _downloading = false;
        _initializing = false;
      });
    } catch (e) {
      await ctrl?.dispose();
      if (_disposed || !mounted || gen != _initGen) return;
      setState(() {
        _downloading = false;
        _initializing = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _setSpeed(double next) {
    _speed = next;
    if (!_longPressBoosting) {
      _controller?.setPlaybackSpeed(next);
    }
    setState(() {});
  }

  void _pickSpeed() {
    _showSpeedPickerSheet(
      context,
      currentSpeed: _speed,
      onSelected: _setSpeed,
    );
  }

  void _startLongPressBoost() {
    final c = _controller;
    if (c == null || !c.value.isPlaying || _longPressBoosting) return;
    HapticFeedback.lightImpact();
    final target = _speed >= 2.0 ? 3.0 : 2.0;
    _longPressBoosting = true;
    _boostSpeed = target;
    c.setPlaybackSpeed(target);
    setState(() {});
  }

  void _endLongPressBoost() {
    if (!_longPressBoosting) return;
    _longPressBoosting = false;
    _controller?.setPlaybackSpeed(_speed);
    if (mounted) setState(() {});
  }

  void _toggleMute() {
    _muted = !_muted;
    _controller?.setVolume(_muted ? 0.0 : 1.0);
    setState(() {});
  }

  void _seekRelative(int seconds) {
    final c = _controller;
    if (c == null) return;
    final target = c.value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > c.value.duration ? c.value.duration : target);
    c.seekTo(clamped);
  }

  Future<void> _openFullscreen({bool? forceLandscape}) async {
    final c = _controller;
    if (c == null) return;
    _endLongPressBoost();
    final isLandscapeVideo = c.value.aspectRatio > 1.05;
    final startLandscape = forceLandscape ?? isLandscapeVideo;
    final updatedSpeed = await Navigator.of(context).push<double>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _FullscreenVideoPage(
          controller: c,
          title: widget.fileName,
          initialSpeed: _speed,
          startLandscape: startLandscape,
        ),
      ),
    );
    if (mounted && updatedSpeed != null) {
      setState(() {
        _speed = updatedSpeed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      final ratio = (_total > 0) ? (_downloaded / _total).clamp(0.0, 1.0) : null;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CodexArcSpinner(size: 30, strokeWidth: 2.5),
              const SizedBox(height: 16),
              Text(
                _downloading ? '正在通过中转缓存视频...' : '正在缓冲视频流...',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
              if (_downloading) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: 220,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 5,
                      backgroundColor: const Color(0xFF27272A),
                      color: const Color(0xFF38BDF8),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _total > 0
                      ? '${_formatBytes(_downloaded)} / ${_formatBytes(_total)} (${((ratio ?? 0) * 100).round()}%)'
                      : _formatBytes(_downloaded),
                  style: const TextStyle(
                      color: Color(0xFFA1A1AA), fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (_error != null || _controller == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off_rounded,
                  size: 44, color: Color(0xFFFB7185)),
              const SizedBox(height: 12),
              Text(
                '视频无法播放：${_error ?? "未知错误"}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 14),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _initPlayer(),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0EA5E9),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                  if (widget.streamUrl != null)
                    OutlinedButton.icon(
                      onPressed: widget.onOpenExternal,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF93C5FD),
                        side: const BorderSide(color: Color(0xFF3F3F46)),
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: const Text('外部播放器打开'),
                    ),
                  OutlinedButton.icon(
                    onPressed: widget.onCopyPath,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFA1A1AA),
                      side: const BorderSide(color: Color(0xFF3F3F46)),
                    ),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制路径'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final c = _controller!;
    final val = c.value;
    final durSec = val.duration.inMilliseconds / 1000.0;
    final posSec = _dragging
        ? _dragSeconds
        : (val.position.inMilliseconds / 1000.0).clamp(0.0, durSec > 0 ? durSec : 1.0);

    return Column(
      children: [
        Expanded(
          child: Container(
            color: Colors.black,
            width: double.infinity,
            child: GestureDetector(
              onTap: () => setState(() => _showControls = !_showControls),
              onLongPressStart: (_) => _startLongPressBoost(),
              onLongPressEnd: (_) => _endLongPressBoost(),
              onLongPressCancel: _endLongPressBoost,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Center(
                    child: AspectRatio(
                      aspectRatio:
                          val.aspectRatio > 0 ? val.aspectRatio : 16 / 9,
                      child: VideoPlayer(c),
                    ),
                  ),
                  if (_longPressBoosting)
                    Positioned(
                      top: 14,
                      child: _buildBoostBadge(_boostSpeed),
                    ),
                  if (val.isBuffering)
                    const CodexArcSpinner(size: 32, strokeWidth: 2.6),
                  if (_showControls && !val.isPlaying)
                    GestureDetector(
                      onTap: () => c.play(),
                      child: Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.35),
                          ),
                        ),
                        child: const Icon(Icons.play_arrow_rounded,
                            color: Colors.white, size: 38),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        // Bottom control deck
        Container(
          color: const Color(0xFF16161B),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      _formatDuration(
                          Duration(milliseconds: (posSec * 1000).round())),
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 11.5,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6),
                          activeTrackColor: const Color(0xFF38BDF8),
                          inactiveTrackColor: const Color(0xFF3F3F46),
                          thumbColor: Colors.white,
                          overlayColor:
                              const Color(0xFF38BDF8).withValues(alpha: 0.2),
                        ),
                        child: Slider(
                          value: durSec > 0 ? posSec.clamp(0.0, durSec) : 0.0,
                          min: 0.0,
                          max: durSec > 0 ? durSec : 1.0,
                          onChangeStart: (v) => setState(() {
                            _dragging = true;
                            _dragSeconds = v;
                          }),
                          onChanged: (v) => setState(() => _dragSeconds = v),
                          onChangeEnd: (v) {
                            _dragging = false;
                            c.seekTo(
                                Duration(milliseconds: (v * 1000).round()));
                          },
                        ),
                      ),
                    ),
                    Text(
                      _formatDuration(val.duration),
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 11.5,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.replay_10_rounded,
                          color: Color(0xFFE4E4E7)),
                      onPressed: () => _seekRelative(-10),
                    ),
                    IconButton(
                      iconSize: 32,
                      icon: Icon(
                        val.isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () =>
                          val.isPlaying ? c.pause() : c.play(),
                    ),
                    IconButton(
                      icon: const Icon(Icons.forward_10_rounded,
                          color: Color(0xFFE4E4E7)),
                      onPressed: () => _seekRelative(10),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF27272A),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _sourceLabel,
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: _pickSpeed,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(42, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        foregroundColor: _speed != 1.0
                            ? const Color(0xFF38BDF8)
                            : Colors.white,
                      ),
                      child: Text(
                        _formatSpeed(_speed),
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: '静音',
                      icon: Icon(
                        _muted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        color: const Color(0xFFA1A1AA),
                        size: 20,
                      ),
                      onPressed: _toggleMute,
                    ),
                    IconButton(
                      tooltip: '横屏全屏播放',
                      icon: const Icon(Icons.screen_rotation_rounded,
                          color: Color(0xFFA1A1AA), size: 19),
                      onPressed: () => _openFullscreen(forceLandscape: true),
                    ),
                    IconButton(
                      tooltip: '全屏',
                      icon: const Icon(Icons.fullscreen_rounded,
                          color: Color(0xFFA1A1AA), size: 22),
                      onPressed: () => _openFullscreen(),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FullscreenVideoPage extends StatefulWidget {
  final VideoPlayerController controller;
  final String title;
  final double initialSpeed;
  final bool startLandscape;

  const _FullscreenVideoPage({
    required this.controller,
    required this.title,
    required this.initialSpeed,
    this.startLandscape = false,
  });

  @override
  State<_FullscreenVideoPage> createState() => _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends State<_FullscreenVideoPage> {
  bool _showOverlay = true;
  late bool _isLandscape;
  late double _speed;
  bool _longPressBoosting = false;
  double _boostSpeed = 2.0;
  bool _einkMode = false;

  @override
  void initState() {
    super.initState();
    _speed = widget.initialSpeed;
    _isLandscape = widget.startLandscape;
    widget.controller.addListener(_tick);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _applyOrientation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _einkMode = EinkScope.isEnabled(context);
  }

  @override
  void dispose() {
    if (_longPressBoosting) {
      widget.controller.setPlaybackSpeed(_speed);
    }
    widget.controller.removeListener(_tick);
    if (_einkMode) {
      EinkTheme.applySystemOverlay(einkMode: true);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  void _applyOrientation() {
    if (_isLandscape) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  void _toggleOrientation() {
    setState(() => _isLandscape = !_isLandscape);
    _applyOrientation();
  }

  void _setSpeed(double next) {
    _speed = next;
    if (!_longPressBoosting) {
      widget.controller.setPlaybackSpeed(next);
    }
    setState(() {});
  }

  void _pickSpeed() {
    _showSpeedPickerSheet(
      context,
      currentSpeed: _speed,
      onSelected: _setSpeed,
    );
  }

  void _startLongPressBoost() {
    if (!widget.controller.value.isPlaying || _longPressBoosting) return;
    HapticFeedback.lightImpact();
    final target = _speed >= 2.0 ? 3.0 : 2.0;
    _longPressBoosting = true;
    _boostSpeed = target;
    widget.controller.setPlaybackSpeed(target);
    setState(() {});
  }

  void _endLongPressBoost() {
    if (!_longPressBoosting) return;
    _longPressBoosting = false;
    widget.controller.setPlaybackSpeed(_speed);
    if (mounted) setState(() {});
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final val = c.value;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _speed);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          onTap: () => setState(() => _showOverlay = !_showOverlay),
          onLongPressStart: (_) => _startLongPressBoost(),
          onLongPressEnd: (_) => _endLongPressBoost(),
          onLongPressCancel: _endLongPressBoost,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: val.aspectRatio > 0 ? val.aspectRatio : 16 / 9,
                  child: VideoPlayer(c),
                ),
              ),
              if (_longPressBoosting)
                Positioned(
                  top: _isLandscape ? 16 : 52,
                  child: _buildBoostBadge(_boostSpeed),
                ),
              if (_showOverlay)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.7),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.close_rounded,
                                color: Colors.white),
                            onPressed: () => Navigator.pop(context, _speed),
                          ),
                          Expanded(
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 14),
                            ),
                          ),
                          IconButton(
                            tooltip: _isLandscape ? '切换为竖屏' : '切换为横屏',
                            icon: const Icon(Icons.screen_rotation_rounded,
                                color: Colors.white),
                            onPressed: _toggleOrientation,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_showOverlay)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.75),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: Icon(
                              val.isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 28,
                            ),
                            onPressed: () =>
                                val.isPlaying ? c.pause() : c.play(),
                          ),
                          Text(
                            _formatDuration(val.position),
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12),
                          ),
                          Expanded(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              child: VideoProgressIndicator(
                                c,
                                allowScrubbing: true,
                                colors: const VideoProgressColors(
                                  playedColor: Color(0xFF38BDF8),
                                  bufferedColor: Colors.white24,
                                  backgroundColor: Colors.white12,
                                ),
                              ),
                            ),
                          ),
                          Text(
                            _formatDuration(val.duration),
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: _pickSpeed,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(42, 34),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              foregroundColor: _speed != 1.0
                                  ? const Color(0xFF38BDF8)
                                  : Colors.white,
                            ),
                            child: Text(
                              _formatSpeed(_speed),
                              style: const TextStyle(
                                  fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          IconButton(
                            tooltip: _isLandscape ? '竖屏' : '横屏',
                            icon: Icon(
                              _isLandscape
                                  ? Icons.stay_current_portrait_rounded
                                  : Icons.stay_current_landscape_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                            onPressed: _toggleOrientation,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ────────────────────────── Audio Player ──────────────────────────

class _RemoteAudioPlayer extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final String path;
  final String fileName;
  final int fileSize;
  final String mime;
  final String? streamUrl;
  final VoidCallback onOpenExternal;
  final VoidCallback onCopyPath;

  const _RemoteAudioPlayer({
    required this.client,
    required this.hostId,
    required this.path,
    required this.fileName,
    required this.fileSize,
    required this.mime,
    required this.streamUrl,
    required this.onOpenExternal,
    required this.onCopyPath,
  });

  @override
  State<_RemoteAudioPlayer> createState() => _RemoteAudioPlayerState();
}

class _RemoteAudioPlayerState extends State<_RemoteAudioPlayer> {
  final AudioPlayer _player = AudioPlayer();
  final List<StreamSubscription> _subs = [];
  bool _disposed = false;
  bool _initializing = true;
  bool _downloading = false;
  int _downloaded = 0;
  int _total = 0;
  String? _error;
  String _sourceLabel = '';

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _speed = 1.0;
  bool _loop = false;
  bool _dragging = false;
  double _dragSeconds = 0;

  @override
  void initState() {
    super.initState();
    _total = widget.fileSize;
    _subs.add(_player.onPlayerStateChanged.listen((s) {
      if (!_disposed && mounted) setState(() => _state = s);
    }));
    _subs.add(_player.onPositionChanged.listen((p) {
      if (!_disposed && mounted && !_dragging) setState(() => _position = p);
    }));
    _subs.add(_player.onDurationChanged.listen((d) {
      if (!_disposed && mounted) setState(() => _duration = d);
    }));
    _initAudio();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }

  Future<void> _initAudio({bool forceCache = false}) async {
    if (_disposed) return;
    setState(() {
      _initializing = true;
      _downloading = false;
      _error = null;
    });

    if (!forceCache && widget.streamUrl != null) {
      try {
        await _player
            .play(UrlSource(widget.streamUrl!))
            .timeout(const Duration(seconds: 12));
        if (_disposed) return;
        setState(() {
          _sourceLabel = '直连流式';
          _initializing = false;
        });
        return;
      } catch (_) {
        await _player.stop();
        // Fall through to relay chunk download
      }
    }

    if (_disposed) return;
    setState(() {
      _downloading = true;
      _downloaded = 0;
    });
    try {
      final file = await widget.client.downloadFileToCache(
        widget.hostId,
        widget.path,
        fileName: widget.fileName,
        isCancelled: () => _disposed,
        onProgress: (got, total) {
          if (_disposed || !mounted) return;
          setState(() {
            _downloaded = got;
            if (total > 0) _total = total;
          });
        },
      );
      if (_disposed) return;
      await _player.play(DeviceFileSource(file.path));
      if (_disposed) return;
      setState(() {
        _sourceLabel = '本地缓存';
        _downloading = false;
        _initializing = false;
      });
    } catch (e) {
      if (_disposed || !mounted) return;
      setState(() {
        _downloading = false;
        _initializing = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _pickSpeed() {
    _showSpeedPickerSheet(
      context,
      currentSpeed: _speed,
      accent: const Color(0xFF34D399),
      onSelected: (next) {
        _speed = next;
        _player.setPlaybackRate(next);
        setState(() {});
      },
    );
  }

  void _toggleLoop() {
    _loop = !_loop;
    _player.setReleaseMode(_loop ? ReleaseMode.loop : ReleaseMode.stop);
    setState(() {});
  }

  void _seekRelative(int seconds) {
    final target = _position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && target > _duration ? _duration : target);
    _player.seek(clamped);
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      final ratio = (_total > 0) ? (_downloaded / _total).clamp(0.0, 1.0) : null;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CodexArcSpinner(size: 30, strokeWidth: 2.5),
            const SizedBox(height: 16),
            Text(
              _downloading ? '正在通过中转缓存音频...' : '正在加载音频流...',
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            if (_downloading) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: 220,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 5,
                    backgroundColor: const Color(0xFF27272A),
                    color: const Color(0xFF34D399),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _total > 0
                    ? '${_formatBytes(_downloaded)} / ${_formatBytes(_total)}'
                    : _formatBytes(_downloaded),
                style:
                    const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
              ),
            ],
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.music_off_rounded,
                  size: 44, color: Color(0xFFFB7185)),
              const SizedBox(height: 12),
              Text(
                '音频无法播放：$_error',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 14),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: () => _initAudio(),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF10B981),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                  if (widget.streamUrl != null)
                    OutlinedButton.icon(
                      onPressed: widget.onOpenExternal,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF93C5FD),
                        side: const BorderSide(color: Color(0xFF3F3F46)),
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: const Text('外部打开'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final isPlaying = _state == PlayerState.playing;
    final durSec = _duration.inMilliseconds / 1000.0;
    final posSec = _dragging
        ? _dragSeconds
        : (_position.inMilliseconds / 1000.0)
            .clamp(0.0, durSec > 0 ? durSec : 1.0);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFF34D399).withValues(alpha: isPlaying ? 0.30 : 0.14),
                    const Color(0xFF1C1C22),
                  ],
                ),
                border: Border.all(
                  color: const Color(0xFF34D399).withValues(alpha: isPlaying ? 0.55 : 0.25),
                  width: 1.5,
                ),
              ),
              child: Icon(
                isPlaying ? Icons.graphic_eq_rounded : Icons.audiotrack_rounded,
                size: 52,
                color: const Color(0xFF34D399),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              widget.fileName,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$_sourceLabel · ${_formatBytes(widget.fileSize)}${widget.mime.isNotEmpty ? ' · ${widget.mime}' : ''}',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12),
            ),
            const SizedBox(height: 26),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 7),
                activeTrackColor: const Color(0xFF34D399),
                inactiveTrackColor: const Color(0xFF3F3F46),
                thumbColor: Colors.white,
              ),
              child: Slider(
                value: durSec > 0 ? posSec.clamp(0.0, durSec) : 0.0,
                min: 0.0,
                max: durSec > 0 ? durSec : 1.0,
                onChangeStart: (v) => setState(() {
                  _dragging = true;
                  _dragSeconds = v;
                }),
                onChanged: (v) => setState(() => _dragSeconds = v),
                onChangeEnd: (v) {
                  _dragging = false;
                  _player.seek(Duration(milliseconds: (v * 1000).round()));
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _formatDuration(
                        Duration(milliseconds: (posSec * 1000).round())),
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    _formatDuration(_duration),
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '循环播放',
                  icon: Icon(
                    Icons.repeat_rounded,
                    color: _loop
                        ? const Color(0xFF34D399)
                        : const Color(0xFF71717A),
                  ),
                  onPressed: _toggleLoop,
                ),
                const SizedBox(width: 8),
                IconButton(
                  iconSize: 30,
                  icon: const Icon(Icons.replay_10_rounded,
                      color: Color(0xFFE4E4E7)),
                  onPressed: () => _seekRelative(-10),
                ),
                const SizedBox(width: 10),
                Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    color: Color(0xFF34D399),
                    shape: BoxShape.circle,
                  ),
                  child: IconButton(
                    iconSize: 36,
                    icon: Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.black,
                    ),
                    onPressed: () async {
                      if (isPlaying) {
                        await _player.pause();
                      } else if (_state == PlayerState.completed) {
                        await _player.seek(Duration.zero);
                        await _player.resume();
                      } else {
                        await _player.resume();
                      }
                    },
                  ),
                ),
                const SizedBox(width: 10),
                IconButton(
                  iconSize: 30,
                  icon: const Icon(Icons.forward_10_rounded,
                      color: Color(0xFFE4E4E7)),
                  onPressed: () => _seekRelative(10),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _pickSpeed,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 36),
                    foregroundColor: _speed != 1.0
                        ? const Color(0xFF34D399)
                        : Colors.white,
                  ),
                  child: Text(
                    _formatSpeed(_speed),
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────── Image Preview ──────────────────────────

class _RemoteImagePreview extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final String path;
  final String fileName;
  final int fileSize;
  final String mime;
  final String? streamUrl;
  final VoidCallback onOpenExternal;

  const _RemoteImagePreview({
    required this.client,
    required this.hostId,
    required this.path,
    required this.fileName,
    required this.fileSize,
    required this.mime,
    required this.streamUrl,
    required this.onOpenExternal,
  });

  @override
  State<_RemoteImagePreview> createState() => _RemoteImagePreviewState();
}

class _RemoteImagePreviewState extends State<_RemoteImagePreview> {
  Uint8List? _bytes;
  bool _loading = true;
  bool _tryNetwork = true;
  int _downloaded = 0;
  String? _error;
  static const int _maxImageBytes = 25 * 1024 * 1024;

  @override
  void initState() {
    super.initState();
    _tryNetwork = widget.streamUrl != null;
    if (!_tryNetwork) {
      _loadViaRpc();
    } else {
      _loading = false;
    }
  }

  Future<Uint8List?> _ensureBytes() async {
    if (_bytes != null) return _bytes;
    final url = widget.streamUrl;
    if (url != null) {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
        try {
          final req = await http.getUrl(uri).timeout(const Duration(seconds: 15));
          final res = await req.close().timeout(const Duration(seconds: 15));
          if (res.statusCode >= 200 && res.statusCode < 300) {
            final builder = BytesBuilder(copy: false);
            await for (final chunk in res) {
              if (builder.length + chunk.length > _maxImageBytes) {
                throw Exception('图片超过 25MB 限制');
              }
              builder.add(chunk);
            }
            final bytes = builder.takeBytes();
            if (mounted) _bytes = bytes;
            return bytes;
          }
        } catch (_) {
          // Fallback to RPC below.
        } finally {
          http.close(force: true);
        }
      }
    }
    final bytes = await widget.client.downloadFileBytes(
      widget.hostId,
      widget.path,
      maxBytes: _maxImageBytes,
    );
    if (mounted) _bytes = bytes;
    return bytes;
  }

  Future<void> _openFull() async {
    final bytes = await _ensureBytes();
    if (!mounted || bytes == null) return;
    openImageLightbox(
      context,
      bytes: bytes,
      title: widget.fileName,
      remotePath: widget.path,
    );
  }

  void _openMenu() {
    showImageContextMenu(
      context: context,
      title: widget.fileName,
      bytes: _bytes,
      fileSizeBytes: widget.fileSize > 0 ? widget.fileSize : null,
      mime: widget.mime.isNotEmpty ? widget.mime : null,
      remotePath: widget.path,
      loadBytes: _ensureBytes,
      onViewFull: _openFull,
      onOpenExternal: widget.streamUrl != null ? widget.onOpenExternal : null,
    );
  }

  Future<void> _loadViaRpc() async {
    setState(() {
      _loading = true;
      _error = null;
      _downloaded = 0;
    });
    try {
      final bytes = await widget.client.downloadFileBytes(
        widget.hostId,
        widget.path,
        maxBytes: 25 * 1024 * 1024,
        onProgress: (got, _) {
          if (mounted) setState(() => _downloaded = got);
        },
      );
      if (!mounted) return;
      setState(() {
        _bytes = bytes;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CodexArcSpinner(size: 26, strokeWidth: 2.3),
            if (_downloaded > 0) ...[
              const SizedBox(height: 12),
              Text(
                '正在加载图片 ${_formatBytes(_downloaded)}...',
                style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
              ),
            ],
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Text(
          '图片加载失败：$_error',
          style: const TextStyle(color: Color(0xFFFB7185), fontSize: 13.5),
        ),
      );
    }

    final Widget imageWidget;
    if (_bytes != null) {
      imageWidget = EinkPhotoGuard(
        child: Image.memory(
          _bytes!,
          fit: BoxFit.contain,
          gaplessPlayback: true,
        ),
      );
    } else if (_tryNetwork && widget.streamUrl != null) {
      imageWidget = EinkPhotoGuard(
        child: Image.network(
          widget.streamUrl!,
          fit: BoxFit.contain,
          loadingBuilder: (_, child, progress) {
            if (progress == null) return child;
            return const Center(
              child: CodexArcSpinner(size: 26, strokeWidth: 2.3),
            );
          },
          errorBuilder: (_, __, ___) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _tryNetwork) {
                setState(() => _tryNetwork = false);
                _loadViaRpc();
              }
            });
            return const Center(
              child: CodexArcSpinner(size: 24, strokeWidth: 2.2),
            );
          },
        ),
      );
    } else {
      return const SizedBox.shrink();
    }

    return Container(
      color: const Color(0xFF0A0A0C),
      width: double.infinity,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: _openMenu,
        onSecondaryTap: _openMenu,
        onDoubleTap: _openFull,
        child: InteractiveViewer(
          minScale: 0.6,
          maxScale: 6.0,
          child: Center(child: imageWidget),
        ),
      ),
    );
  }
}

// ────────────────────────── SVG Preview ──────────────────────────

class _SvgPreview extends StatelessWidget {
  final String svgContent;
  final String fileName;

  const _SvgPreview({required this.svgContent, required this.fileName});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF0E0E12),
      width: double.infinity,
      child: InteractiveViewer(
        minScale: 0.5,
        maxScale: 6.0,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SvgPicture.string(
              prepareSvgForDarkTheme(svgContent),
              placeholderBuilder: (_) =>
                  const CodexArcSpinner(size: 24, strokeWidth: 2.2),
              errorBuilder: (_, _, _) => const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.broken_image_outlined, size: 32, color: Colors.white38),
                    SizedBox(height: 8),
                    Text('SVG 渲染失败', style: TextStyle(color: Colors.white54)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────── Binary / PDF Card ──────────────────────────

class _BinaryFileCard extends StatelessWidget {
  final String kind;
  final String fileName;
  final String path;
  final int fileSize;
  final String mime;
  final String? streamUrl;
  final VoidCallback onOpenExternal;
  final VoidCallback onCopyPath;

  const _BinaryFileCard({
    required this.kind,
    required this.fileName,
    required this.path,
    required this.fileSize,
    required this.mime,
    required this.streamUrl,
    required this.onOpenExternal,
    required this.onCopyPath,
  });

  @override
  Widget build(BuildContext context) {
    final (icon, accent, kindLabel) = _kindStyle(kind);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: const Color(0xFF1A1A20),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFF2E2E36)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, size: 32, color: accent),
              ),
              const SizedBox(height: 16),
              Text(
                fileName,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  _infoChip(kindLabel, accent),
                  if (fileSize > 0)
                    _infoChip(_formatBytes(fileSize), const Color(0xFFA1A1AA)),
                ],
              ),
              if (mime.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  mime,
                  style: const TextStyle(
                      color: Color(0xFF71717A), fontSize: 11.5),
                ),
              ],
              const SizedBox(height: 12),
              SelectableText(
                path,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF8E8E93),
                  fontFamily: 'monospace',
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                kind == 'pdf'
                    ? '点击下方按钮在系统阅读器中打开或下载 PDF'
                    : '此文件为二进制格式，已跳过文本解码以避免乱码。',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFA1A1AA),
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (streamUrl != null)
                    FilledButton.icon(
                      onPressed: onOpenExternal,
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.black,
                      ),
                      icon: Icon(
                        kind == 'pdf'
                            ? Icons.open_in_new_rounded
                            : Icons.download_rounded,
                        size: 17,
                      ),
                      label: Text(kind == 'pdf' ? '外部打开' : '下载文件'),
                    ),
                  OutlinedButton.icon(
                    onPressed: onCopyPath,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFE4E4E7),
                      side: const BorderSide(color: Color(0xFF3F3F46)),
                    ),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制路径'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
