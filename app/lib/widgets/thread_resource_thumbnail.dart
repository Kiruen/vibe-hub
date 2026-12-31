import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/thread_resources.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';

class ThreadResourceThumbnail extends StatefulWidget {
  const ThreadResourceThumbnail({
    super.key,
    required this.client,
    required this.hostId,
    required this.resource,
  });

  final CodexClient client;
  final String hostId;
  final ThreadResource resource;

  @override
  State<ThreadResourceThumbnail> createState() =>
      _ThreadResourceThumbnailState();
}

class _ThreadResourceThumbnailState extends State<ThreadResourceThumbnail> {
  static const _appChannel = MethodChannel('com.capable.vibe_hub/app');
  static const _width = 68.0;
  static const _height = 46.0;

  ThreadResource get resource => widget.resource;
  String? get _webUrl {
    final uri = Uri.tryParse(resource.target);
    return uri != null && (uri.scheme == 'https' || uri.scheme == 'http')
        ? resource.target
        : null;
  }

  late final Future<Uint8List?> _bytes = _load();

  Future<Uint8List?> _load() async {
    try {
      final attachment = resource.attachment;
      if (resource.isVideo) {
        if (!Platform.isAndroid || resource.target.isEmpty) return null;
        final url =
            _webUrl ??
            widget.client.fileStreamUrl(widget.hostId, resource.target);
        if (url != null) {
          final frame = await _appChannel.invokeMethod<Uint8List>(
            'videoThumb',
            {'url': url},
          );
          if (frame != null) return frame;
        }
        if (!mounted || _webUrl != null) return null;
        // A relay can read short clips through the same authorized, bounded file API.
        final bytes = await widget.client.downloadFileBytes(
          widget.hostId,
          resource.target,
          maxBytes: 6 * 1024 * 1024,
        );
        if (!mounted) return null;
        final dir = await Directory.systemTemp.createTemp('vibe_video_thumb_');
        try {
          final file = await File('${dir.path}/clip').writeAsBytes(bytes);
          return await _appChannel.invokeMethod<Uint8List>('videoThumb', {
            'path': file.path,
          });
        } finally {
          try {
            await File('${dir.path}/clip').delete();
          } on FileSystemException {
            // The write may have failed before the clip was created.
          }
          await dir.delete();
        }
      }
      final local = attachment?.localBytes;
      if (local != null && local.isNotEmpty) return Uint8List.fromList(local);
      final inline = attachment?.url;
      if (inline != null && inline.startsWith('data:image/')) {
        return UriData.parse(inline).contentAsBytes();
      }
      if (resource.target.isEmpty) return null;
      final bytes = await widget.client.readMedia(
        widget.hostId,
        resource.target,
      );
      if (bytes != null) return bytes;
      if (!mounted) return null;
      return widget.client.downloadFileBytes(
        widget.hostId,
        resource.target,
        maxBytes: 8 * 1024 * 1024,
      );
    } catch (_) {
      return null;
    }
  }

  Widget _placeholder() => Icon(
    resource.isVideo ? Icons.movie_outlined : Icons.image_outlined,
    size: 20,
    color: const Color(0xff93c5fd),
  );

  @override
  Widget build(BuildContext context) {
    final web = _webUrl;
    final svg = (Uri.tryParse(resource.target)?.path ?? resource.target)
        .toLowerCase()
        .endsWith('.svg');
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ColoredBox(
        color: const Color(0xff202127),
        child: SizedBox(
          width: _width,
          height: _height,
          child: EinkPhotoGuard(
            child: web != null && !resource.isVideo
                ? svg
                      ? SvgPicture.network(
                          web,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _placeholder(),
                        )
                      : Image.network(
                          web,
                          fit: BoxFit.cover,
                          cacheWidth: 200,
                          errorBuilder: (_, _, _) => _placeholder(),
                        )
                : FutureBuilder<Uint8List?>(
                    future: _bytes,
                    builder: (context, snapshot) {
                      final bytes = snapshot.data;
                      if (bytes == null || bytes.isEmpty) return _placeholder();
                      if (svg) {
                        return SvgPicture.string(
                          utf8.decode(bytes, allowMalformed: true),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _placeholder(),
                        );
                      }
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            bytes,
                            fit: BoxFit.cover,
                            cacheWidth: 200,
                            errorBuilder: (_, _, _) => _placeholder(),
                          ),
                          if (resource.isVideo)
                            const Center(
                              child: Icon(
                                Icons.play_circle_fill,
                                color: Colors.white,
                                size: 22,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
