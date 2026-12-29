import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/app_updater.dart';

Future<void> showUpdateDialog(
  BuildContext context,
  UpdateReleaseInfo info,
) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(info: info),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.info});
  final UpdateReleaseInfo info;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  bool _ignoring = false;
  double _progress = 0;
  int _received = 0;
  int _total = 0;
  String? _error;
  File? _downloadedFile;
  static final _changelogLineRe = RegExp(
    r'^\s*\*{0,2}Full Changelog\*{0,2}\s*:',
    caseSensitive: false,
  );

  @override
  void initState() {
    super.initState();
    AppUpdater.getCachedApk(widget.info).then((file) {
      if (file != null && mounted) {
        setState(() => _downloadedFile = file);
      }
    }).catchError((_) {});
  }

  Future<void> _openExternalUrl(String raw) async {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !const {'http', 'https'}.contains(uri.scheme)) {
      if (mounted) {
        setState(() => _error = '无效的链接地址');
      }
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '无法打开浏览器');
      }
    }
  }

  String _fmtBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _startDownloadAndInstall() async {
    setState(() {
      _downloading = true;
      _error = null;
      _progress = 0;
      _received = 0;
      _total = widget.info.assetSize;
    });
    try {
      final file = _downloadedFile ??
          await AppUpdater.downloadApk(
            widget.info,
            onProgress: (p, rec, tot) {
              if (!mounted) return;
              setState(() {
                _progress = p;
                _received = rec;
                _total = tot;
              });
            },
          );
      _downloadedFile = file;
      if (!mounted) return;
      final canInstall = await AppUpdater.canInstallPackages();
      if (!canInstall) {
        setState(() {
          _downloading = false;
          _error = '请先允许 VibeHub 安装未知应用，授权后再次点击「立即安装」';
        });
        await AppUpdater.openInstallPermissionSettings();
        return;
      }
      final launched = await AppUpdater.installApk(file.path);
      if (!mounted) return;
      if (launched) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _downloading = false;
          _error = '未能调起系统安装器，可点击「浏览器打开」手动下载';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$e';
      });
    }
  }

  String _cleanReleaseNotes(String raw) {
    final lines = raw
        .split('\n')
        .where((l) => !_changelogLineRe.hasMatch(l))
        .toList();
    final cleaned = lines.join('\n').trim();
    return cleaned.isEmpty ? '日常修复与体验优化。' : cleaned;
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final sizeLabel = _fmtBytes(_total > 0 ? _total : info.assetSize);
    final notes = info.body.isNotEmpty ? _cleanReleaseNotes(info.body) : '';
    return PopScope(
      canPop: !_downloading,
      child: AlertDialog(
      scrollable: true,
      backgroundColor: const Color(0xFF16181F),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          const Icon(Icons.system_update_rounded, color: Color(0xFF2DD4BF), size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '发现新版本 ${info.tagName}',
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sizeLabel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '安装包：${info.assetName} ($sizeLabel)',
                  style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                ),
              ),
            if (notes.isNotEmpty)
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: SingleChildScrollView(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E2029),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: MarkdownBody(
                        data: notes,
                        shrinkWrap: true,
                        styleSheet: MarkdownStyleSheet(
                          p: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 12.5, height: 1.45),
                          h1: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                          h2: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w700),
                          h3: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5, fontWeight: FontWeight.w600),
                          strong: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                          listBullet: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                          code: const TextStyle(color: Color(0xFF7DD3FC), backgroundColor: Color(0xFF111318), fontSize: 11.5),
                        ),
                        onTapLink: (_, href, _) {
                          if (href != null && href.isNotEmpty) {
                            _openExternalUrl(href);
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ),
            if (_downloading) ...[
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: _progress > 0 ? _progress : null,
                  backgroundColor: const Color(0xFF272A35),
                  valueColor: const AlwaysStoppedAnimation(Color(0xFF2DD4BF)),
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _total > 0
                    ? '正在下载 ${_fmtBytes(_received)} / ${_fmtBytes(_total)} (${(_progress.clamp(0, 1) * 100).toStringAsFixed(0)}%)'
                    : '正在下载 ${_fmtBytes(_received)}…',
                style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: const TextStyle(color: Color(0xFFFB7185), fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_downloading) ...[
          TextButton(
            onPressed: _ignoring
                ? null
                : () async {
                    setState(() => _ignoring = true);
                    try {
                      await AppUpdater.ignoreVersion(info.version);
                      if (context.mounted) Navigator.of(context).pop();
                    } catch (_) {
                      if (mounted) {
                        setState(() {
                          _ignoring = false;
                          _error = '忽略版本失败，请重试';
                        });
                      }
                    }
                  },
            child: const Text('忽略此版本', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          TextButton(
            onPressed: () => _openExternalUrl(info.htmlUrl),
            child: const Text('浏览器打开', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF2DD4BF),
              foregroundColor: const Color(0xFF0A1414),
            ),
            onPressed: _startDownloadAndInstall,
            child: Text(_downloadedFile != null ? '立即安装（已下载）' : '立即更新'),
          ),
        ],
      ],
    ),
    );
  }
}
