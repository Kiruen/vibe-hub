import 'package:flutter/material.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';

/// Compact tabbed settings sheet allowing users to tune audio, visuals,
/// performance, and battlefield mapping rules without endless scrolling.
Future<void> showBattlefieldSettingsSheet({
  required BuildContext context,
  required BattlefieldSettingsController controller,
  required void Function(BattleSfxKind kind) onPreviewSfx,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1D1714),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _BattlefieldSettingsBody(
      controller: controller,
      onPreviewSfx: onPreviewSfx,
    ),
  );
}

class _BattlefieldSettingsBody extends StatelessWidget {
  const _BattlefieldSettingsBody({
    required this.controller,
    required this.onPreviewSfx,
  });

  final BattlefieldSettingsController controller;
  final void Function(BattleSfxKind kind) onPreviewSfx;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final s = controller.value;
        return DefaultTabController(
          length: 4,
          child: DraggableScrollableSheet(
            initialChildSize: 0.62,
            minChildSize: 0.42,
            maxChildSize: 0.88,
            expand: false,
            builder: (_, scrollCtrl) => Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF6B5344),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 12, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.tune_rounded,
                          color: Color(0xFFF6C94E), size: 20),
                      const SizedBox(width: 8),
                      const Text(
                        '战场设置',
                        style: TextStyle(
                          color: Color(0xFFFEF3C7),
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          controller.resetDefaults();
                          onPreviewSfx(BattleSfxKind.switchMode);
                        },
                        child: const Text(
                          '恢复默认',
                          style: TextStyle(
                              color: Color(0xFFFCA5A5), fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
                const TabBar(
                  labelColor: Color(0xFFF6C94E),
                  unselectedLabelColor: Color(0xFFA6907C),
                  indicatorColor: Color(0xFFF6C94E),
                  indicatorWeight: 2.5,
                  dividerColor: Color(0xFF3B2E26),
                  labelStyle:
                      TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  unselectedLabelStyle:
                      TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  tabs: [
                    Tab(
                      height: 42,
                      iconMargin: EdgeInsets.only(bottom: 2),
                      icon: Icon(Icons.volume_up_rounded, size: 17),
                      text: '音效',
                    ),
                    Tab(
                      height: 42,
                      iconMargin: EdgeInsets.only(bottom: 2),
                      icon: Icon(Icons.wb_sunny_rounded, size: 17),
                      text: '画面',
                    ),
                    Tab(
                      height: 42,
                      iconMargin: EdgeInsets.only(bottom: 2),
                      icon: Icon(Icons.bolt_rounded, size: 17),
                      text: '性能',
                    ),
                    Tab(
                      height: 42,
                      iconMargin: EdgeInsets.only(bottom: 2),
                      icon: Icon(Icons.map_rounded, size: 17),
                      text: '编组',
                    ),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      // 1. Audio Tab
                      ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        children: [
                          _SwitchRow(
                            title: '总声效开关',
                            subtitle: '内置零素材 8-bit 复古合成音效，即时生成',
                            value: s.sfxEnabled,
                            onChanged: (v) {
                              controller.update(s.copyWith(sfxEnabled: v));
                              if (v) onPreviewSfx(BattleSfxKind.confirm);
                            },
                          ),
                          if (s.sfxEnabled) ...[
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              child: Row(
                                children: [
                                  const Text('音量',
                                      style: TextStyle(
                                          color: Color(0xFFE7D9C6),
                                          fontSize: 13)),
                                  Expanded(
                                    child: Slider(
                                      value: s.sfxVolume,
                                      activeColor: const Color(0xFFF6C94E),
                                      inactiveColor: const Color(0xFF3B2E26),
                                      onChanged: (v) => controller
                                          .update(s.copyWith(sfxVolume: v)),
                                      onChangeEnd: (_) =>
                                          onPreviewSfx(BattleSfxKind.tap),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 40,
                                    child: Text(
                                      '${(s.sfxVolume * 100).round()}%',
                                      textAlign: TextAlign.right,
                                      style: const TextStyle(
                                          color: Color(0xFFFDE68A),
                                          fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            _SwitchRow(
                              title: '战斗 / 操作声效',
                              subtitle: '电令、炮火、雷达推演、施工写、情报回传',
                              value: s.sfxBattleEnabled,
                              onChanged: (v) => controller
                                  .update(s.copyWith(sfxBattleEnabled: v)),
                            ),
                            _SwitchRow(
                              title: '界面点击声效',
                              subtitle: '选中军团、切换阵型与按钮反馈',
                              value: s.sfxUiEnabled,
                              onChanged: (v) => controller
                                  .update(s.copyWith(sfxUiEnabled: v)),
                            ),
                            _SwitchRow(
                              title: '告警与达成提示音',
                              subtitle: '待指令求援、任务达成与战损提示',
                              value: s.sfxAlertEnabled,
                              onChanged: (v) => controller
                                  .update(s.copyWith(sfxAlertEnabled: v)),
                            ),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              child: Row(
                                children: [
                                  const Text('防轰炸冷却',
                                      style: TextStyle(
                                          color: Color(0xFFE7D9C6),
                                          fontSize: 13)),
                                  Expanded(
                                    child: Slider(
                                      value: s.sfxCooldownMs.toDouble(),
                                      min: 80,
                                      max: 1000,
                                      divisions: 18,
                                      activeColor: const Color(0xFF60A5FA),
                                      inactiveColor: const Color(0xFF3B2E26),
                                      onChanged: (v) => controller.update(
                                          s.copyWith(sfxCooldownMs: v.round())),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 48,
                                    child: Text(
                                      '${s.sfxCooldownMs}ms',
                                      textAlign: TextAlign.right,
                                      style: const TextStyle(
                                          color: Color(0xFF93C5FD),
                                          fontSize: 11.5),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                _PreviewChip(
                                  label: '电令',
                                  onTap: () => onPreviewSfx(BattleSfxKind.horn),
                                ),
                                _PreviewChip(
                                  label: '炮火',
                                  onTap: () =>
                                      onPreviewSfx(BattleSfxKind.sword),
                                ),
                                _PreviewChip(
                                  label: '雷达',
                                  onTap: () =>
                                      onPreviewSfx(BattleSfxKind.magic),
                                ),
                                _PreviewChip(
                                  label: '施工',
                                  onTap: () =>
                                      onPreviewSfx(BattleSfxKind.hammer),
                                ),
                                _PreviewChip(
                                  label: '达成',
                                  onTap: () =>
                                      onPreviewSfx(BattleSfxKind.victory),
                                ),
                                _PreviewChip(
                                  label: '求援',
                                  onTap: () =>
                                      onPreviewSfx(BattleSfxKind.alert),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),

                      // 2. Visuals Tab
                      ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        children: [
                          const Text('昼夜光线',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<BattleTimeOfDay>(
                            values: BattleTimeOfDay.values,
                            selected: s.timeOfDay,
                            labelOf: (v) => v.label,
                            onSelected: (v) {
                              controller.update(s.copyWith(timeOfDay: v));
                              onPreviewSfx(BattleSfxKind.tap);
                            },
                          ),
                          const SizedBox(height: 10),
                          const Text('画质档位',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<BattleQuality>(
                            values: BattleQuality.values,
                            selected: s.quality,
                            labelOf: (v) => v.label,
                            onSelected: (v) {
                              controller.update(s.copyWith(quality: v));
                              onPreviewSfx(BattleSfxKind.tap);
                            },
                          ),
                          const SizedBox(height: 10),
                          const Text('名牌密度',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<BattleLabelDensity>(
                            values: BattleLabelDensity.values,
                            selected: s.labelDensity,
                            labelOf: (v) => v.label,
                            onSelected: (v) {
                              controller.update(s.copyWith(labelDensity: v));
                              onPreviewSfx(BattleSfxKind.tap);
                            },
                          ),
                          const SizedBox(height: 8),
                          _SwitchRow(
                            title: '分叉补给线',
                            subtitle: '连接原始会话与分支会话军团的虚线驿道',
                            value: s.showSupplyLines,
                            onChanged: (v) => controller
                                .update(s.copyWith(showSupplyLines: v)),
                          ),
                          _SwitchRow(
                            title: '粒子与篝火火星',
                            subtitle: '使用固定对象池，零 GC 分配',
                            value: s.showParticles,
                            onChanged: (v) => controller
                                .update(s.copyWith(showParticles: v)),
                          ),
                          _SwitchRow(
                            title: '战斗飘字',
                            subtitle: '指令 / 咏唱 / 交锋 / +改动 跳字',
                            value: s.showFloatingText,
                            onChanged: (v) => controller
                                .update(s.copyWith(showFloatingText: v)),
                          ),
                          _SwitchRow(
                            title: '环境生机',
                            subtitle: '海岸波纹、飘云与待机呼吸动作',
                            value: s.showAmbientLife,
                            onChanged: (v) => controller
                                .update(s.copyWith(showAmbientLife: v)),
                          ),
                          _SwitchRow(
                            title: '雷达小地图',
                            subtitle: '右下角可点击跳转的战略缩略图',
                            value: s.showMinimap,
                            onChanged: (v) =>
                                controller.update(s.copyWith(showMinimap: v)),
                          ),
                          _SwitchRow(
                            title: '实时战报条',
                            subtitle: '显示最近实时触发的对话/工具事件',
                            value: s.showBattleTicker,
                            onChanged: (v) => controller
                                .update(s.copyWith(showBattleTicker: v)),
                          ),
                          _SwitchRow(
                            title: '墨水屏 / 高对比模式',
                            subtitle: '极简黑白高对比配色，大幅降低刷新能耗',
                            value: s.einkFriendly,
                            onChanged: (v) =>
                                controller.update(s.copyWith(einkFriendly: v)),
                          ),
                        ],
                      ),

                      // 3. Performance Tab
                      ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        children: [
                          const Text('激战 / 拖拽帧率上限',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<int>(
                            values: const [30, 45, 60],
                            selected: s.activeFps,
                            labelOf: (v) => '$v FPS',
                            onSelected: (v) =>
                                controller.update(s.copyWith(activeFps: v)),
                          ),
                          const SizedBox(height: 10),
                          const Text('空闲待机帧率',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<int>(
                            values: const [4, 8, 15],
                            selected: s.idleFps,
                            labelOf: (v) => '$v FPS',
                            onSelected: (v) =>
                                controller.update(s.copyWith(idleFps: v)),
                          ),
                          const SizedBox(height: 6),
                          _SwitchRow(
                            title: '无激战自动节能降帧',
                            subtitle: '无操作与战斗时自动降至空闲帧率，切后台完全停表',
                            value: s.pauseWhenIdle,
                            onChanged: (v) =>
                                controller.update(s.copyWith(pauseWhenIdle: v)),
                          ),
                          _SwitchRow(
                            title: '后台录制战斗黑匣子',
                            subtitle: '默认开启：未打开战场页时也持续记录精简事件日志',
                            value: s.backgroundRecordingEnabled,
                            onChanged: (v) => controller.update(
                                s.copyWith(backgroundRecordingEnabled: v)),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFF2B221D),
                              borderRadius: BorderRadius.circular(12),
                              border:
                                  Border.all(color: const Color(0xFF4F3E32)),
                            ),
                            child: const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '渲染引擎：自研零依赖 Flutter 微引擎',
                                  style: TextStyle(
                                    color: Color(0xFFF6C94E),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 4),
                                Text(
                                  '• 0 KB 增量包体、0 新增三方依赖\n'
                                  '• 地形预烘焙为单张 GPU 位图 + 合批绘制\n'
                                  '• 视口裁剪 + 多级 LOD + TextPainter LRU 缓存 + 0Hz 休眠\n'
                                  '• 异步 Isolate 持久化 + SoundPool 单次预载零重载抖动',
                                  style: TextStyle(
                                    color: Color(0xFFD6C2AE),
                                    fontSize: 11.5,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      // 4. Grouping Tab
                      ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        children: [
                          const Text('进入时默认阵型',
                              style: TextStyle(
                                  color: Color(0xFFD6C2AE), fontSize: 12.5)),
                          const SizedBox(height: 6),
                          _ChipGroup<BattleLayoutMode>(
                            values: BattleLayoutMode.values,
                            selected: s.defaultLayout,
                            labelOf: (v) => v.label,
                            onSelected: (v) =>
                                controller.update(s.copyWith(defaultLayout: v)),
                          ),
                          const SizedBox(height: 8),
                          _SwitchRow(
                            title: 'T3 卫星编队合并',
                            subtitle: '将 T3 托管的原生会话收编为环绕主帅的卫星小队',
                            value: s.groupT3Satellites,
                            onChanged: (v) => controller
                                .update(s.copyWith(groupT3Satellites: v)),
                          ),
                          _SwitchRow(
                            title: '显示隐藏军团',
                            subtitle: '包括本地已隐藏的会话',
                            value: s.showHiddenArmies,
                            onChanged: (v) => controller
                                .update(s.copyWith(showHiddenArmies: v)),
                          ),
                          _SwitchRow(
                            title: '显示归档军团',
                            subtitle: '以退役营地形式展示已归档会话',
                            value: s.showArchivedArmies,
                            onChanged: (v) => controller
                                .update(s.copyWith(showArchivedArmies: v)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 2),
      activeColor: const Color(0xFFF6C94E),
      title: Text(
        title,
        style: const TextStyle(
          color: Color(0xFFF5EBE0),
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(color: Color(0xFFA6907C), fontSize: 11.5),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _ChipGroup<T> extends StatelessWidget {
  const _ChipGroup({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final v in values)
          ChoiceChip(
            label: Text(
              labelOf(v),
              style: TextStyle(
                color: v == selected
                    ? const Color(0xFF1D1714)
                    : const Color(0xFFE7D9C6),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            selected: v == selected,
            selectedColor: const Color(0xFFF6C94E),
            backgroundColor: const Color(0xFF2B221D),
            side: BorderSide(
              color: v == selected
                  ? const Color(0xFFFDE68A)
                  : const Color(0xFF4F3E32),
            ),
            visualDensity: VisualDensity.compact,
            onSelected: (_) => onSelected(v),
          ),
      ],
    );
  }
}

class _PreviewChip extends StatelessWidget {
  const _PreviewChip({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: const Icon(Icons.play_arrow_rounded,
          size: 14, color: Color(0xFFF6C94E)),
      label: Text(
        label,
        style: const TextStyle(color: Color(0xFFFEF3C7), fontSize: 11.5),
      ),
      backgroundColor: const Color(0xFF2E241E),
      side: const BorderSide(color: Color(0xFF5A4638)),
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
    );
  }
}
