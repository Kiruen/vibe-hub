import 'package:flutter/material.dart';
import '../services/codex_client.dart';

class HostBackupCard extends StatefulWidget {
  final CodexClient client;
  const HostBackupCard({super.key, required this.client});

  @override
  State<HostBackupCard> createState() => _HostBackupCardState();
}

class _HostBackupCardState extends State<HostBackupCard> {
  String? _selectedHostId;
  final Set<String> _selectedHarnesses = {'codex', 't3', 'antigravity'};
  List<Map<String, dynamic>> _backups = const [];
  List<Map<String, dynamic>> _harnesses = const [];
  bool _loading = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.client.addListener(_onClientChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadBackups();
    });
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientChange);
    super.dispose();
  }

  void _onClientChange() {
    if (!mounted) return;
    setState(() {});
  }

  String? _effectiveHostId() {
    final online = widget.client.hostList.where((h) => h.online).toList();
    if (online.isEmpty) return null;
    if (_selectedHostId != null && online.any((h) => h.id == _selectedHostId)) {
      return _selectedHostId;
    }
    return online.first.id;
  }

  Future<void> _loadBackups() async {
    final hostId = _effectiveHostId();
    if (hostId == null) return;
    setState(() {
      _selectedHostId = hostId;
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.client.request(
        hostId,
        'backup.list',
        const {},
        timeout: const Duration(seconds: 20),
      );
      if (!mounted) return;
      setState(() {
        _harnesses = ((res['harnesses'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _backups = ((res['backups'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _confirmCreate() async {
    final hostId = _effectiveHostId();
    if (hostId == null || _busy) return;
    final hostName = widget.client.hosts[hostId]?.name ?? hostId;
    final list = _selectedHarnesses.toList()..sort();
    if (list.isEmpty) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('确认一键备份', style: TextStyle(color: Colors.white, fontSize: 17)),
        content: Text(
          '将对「$hostName」执行 SQLite 热快照备份（无需关闭桌面端）：\n\n• 引擎：${list.join(' / ')}\n• 包含 SHA-256 校验与跨设备可移植清单',
          style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('开始备份'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await widget.client.request(
        hostId,
        'backup.create',
        {'harnesses': list},
        timeout: const Duration(seconds: 90),
      );
      if (!mounted) return;
      final mb = ((res['totalBytes'] is num ? (res['totalBytes'] as num).toDouble() : 0) / 1048576).toStringAsFixed(1);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('备份完成：${res['id']} ($mb MB)')),
      );
      await _loadBackups();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRestore(Map<String, dynamic> backup) async {
    final sourceHostId = _effectiveHostId();
    if (sourceHostId == null || _busy) return;
    final id = (backup['id'] ?? '').toString();
    final harnesses = ((backup['harnesses'] as List?) ?? const []).map((e) => e.toString()).toList();
    final onlineHosts = widget.client.hostList.where((h) => h.online).toList();
    String targetHostId = sourceHostId;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1C1C1F),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Text('确认一键恢复', style: TextStyle(color: Colors.white, fontSize: 17)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将把备份 $id 校验后无损恢复到对应 harness 目录：\n\n• 引擎：${harnesses.join(' / ')}\n• 恢复前会自动创建 pre-restore 保护快照\n• 恢复后建议重启 Codex / T3 桌面端',
                style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 13.5, height: 1.5),
              ),
              if (onlineHosts.length > 1) ...[
                const SizedBox(height: 12),
                const Text('恢复目标设备：', style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
                const SizedBox(height: 4),
                DropdownButtonFormField<String>(
                  value: targetHostId,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF27272A),
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  items: onlineHosts
                      .map((h) => DropdownMenuItem(
                            value: h.id,
                            child: Text(
                              '${h.name} (${h.id})${h.id == sourceHostId ? '' : ' · 需先同步文件'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => targetHostId = v);
                  },
                ),
                if (targetHostId != sourceHostId)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      '跨设备恢复暂不支持直接推送，请先通过主机管理页 /api/backups/file 同步至目标主机后恢复。',
                      style: TextStyle(color: Color(0xFFFBBF24), fontSize: 12),
                    ),
                  ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
            ),
            FilledButton(
              onPressed: targetHostId == sourceHostId
                  ? () => Navigator.pop(dctx, true)
                  : null,
              child: const Text('确认恢复'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    if (targetHostId != sourceHostId) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('跨设备恢复提示：大体积 SQLite 备份请先通过主机管理页 /api/backups/file 同步至目标主机备份目录后一键恢复'),
        ),
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await widget.client.request(
        targetHostId,
        'backup.restore',
        {'id': id},
        timeout: const Duration(seconds: 90),
      );
      if (!mounted) return;
      final safety = res['safetyBackupId']?.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '恢复成功${safety != null ? '（保护快照：$safety）' : ''}，建议重启对应桌面端。',
          ),
        ),
      );
      await _loadBackups();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDelete(Map<String, dynamic> backup) async {
    final hostId = _effectiveHostId();
    if (hostId == null || _busy) return;
    final id = (backup['id'] ?? '').toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('确认删除备份', style: TextStyle(color: Colors.white, fontSize: 17)),
        content: Text('确认删除备份 $id？删除后不可恢复。', style: const TextStyle(color: Color(0xFFD4D4D8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.client.request(hostId, 'backup.delete', {'id': id});
      await _loadBackups();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onlineHosts = widget.client.hostList.where((h) => h.online).toList();
    final activeHost = _effectiveHostId();
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141417),
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.inventory_2_outlined, color: Color(0xFF34D399), size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '各端对话一键备份与恢复',
                  style: TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '刷新备份列表',
                onPressed: _loading || _busy || activeHost == null ? null : _loadBackups,
                icon: const Icon(Icons.refresh_rounded, color: Color(0xFFA1A1AA), size: 19),
              ),
            ],
          ),
          if (onlineHosts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: onlineHosts.map((h) {
                final selected = h.id == activeHost;
                return ChoiceChip(
                  label: Text(h.name),
                  selected: selected,
                  onSelected: (_) {
                    setState(() => _selectedHostId = h.id);
                    _loadBackups();
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: ['codex', 't3', 'antigravity'].map((h) {
                final label = h == 't3' ? 'T3 Code' : (h == 'codex' ? 'Codex' : 'Antigravity');
                final selected = _selectedHarnesses.contains(h);
                return FilterChip(
                  label: Text(label),
                  selected: selected,
                  onSelected: (v) {
                    setState(() {
                      if (v) {
                        _selectedHarnesses.add(h);
                      } else if (_selectedHarnesses.length > 1) {
                        _selectedHarnesses.remove(h);
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _confirmCreate,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.backup_rounded, size: 18),
                label: Text(_busy ? '处理中…' : '一键备份对话'),
              ),
            ),
          ] else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('当前没有在线主机', style: TextStyle(color: Color(0xFF71717A), fontSize: 13)),
            ),
          if (_harnesses.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '可用数据：${_harnesses.where((h) => h['available'] == true).map((h) => '${h['id']} (${((h['bytes'] as num? ?? 0) / 1048576).toStringAsFixed(0)}MB)').join(' · ')}',
              style: const TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: Color(0xFFF87171), fontSize: 12)),
          ],
          if (_backups.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Divider(height: 1, color: Color(0xFF27272A)),
            const SizedBox(height: 8),
            ..._backups.map((b) {
              final id = (b['id'] ?? '').toString();
              final created = (b['createdAt'] ?? '').toString();
              final shortTime = created.length >= 19 ? created.substring(0, 19).replaceFirst('T', ' ') : created;
              final mb = (((b['totalBytes'] as num?) ?? 0) / 1048576).toStringAsFixed(1);
              final harnesses = ((b['harnesses'] as List?) ?? const []).join(', ');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$shortTime · $harnesses · ${mb}MB',
                            style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _confirmRestore(b),
                      child: const Text('恢复'),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '删除备份',
                      onPressed: _busy ? null : () => _confirmDelete(b),
                      icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF71717A), size: 18),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}
