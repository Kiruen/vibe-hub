import 'package:flutter/material.dart';

import '../models/codex_models.dart';
import '../services/codex_client.dart';

typedef BranchTarget = ({String hostId, CodexProject? project});

Future<BranchTarget?> showBranchTargetSheet(
  BuildContext context,
  CodexClient client,
  String sourceId,
  CodexThread thread, {
  bool forDraft = false,
}) {
  const muted = Color(0xFFA1A1AA);
  const accent = Color(0xFF93C5FD);
  return showModalBottomSheet<BranchTarget>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: const Color(0xFF1C1C1F),
    builder: (ctx) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .7),
        child: ListenableBuilder(
          listenable: client,
          builder: (_, _) {
            final source = client.hosts[sourceId];
            final current = source?.projects.where((p) =>
                thread.projectId != null ? p.id == thread.projectId : p.path == thread.cwd).firstOrNull;
            final projectName = current?.name ?? (thread.cwd.isEmpty ? '原项目' : thread.cwd);
            final online = source?.online ?? false;
            return ListView(
              shrinkWrap: true,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text('选择机器和项目', style: TextStyle(
                    color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600)),
                ),
                if (!forDraft) ...[
                ListTile(
                  enabled: online,
                  leading: const Icon(Icons.call_split_rounded, color: accent),
                  title: const Text('原机器 · 原项目（默认）'),
                  subtitle: Text('${client.hostShortLabel(sourceId)} · $projectName${online ? '' : ' · 离线'}',
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  textColor: Colors.white,
                  subtitleTextStyle: const TextStyle(color: muted, fontSize: 13),
                  onTap: () => Navigator.pop(ctx, (hostId: sourceId, project: null)),
                ),
                const Divider(color: Color(0xFF343438)),
                ],
                for (final host in client.hostList)
                  Builder(builder: (_) {
                    final projects = host.projects.where((p) => p.path.isNotEmpty &&
                        (forDraft || host.id != sourceId || p.id != current?.id)).toList();
                    final label = client.hostShortLabel(host.id);
                    final enabled = host.online && projects.isNotEmpty;
                    final hint = !host.online ? '离线' : projects.isEmpty
                        ? '无其他项目' : '${projects.length} 个项目';
                    return ExpansionTile(
                      key: PageStorageKey(host.id),
                      initiallyExpanded: forDraft && host.id == sourceId && enabled &&
                          (client.hosts.length == 1 || projects.length <= 4),
                      enabled: enabled,
                      leading: Icon(Icons.desktop_windows_outlined,
                          color: enabled ? client.hostColor(host.id) : muted, size: 21),
                      title: Text(label == host.name ? label : '$label · ${host.name}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(hint, style: const TextStyle(color: muted, fontSize: 12)),
                      textColor: accent,
                      collapsedTextColor: enabled ? Colors.white : muted,
                      collapsedIconColor: muted,
                      iconColor: accent,
                      children: [
                        for (final project in projects)
                          ListTile(
                            enabled: enabled,
                            contentPadding: const EdgeInsets.only(left: 40, right: 16),
                            leading: const Icon(Icons.folder_outlined, size: 19, color: muted),
                            title: Text(project.name, style: const TextStyle(color: Colors.white)),
                            trailing: forDraft && host.id == sourceId && project.id == current?.id
                                ? const Icon(Icons.check_rounded, color: accent)
                                : null,
                            subtitle: Text(project.path, maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: muted)),
                            onTap: () => Navigator.pop(ctx, (hostId: host.id, project: project)),
                          ),
                      ],
                    );
                  }),
                if (!forDraft) const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Text('跨机器仅复制到此回复为止的对话文字，不传输文件。',
                      style: TextStyle(color: muted, fontSize: 12)),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
