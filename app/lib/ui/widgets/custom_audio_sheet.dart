// Reusable native Android SAF Custom Music & SFX picker modal sheet
// accessible from both Home Settings and the In-Game Menu.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../theme.dart';

Future<void> showCustomAudioSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => const _CustomAudioSheetBody(),
  );
}

class _CustomAudioSheetBody extends StatefulWidget {
  const _CustomAudioSheetBody();

  @override
  State<_CustomAudioSheetBody> createState() => _CustomAudioSheetBodyState();
}

class _CustomAudioSheetBodyState extends State<_CustomAudioSheetBody> {
  String? _statusMsg;

  Future<void> _pickBgm(BgmTrack track) async {
    try {
      final name = await GameAudioManager.instance.pickCustomBgm(track);
      if (!mounted) return;
      if (name != null) {
        setState(() => _statusMsg = '已导入 ${track.labelZh}：$name');
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _statusMsg = e.message ?? '导入失败，请确认音频文件有效');
    } catch (_) {
      if (!mounted) return;
      setState(() => _statusMsg = '当前平台暂不支持本地音频导入');
    }
  }

  Future<void> _pickSfx(SfxCue cue) async {
    try {
      final name = await GameAudioManager.instance.pickCustomSfx(cue);
      if (!mounted) return;
      if (name != null) {
        setState(() => _statusMsg = '已导入 ${cue.customLabelZh}：$name');
        unawaited(GameAudioManager.instance.playSfx(cue));
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _statusMsg = e.message ?? '导入失败，请确认音频文件有效');
    } catch (_) {
      if (!mounted) return;
      setState(() => _statusMsg = '当前平台暂不支持本地音频导入');
    }
  }

  @override
  Widget build(BuildContext context) {
    final bgmTracks = const <(BgmTrack, String)>[
      (BgmTrack.lobby, '推荐：经典片头 / 小镇 8-bit 纯音乐'),
      (BgmTrack.tableEarly, '最高分 0–6 分播放（推荐：轻松开局 / 道馆探索曲）'),
      (BgmTrack.tableMid, '最高分 7–11 分自动切换（推荐：《目标是宝可梦大师》/ 劲敌战）'),
      (BgmTrack.finalRound, '最高分 12+ 分或最终轮自动切换（推荐：《竹兰战》含钢琴前奏）'),
    ];
    final sfxSlots = const <(SfxCue, String)>[
      (SfxCue.buyCard, '购买 / 收服成功时播放（支持经典收服音效）'),
      (SfxCue.evolve, '进化时播放（支持经典进化 BGM / 长音效）'),
    ];

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.library_music_rounded,
                    color: AppPalette.gold, size: 22),
                SizedBox(width: 8),
                Text(
                  '自定义音乐与经典音效',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              '可从本机一键导入 MP3 / OGG / WAV（30MB以内），导入后自动永久保存并兼容语音闪避；未导入时默认使用内置 8-bit 芯片原声。',
              style: TextStyle(fontSize: 11.5, color: AppPalette.textSecondary),
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppPalette.emerald.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      color: AppPalette.emerald.withValues(alpha: 0.6)),
                ),
                child: Text(
                  _statusMsg!,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppPalette.emerald,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              '背景音乐（BGM）',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: AppPalette.gold,
              ),
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder<Map<BgmTrack, String>>(
              valueListenable: GameAudioManager.instance.customBgmNames,
              builder: (_, customMap, _) => Column(
                children: [
                  for (final (track, hint) in bgmTracks)
                    _AudioSlotTile(
                      key: Key('custom_bgm_slot_${track.name}'),
                      title: track.labelZh,
                      subtitle: customMap[track] ?? '内置 8-bit · $hint',
                      isCustom: customMap.containsKey(track),
                      onPick: () => _pickBgm(track),
                      onClear: () async {
                        await GameAudioManager.instance.clearCustomBgm(track);
                        if (!mounted) return;
                        setState(() => _statusMsg = '已恢复 ${track.labelZh} 内置原声');
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '经典动作音效（含自动压低 BGM）',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: AppPalette.cyanEvo,
              ),
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder<Map<SfxCue, String>>(
              valueListenable: GameAudioManager.instance.customSfxNames,
              builder: (_, customMap, _) => Column(
                children: [
                  for (final (cue, hint) in sfxSlots)
                    _AudioSlotTile(
                      key: Key('custom_sfx_slot_${cue.name}'),
                      title: cue.customLabelZh ?? cue.name,
                      subtitle: customMap[cue] ?? '内置 8-bit · $hint',
                      isCustom: customMap.containsKey(cue),
                      onPreview: () =>
                          unawaited(GameAudioManager.instance.playSfx(cue)),
                      onPick: () => _pickSfx(cue),
                      onClear: () async {
                        await GameAudioManager.instance.clearCustomSfx(cue);
                        if (!mounted) return;
                        setState(
                          () => _statusMsg =
                              '已恢复 ${cue.customLabelZh} 内置原声',
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AudioSlotTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool isCustom;
  final VoidCallback? onPreview;
  final VoidCallback onPick;
  final VoidCallback onClear;

  const _AudioSlotTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.isCustom,
    this.onPreview,
    required this.onPick,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: retroPanelDecoration(
        color: AppPalette.surface,
        borderColor: isCustom ? AppPalette.emerald : AppPalette.borderSubtle,
        borderWidth: isCustom ? 1.4 : 1.0,
        radius: 8,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: isCustom
                        ? AppPalette.emerald
                        : AppPalette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (onPreview != null)
            IconButton(
              tooltip: '试听音效',
              onPressed: onPreview,
              icon: const Icon(Icons.play_circle_outline_rounded, size: 20),
              visualDensity: VisualDensity.compact,
              color: AppPalette.cyanEvo,
            ),
          TextButton(
            onPressed: onPick,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: const Size(0, 30),
            ),
            child: Text(isCustom ? '更换' : '导入'),
          ),
          if (isCustom)
            IconButton(
              tooltip: '恢复内置 8-bit',
              onPressed: onClear,
              icon: const Icon(Icons.restore_rounded, size: 18),
              visualDensity: VisualDensity.compact,
              color: AppPalette.textSecondary,
            ),
        ],
      ),
    );
  }
}
