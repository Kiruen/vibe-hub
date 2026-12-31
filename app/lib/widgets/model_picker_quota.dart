import 'dart:async';
import 'package:flutter/material.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';

class ModelPickerQuota extends StatefulWidget {
  const ModelPickerQuota({
    super.key,
    required this.client,
    required this.hostId,
    required this.provider,
  });

  final CodexClient client;
  final String hostId;
  final String provider;

  @override
  State<ModelPickerQuota> createState() => _ModelPickerQuotaState();
}

class _ModelPickerQuotaState extends State<ModelPickerQuota> {
  Map<String, dynamic>? _quota;
  bool _loading = false;
  bool _failed = false;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _quota = widget.client.getCachedHostQuota(widget.hostId);
    widget.client.addListener(_onClientUpdate);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientUpdate);
    super.dispose();
  }

  void _onClientUpdate() {
    if (!mounted) return;
    final latest = widget.client.getCachedHostQuota(widget.hostId);
    if (latest != null && !identical(latest, _quota)) {
      setState(() => _quota = latest);
    }
  }

  @override
  void didUpdateWidget(covariant ModelPickerQuota oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hostId != oldWidget.hostId) {
      _quota = widget.client.getCachedHostQuota(widget.hostId);
      _failed = false;
      _expanded = false;
      _loading = false;
      unawaited(_load());
    } else if (widget.provider != oldWidget.provider) {
      _expanded = false;
    }
  }

  Future<void> _load({bool force = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final quota = await widget.client.fetchHostQuota(
        widget.hostId,
        force: force,
      );
      if (mounted) setState(() => _quota = quota);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider == 'antigravity' ? 'antigravity' : 'codex';
    final raw = _quota?[provider];
    final data = raw is Map ? raw : const <String, dynamic>{};
    final windows = _quotaWindows(data, provider);
    final status = _loading
        ? '正在读取…'
        : _failed || data['error'] != null
        ? '暂时无法读取'
        : data['source'] == 'disabled'
        ? '额度查询已关闭'
        : data['loggedIn'] == false
        ? '当前主机未登录'
        : '主机未提供额度';
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF151619),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF2B2C32)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 2, 6, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.speed_rounded,
                  size: 15,
                  color: Color(0xFFA1A1AA),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    provider == 'antigravity' ? 'Antigravity 额度' : 'Codex 额度',
                    style: const TextStyle(
                      color: Color(0xFFE4E4E7),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_failed && windows.isNotEmpty)
                  const Flexible(
                    child: Text(
                      '更新失败 · 上次数据',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Color(0xFFFBBF24), fontSize: 10),
                    ),
                  )
                else if (widget.client.getCachedHostQuotaAgeSeconds(widget.hostId) != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Text(
                      () {
                        final age = widget.client.getCachedHostQuotaAgeSeconds(widget.hostId)!;
                        if (age < 5) return '刚刚';
                        if (age < 60) return '${age}s前';
                        return '${age ~/ 60}m前';
                      }(),
                      style: const TextStyle(color: Color(0xFF71717A), fontSize: 10),
                    ),
                  ),
                if (windows.length > 2)
                  IconButton(
                    tooltip: _expanded ? '收起额度窗口' : '展开全部额度窗口',
                    iconSize: 17,
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon: Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                IconButton(
                  tooltip: '刷新额度',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                  color: const Color(0xFFA1A1AA),
                  onPressed: _loading ? null : () => _load(force: true),
                  icon: _loading
                      ? const SizedBox.square(
                          dimension: 12,
                          child: EinkCircularIndicator(
                            strokeWidth: 1.5,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Color(0xFFA1A1AA),
                            ),
                          ),
                        )
                      : const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            if (windows.isEmpty)
              Text(
                status,
                style: const TextStyle(
                  color: Color(0xFFA1A1AA),
                  fontSize: 11.5,
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns =
                      constraints.maxWidth >= 246 &&
                          MediaQuery.textScalerOf(context).scale(12) <= 16
                      ? 2
                      : 1;
                  const spacing = 7.0;
                  final width =
                      (constraints.maxWidth - spacing * (columns - 1)) /
                      columns;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final window
                          in _expanded ? windows : windows.take(2))
                        SizedBox(
                          width: width,
                          child: _QuotaTile(window: window),
                        ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

typedef _QuotaWindow = ({String label, double remaining, DateTime? reset});

final _pctPattern = RegExp(r'(\d+(?:\.\d+)?)%');

List<_QuotaWindow> _quotaWindows(Map data, String provider) {
  DateTime? resetTime(Object? value) {
    if (value is num && value.isFinite && value > 0) {
      return DateTime.fromMillisecondsSinceEpoch(
        (value < 1e12 ? value * 1000 : value).toInt(),
      );
    }
    return value is String ? DateTime.tryParse(value)?.toLocal() : null;
  }

  final windows = <_QuotaWindow>[];
  for (final (key, label) in [('primary', '5 小时'), ('secondary', '7 天')]) {
    final used = data['${key}UsedPct'];
    if (used is! num || !used.isFinite) continue;
    final actualLabel = data['${key}Label']?.toString().trim();
    windows.add((
      label: actualLabel != null && actualLabel.isNotEmpty
          ? actualLabel
          : label,
      remaining: (100.0 - used).clamp(0.0, 100.0),
      reset: resetTime(data['${key}ResetAt']),
    ));
  }
  if (windows.isNotEmpty || provider != 'antigravity') return windows;
  final lines = data['lines'];
  if (lines is! List) return windows;
  for (final line in lines.whereType<String>()) {
    final parts = line.split('\t').map((part) => part.trim()).toList();
    if (parts.length < 3) continue;
    final pct = _pctPattern.firstMatch(parts[2]);
    final remaining = double.tryParse(pct?.group(1) ?? '');
    if (remaining == null) continue;
    final window = parts[1].toLowerCase();
    final label = window.contains('five')
        ? '5 小时'
        : window.contains('week')
        ? '7 天'
        : parts[1];
    windows.add((
      label: '${parts[0]} · $label',
      remaining: remaining.clamp(0.0, 100.0),
      reset: parts.length > 3 ? resetTime(parts[3]) : null,
    ));
  }
  return windows;
}

class _QuotaTile extends StatelessWidget {
  const _QuotaTile({required this.window});

  final _QuotaWindow window;

  @override
  Widget build(BuildContext context) {
    final color = window.remaining <= 10
        ? const Color(0xFFFCA5A5)
        : window.remaining <= 30
        ? const Color(0xFFFBBF24)
        : const Color(0xFF6EE7B7);
    final reset = window.reset;
    final now = DateTime.now();
    final sameDay =
        reset != null &&
        reset.year == now.year &&
        reset.month == now.month &&
        reset.day == now.day;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF202226),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              window.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10.5),
            ),
            const SizedBox(height: 2),
            Text(
              '剩 ${window.remaining.toStringAsFixed(2)}%',
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 5),
            Semantics(
              label: '${window.label} 剩余 ${window.remaining.toStringAsFixed(0)}%',
              child: LinearProgressIndicator(
                value: window.remaining / 100,
                minHeight: 2,
                borderRadius: BorderRadius.circular(2),
                backgroundColor: const Color(0xFF34363C),
                color: color,
              ),
            ),
            if (reset != null) ...[
              const SizedBox(height: 4),
              Text(
                reset.isAfter(now)
                    ? '${sameDay ? '' : '${reset.month}/${reset.day} '}${TimeOfDay.fromDateTime(reset).format(context)} 重置'
                    : '等待刷新',
                style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
