import 'package:flutter/material.dart';

import '../services/thread_ai_categories.dart';

class AiClassificationDialog extends StatelessWidget {
  const AiClassificationDialog({
    super.key,
    required this.run,
    required this.openSettings,
    required this.restart,
  });

  final AiClassificationRun run;
  final VoidCallback openSettings;
  final VoidCallback restart;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: run,
    builder: (context, _) {
      final status = switch (run.status) {
        AiClassificationStatus.preparing => '准备中',
        AiClassificationStatus.running => '分类中',
        AiClassificationStatus.stopping => '正在停止',
        AiClassificationStatus.stopped => '已停止',
        AiClassificationStatus.completed => '已完成',
        AiClassificationStatus.failed => '分类失败',
      };
      final entries = run.log.toList();
      return AlertDialog(
        title: const Text('AI 分类详情'),
        content: SizedBox(
          width: 420,
          height: 280,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('$status · ${run.completed} / ${run.total} 个对话'),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: run.total == 0 ? 0 : run.completed / run.total,
              ),
              const SizedBox(height: 16),
              const Text('执行日志', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Expanded(
                child: ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final (at, message) = entries[index];
                    final time = at.toIso8601String().substring(11, 19);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '$time  $message',
                        style: const TextStyle(fontSize: 12),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (run.busy)
            TextButton(
              onPressed: run.status == AiClassificationStatus.stopping
                  ? null
                  : run.stop,
              child: const Text('停止分类'),
            ),
          if (run.needsSettings)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                openSettings();
              },
              child: const Text('打开设置'),
            ),
          if (!run.busy && !run.needsSettings)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                restart();
              },
              child: const Text('继续分类'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(run.busy ? '收起' : '关闭'),
          ),
        ],
      );
    },
  );
}
