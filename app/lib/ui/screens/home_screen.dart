// Home screen: resume solo game, start solo, host/join room, rules & settings.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../engine/types.dart';
import '../../net/room_host.dart';
import '../../state/ai_pace_prefs.dart';
import '../../state/game_serialization.dart';
import '../../state/solo_controller.dart';
import '../../state/storage.dart';
import '../animations/table_fx_overlay.dart';
import '../layout_metrics.dart';
import '../theme.dart';
import '../widgets/player_drawers.dart';
import '../widgets/pokeball_widget.dart';
import 'game_screen.dart';
import 'remote_room_flow.dart';
import 'room_screens.dart';
import 'solo_setup_screen.dart';

class HomeScreen extends StatefulWidget {
  final SoloSaveRepository saveRepo;
  final AppSettingsStore settingsStore;
  final HostCheckpointStore? hostCheckpointStore;
  final Future<void> Function(AppSettings settings)? onHostRemoteRoom;
  final Future<void> Function(AppSettings settings, String invite)?
      onJoinRemoteRoom;

  const HomeScreen({
    super.key,
    required this.saveRepo,
    required this.settingsStore,
    this.hostCheckpointStore,
    this.onHostRemoteRoom,
    this.onJoinRemoteRoom,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  SoloSaveData? _savedSolo;
  Map<String, dynamic>? _hostCheckpoint;
  AppSettings _settings = const AppSettings();
  bool _loading = true;

  HostCheckpointStore get _checkpointStore =>
      widget.hostCheckpointStore ?? HostCheckpointStore(AtomicFileStore());

  @override
  void initState() {
    super.initState();
    unawaited(GameAudioManager.instance.setVoiceCallActive(false));
    unawaited(GameAudioManager.instance.setBgmTrack(BgmTrack.lobby));
    _reload();
  }

  Future<void> _reload() async {
    unawaited(GameAudioManager.instance.setVoiceCallActive(false));
    unawaited(GameAudioManager.instance.setBgmTrack(BgmTrack.lobby));
    final saved = await widget.saveRepo.load();
    final settings = await widget.settingsStore.load();
    final cp = widget.hostCheckpointStore != null
        ? await widget.hostCheckpointStore!.load()
        : null;
    if (!mounted) return;
    setState(() {
      _savedSolo = (saved != null && !saved.game.isGameOver) ? saved : null;
      _hostCheckpoint =
          (cp != null && (cp['started'] == true)) ? cp : null;
      _settings = settings;
      _loading = false;
    });
  }

  Future<void> _openHostRoomFlow({Map<String, dynamic>? checkpointData}) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                checkpointData != null
                    ? '恢复房间 ${checkpointData['roomCode']} 的联机通道'
                    : '选择手机开房方式',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 12),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                tileColor: AppPalette.surface,
                leading: const Icon(Icons.cell_tower_rounded,
                    color: AppPalette.cyanEvo),
                title: const Text('国内 4G/5G 远程开房（含语音/摄像头）'),
                subtitle: const Text('4 人异地手机流量直连，本机担任房主裁判'),
                onTap: () => Navigator.of(ctx).pop('remote'),
              ),
              const SizedBox(height: 10),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                tileColor: AppPalette.surface,
                leading: const Icon(Icons.wifi_tethering_rounded,
                    color: AppPalette.emerald),
                title: const Text('同 Wi-Fi / 手机热点本地开房'),
                subtitle: const Text('免账号免外网，附近手机自动发现一键加入'),
                onTap: () => Navigator.of(ctx).pop('lan'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || choice == null) return;
    // Instantiate restored RoomHost ONLY after the user commits to a transport
    // so dismissing the picker never starts background timers or mutates checkpoints.
    final restored = checkpointData != null
        ? RoomHost.tryRestoreFromCheckpoint(
            checkpointData,
            checkpointStore: _checkpointStore,
          )
        : null;
    if (choice == 'remote') {
      if (widget.onHostRemoteRoom != null) {
        restored?.dispose();
        await widget.onHostRemoteRoom!(_settings);
      } else {
        await launchRemoteHostRoom(
          context: context,
          settings: _settings,
          settingsStore: widget.settingsStore,
          checkpointStore: _checkpointStore,
          restoredHost: restored,
        );
      }
    } else if (choice == 'lan') {
      await launchLanHostRoom(
        context: context,
        hostName: _settings.playerName,
        hostClientId: _settings.deviceClientId,
        hapticsEnabled: _settings.hapticsEnabled,
        checkpointStore: _checkpointStore,
        restoredHost: restored,
      );
    } else {
      restored?.dispose();
    }
    await _reload();
  }

  Future<void> _openJoinRoomFlow() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => JoinLanRoomScreen(
          playerName: _settings.playerName,
          clientId: _settings.deviceClientId,
          hapticsEnabled: _settings.hapticsEnabled,
          onJoinRemoteCode: (code) async {
            if (widget.onJoinRemoteRoom != null) {
              await widget.onJoinRemoteRoom!(_settings, code);
            } else {
              await launchRemoteGuestRoom(
                context: context,
                settings: _settings,
                settingsStore: widget.settingsStore,
                rawCodeOrInvite: code,
              );
            }
          },
        ),
      ),
    );
    await _reload();
  }

  Future<void> _launchSoloGame(SoloSaveData data) async {
    final controller = SoloGameController(
      initialGame: data.game,
      difficulty: data.difficulty,
      saveRepo: widget.saveRepo,
      hapticsEnabled: _settings.hapticsEnabled,
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GameScreen(
          controller: controller,
          onExit: () => Navigator.of(context).pop(),
          onRematch: () {
            final fresh = SoloGameController.createNewSoloGame(
              playerCount: data.game.players.length,
              playerName: data.game.players.first.name,
              seed: Random().nextInt(0x7FFFFFFF),
            );
            controller.restartWithNewGame(fresh);
          },
        ),
      ),
    );
    await controller.flushSaves();
    controller.dispose();
    await _reload();
  }

  Future<void> _openSoloSetup() async {
    final config = await Navigator.of(context).push<SoloSetupConfig>(
      MaterialPageRoute<SoloSetupConfig>(
        builder: (_) => SoloSetupScreen(
          initialName: _settings.playerName,
          initialDifficulty: _settings.defaultDifficulty,
          hasExistingSave: _savedSolo != null,
        ),
      ),
    );
    if (config == null || !mounted) return;

    final updated = _settings.copyWith(
      playerName: config.playerName,
      defaultDifficulty: config.difficulty,
    );
    await widget.settingsStore.save(updated);

    final game = SoloGameController.createNewSoloGame(
      playerCount: config.playerCount,
      playerName: config.playerName,
      seed: config.seed,
    );
    final save = SoloSaveData(
      game: game,
      difficulty: config.difficulty,
      savedAt: DateTime.now(),
    );
    await widget.saveRepo.save(save);
    if (!mounted) return;
    await _launchSoloGame(save);
  }

  Future<void> _openSettingsSheet() async {
    final nameCtrl = TextEditingController(text: _settings.playerName);
    final appIdCtrl = TextEditingController(text: _settings.agoraAppId);
    var haptics = _settings.hapticsEnabled;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              4,
              20,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '偏好与远程通道设置',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  maxLength: 10,
                  decoration: const InputDecoration(
                    labelText: '默认训练家昵称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: appIdCtrl,
                  decoration: const InputDecoration(
                    labelText: '声网远程语音/视频 AppID（可选）',
                    helperText: '在 console.shengwang.cn 免费新建“调试模式”项目获取 32 位 AppID',
                    border: OutlineInputBorder(),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('操作震动反馈'),
                  subtitle: const Text('选球、捕捉与进化时轻微触感提示'),
                  value: haptics,
                  onChanged: (v) => setSheetState(() => haptics = v),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: GameAudioManager.instance.bgmEnabled,
                  builder: (_, bgmOn, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('背景音乐（BGM）'),
                    subtitle: const Text('复古 8-bit 掌机配乐（支持下方导入自定义经典音乐）'),
                    value: bgmOn,
                    onChanged: (v) =>
                        unawaited(GameAudioManager.instance.setBgmEnabled(v)),
                  ),
                ),
                ValueListenableBuilder<Map<BgmTrack, String>>(
                  valueListenable: GameAudioManager.instance.customBgmNames,
                  builder: (_, customNames, _) => ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text(
                      '自定义背景音乐（导入本地 MP3/OGG）',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: AppPalette.gold,
                      ),
                    ),
                    subtitle: Text(
                      customNames.isEmpty
                          ? '可导入手机/平板本地的经典宝可梦 8-bit 曲目'
                          : '已自定义 ${customNames.length} 首音轨（随时可恢复默认）',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppPalette.textSecondary,
                      ),
                    ),
                    children: [
                      for (final track in const [
                        BgmTrack.lobby,
                        BgmTrack.table,
                        BgmTrack.finalRound,
                      ])
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.labelZh,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      customNames[track] ?? '内置 8-bit 原创配乐',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppPalette.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (customNames.containsKey(track))
                                TextButton(
                                  onPressed: () => unawaited(
                                    GameAudioManager.instance
                                        .clearCustomBgm(track),
                                  ),
                                  child: const Text('恢复默认'),
                                ),
                              OutlinedButton(
                                onPressed: () async {
                                  try {
                                    final picked = await GameAudioManager
                                        .instance
                                        .pickCustomBgm(track);
                                    if (picked != null && ctx.mounted) {
                                      ScaffoldMessenger.of(ctx).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            '已将「${track.labelZh}」设为 $picked',
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (ctx.mounted) {
                                      ScaffoldMessenger.of(ctx).showSnackBar(
                                        SnackBar(content: Text('导入失败：$e')),
                                      );
                                    }
                                  }
                                },
                                child: const Text('选音频'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: GameAudioManager.instance.sfxEnabled,
                  builder: (_, sfxOn, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('对局音效（SFX）'),
                    subtitle: const Text('取球、捕捉、进化、最终轮与胜利 8-bit 提示音'),
                    value: sfxOn,
                    onChanged: (v) =>
                        unawaited(GameAudioManager.instance.setSfxEnabled(v)),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: TableFxPrefs.animationsEnabled,
                  builder: (_, animOn, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('桌面动画特效'),
                    subtitle: const Text('飞牌、飞球、对手动作气泡、进化光环与翻牌入场'),
                    value: animOn,
                    onChanged: (v) => unawaited(TableFxPrefs.setEnabled(v)),
                  ),
                ),
                const SizedBox(height: 6),
                ValueListenableBuilder<AiPaceSpeed>(
                  valueListenable: AiPacePrefs.speed,
                  builder: (_, pace, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '电脑出牌节奏',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '控制每名电脑操作后的停顿展示时间（局内随时可调）',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppPalette.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<AiPaceSpeed>(
                        segments: [
                          for (final s in AiPaceSpeed.values)
                            ButtonSegment<AiPaceSpeed>(
                              value: s,
                              label: Text(s.labelZh),
                            ),
                        ],
                        selected: {pace},
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            unawaited(AiPacePrefs.setSpeed(sel.first));
                          }
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () async {
                    final next = _settings.copyWith(
                      playerName: nameCtrl.text.trim().isEmpty
                          ? '小智'
                          : nameCtrl.text.trim(),
                      hapticsEnabled: haptics,
                      agoraAppId: appIdCtrl.text.trim(),
                    );
                    await widget.settingsStore.save(next);
                    if (!ctx.mounted) return;
                    Navigator.of(ctx).pop();
                    setState(() => _settings = next);
                  },
                  child: const Text('保存设置'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    nameCtrl.dispose();
    appIdCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: RetroFeltBackground(
        child: SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : LayoutBuilder(
                  builder: (context, box) {
                    final landscapeTablet =
                        isLandscapeTabletLayout(box.biggest);
                    final actionCards = <Widget>[
                      if (_hostCheckpoint != null) ...[
                        _ActionCard(
                          key: const Key('resume_host_room_btn'),
                          icon: Icons.restore_rounded,
                          accent: AppPalette.cyanEvo,
                          title: '恢复主持中的房间',
                          subtitle:
                              '房间号 ${_hostCheckpoint!['roomCode']} · 好友可原座重连继续',
                          onTap: () => _openHostRoomFlow(
                            checkpointData: _hostCheckpoint,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_savedSolo != null) ...[
                        _ActionCard(
                          key: const Key('resume_solo_btn'),
                          icon: Icons.play_circle_filled_rounded,
                          accent: AppPalette.emerald,
                          title: '继续单机对局',
                          subtitle:
                              '${_savedSolo!.game.players.first.name} · 第 ${_savedSolo!.game.turnNumber} 回合 · ${_savedSolo!.game.players.first.points}/18 分 · ${_savedSolo!.game.players.length}人(${_savedSolo!.difficulty.labelZh})',
                          onTap: () => _launchSoloGame(_savedSolo!),
                        ),
                        const SizedBox(height: 12),
                      ],
                      _ActionCard(
                        key: const Key('new_solo_btn'),
                        icon: Icons.catching_pokemon,
                        accent: AppPalette.gold,
                        title: '单机对战',
                        subtitle: '随时离线开局，挑战 2–4 人电脑对手，自动断点续玩',
                        onTap: _openSoloSetup,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _CompactTileCard(
                              key: const Key('host_room_btn'),
                              icon: Icons.cell_tower_rounded,
                              accent: AppPalette.cyanEvo,
                              title: '创建房间',
                              subtitle: '设备当房主 · 4人开麦',
                              onTap: () => _openHostRoomFlow(),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _CompactTileCard(
                              key: const Key('join_room_btn'),
                              icon: Icons.group_add_rounded,
                              accent: AppPalette.legendaryAccent,
                              title: '加入房间',
                              subtitle: '输房间号 / 局域网发现',
                              onTap: _openJoinRoomFlow,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => showQuickRulesSheet(context),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              icon: const Icon(Icons.menu_book_rounded,
                                  size: 18),
                              label: const Text('规则速查'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _openSettingsSheet,
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              icon: const Icon(Icons.tune_rounded, size: 18),
                              label: const Text('偏好设置'),
                            ),
                          ),
                        ],
                      ),
                    ];

                    if (landscapeTablet) {
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1120),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 36,
                              vertical: 24,
                            ),
                            child: Row(
                              children: [
                                // Left Hero Showcase column.
                                Expanded(
                                  flex: 46,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const _HomeCoverEmblem(large: true),
                                      const SizedBox(height: 18),
                                      const Text(
                                        '璀璨宝石：宝可梦',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 36,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 1.4,
                                          color: AppPalette.gold,
                                          shadows: [
                                            Shadow(
                                              color: AppPalette.borderPixel,
                                              offset: Offset(0, 3),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      const Text(
                                        '收集宝可梦球 · 捕捉与免费进化 · 率先 18 分夺冠',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          color: AppPalette.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 22),
                                      const Text(
                                        'Splendor: Pokémon 非官方非商用同人作品 · 与 Nintendo / Pokémon / Asmodee 无关',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.white38,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 36),
                                // Right Actions column.
                                Expanded(
                                  flex: 54,
                                  child: Center(
                                    child: SingleChildScrollView(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: actionCards,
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

                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                          children: [
                            const _HomeCoverEmblem(),
                            const SizedBox(height: 12),
                            const Text(
                              '璀璨宝石：宝可梦',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 27,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.0,
                                color: AppPalette.gold,
                                shadows: [
                                  Shadow(
                                    color: AppPalette.borderPixel,
                                    offset: Offset(0, 2.5),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            const Text(
                              '收集宝可梦球 · 捕捉与免费进化 · 率先 18 分夺冠',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppPalette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 22),
                            ...actionCards,
                            const SizedBox(height: 24),
                            const Text(
                              'Splendor: Pokémon 非官方非商用同人作品\n与 Nintendo / Pokémon / Asmodee 无关',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Colors.white38,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _ActionCard({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(15),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.94),
          borderColor: accent.withValues(alpha: 0.8),
          borderWidth: 1.7,
          radius: 10,
          hardShadowOffset: 2.5,
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: accent.withValues(alpha: 0.6)),
              ),
              child: Icon(icon, size: 26, color: accent),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppPalette.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: accent),
          ],
        ),
      ),
    );
  }
}

class _CompactTileCard extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _CompactTileCard({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.92),
          borderColor: accent.withValues(alpha: 0.72),
          borderWidth: 1.5,
          radius: 10,
          hardShadowOffset: 2.5,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: accent.withValues(alpha: 0.55)),
              ),
              child: Icon(icon, size: 21, color: accent),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 11,
                color: AppPalette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Retro cartridge showcase cover emblem: Poké Ball + Pikachu + 6 authentic balls.
class _HomeCoverEmblem extends StatelessWidget {
  final bool large;

  const _HomeCoverEmblem({this.large = false});

  @override
  Widget build(BuildContext context) {
    final s = large ? 1.32 : 1.0;
    return Container(
      padding: EdgeInsets.fromLTRB(16 * s, 12 * s, 16 * s, 12 * s),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.9),
        borderColor: AppPalette.gold.withValues(alpha: 0.7),
        borderWidth: large ? 2.2 : 1.8,
        radius: large ? 12 : 10,
        hardShadowOffset: large ? 4.0 : 3.0,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 184 * s,
            height: 108 * s,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 118 * s,
                  height: 118 * s,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        AppPalette.gold.withValues(alpha: 0.28),
                        const Color(0xFFD9383A).withValues(alpha: 0.12),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 16 * s,
                  top: 12 * s,
                  child: PokeBallOrb(
                    token: PayableToken.red,
                    size: 80 * s,
                  ),
                ),
                Positioned(
                  right: 10 * s,
                  top: 4 * s,
                  child: Image.asset(
                    'assets/sprites/25.png',
                    width: 96 * s,
                    height: 96 * s,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => Padding(
                      padding: EdgeInsets.only(top: 14 * s, right: 8 * s),
                      child: PokeBallOrb(
                        token: PayableToken.master,
                        size: 64 * s,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 6 * s),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final t in const [
                PayableToken.red,
                PayableToken.blue,
                PayableToken.yellow,
                PayableToken.pink,
                PayableToken.black,
                PayableToken.master,
              ]) ...[
                PokeBallOrb(token: t, size: 22 * s),
                SizedBox(width: 6 * s),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
