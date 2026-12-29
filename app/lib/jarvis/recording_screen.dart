import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'session.dart';

class RecordingScreen extends StatefulWidget {
  final JarvisSession session;
  const RecordingScreen(this.session, {super.key});
  @override
  State<RecordingScreen> createState() => _RecordingState();
}

class _RecordingState extends State<RecordingScreen> {
  late final clips = widget.session.clips!;
  final player = AudioPlayer();
  List<(File, String, String)> items = [];
  File? playing;
  @override
  void initState() {
    super.initState();
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playing = null);
    });
    refresh();
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    final next = <(File, String, String)>[];
    for (final f in await clips.files()) {
      try {
        final meta = jsonDecode(await clips.meta(f).readAsString());
        final time = (await f.lastModified()).toLocal().toString().substring(
          5,
          19,
        );
        final conf = meta['confidence'] as num;
        next.add((
          f,
          meta['text'] as String,
          '$time  ·  ${(meta["ms"] / 1000).toStringAsFixed(1)} 秒${conf < 0 ? "" : "  ·  置信度 ${(conf * 100).round()}%"}',
        ));
      } catch (_) {
        next.add((f, '转写不可用', ''));
      }
    }
    if (mounted) setState(() => items = next);
  }

  Future<void> play(File f) async {
    try {
      await player.stop();
      if (!mounted) return;
      if (playing == f) {
        setState(() => playing = null);
        return;
      }
      // A replay can contain both the wake word and a confirmation.
      if (widget.session.active) widget.session.stop('回放时已暂停监听');
      setState(() => playing = f);
      await player.play(DeviceFileSource(f.path));
    } catch (_) {
      if (mounted) {
        setState(() => playing = null);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法播放这段录音')));
      }
    }
  }

  Future<void> remove([File? f]) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(f == null ? '删除全部本机原声？' : '删除这段原声？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await player.stop();
    playing = null;
    await clips.remove(f);
    await refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('原声记录'),
      actions: [
        IconButton(
          tooltip: '刷新',
          onPressed: refresh,
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: '清空原声',
          onPressed: items.isEmpty ? null : () => remove(),
          icon: const Icon(Icons.delete_sweep_outlined),
        ),
      ],
    ),
    body: ListView(
      children: [
        SwitchListTile(
          title: const Text('保留 NLS 对话原声'),
          subtitle: Text(
            clips.failed ? '上次保存失败，请检查存储空间' : '仅本机，最近 100 段。播放时会暂停监听。',
          ),
          value: clips.enabled,
          onChanged: (v) async {
            setState(() => clips.setEnabled(v));
            await (await SharedPreferences.getInstance()).setBool(
              'j.keepClips',
              v,
            );
          },
        ),
        if (items.isEmpty) const Center(child: Text('暂无录音')),
        for (final (file, text, detail) in items)
          ListTile(
            title: Text(text),
            subtitle: Text(detail),
            leading: IconButton(
              tooltip: playing == file ? '停止' : '播放',
              onPressed: () => play(file),
              icon: Icon(playing == file ? Icons.stop : Icons.play_arrow),
            ),
            trailing: IconButton(
              tooltip: '删除',
              onPressed: () => remove(file),
              icon: const Icon(Icons.delete_outline),
            ),
          ),
      ],
    ),
  );
}
