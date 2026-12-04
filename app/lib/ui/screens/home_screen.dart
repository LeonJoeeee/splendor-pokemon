// Home screen: resume solo game, start solo, host/join room, rules & settings.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../engine/types.dart';
import '../../net/room_host.dart';
import '../../state/game_serialization.dart';
import '../../state/solo_controller.dart';
import '../../state/storage.dart';
import '../animations/table_fx_overlay.dart';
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
                    subtitle: const Text('原创 16-bit 风格大厅/对局/最终轮配乐（连麦自动闪避）'),
                    value: bgmOn,
                    onChanged: (v) =>
                        unawaited(GameAudioManager.instance.setBgmEnabled(v)),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: GameAudioManager.instance.sfxEnabled,
                  builder: (_, sfxOn, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('对局音效（SFX）'),
                    subtitle: const Text('取球、捕捉、进化、最终轮与胜利提示音'),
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
                    subtitle: const Text('飞牌、飞球、进化光环与翻牌入场'),
                    value: animOn,
                    onChanged: (v) => unawaited(TableFxPrefs.setEnabled(v)),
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
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0B1324), Color(0xFF162544), Color(0xFF1B1938)],
          ),
        ),
        child: SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                  children: [
                    // Hero brand header.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final t in const [
                          PayableToken.red,
                          PayableToken.blue,
                          PayableToken.yellow,
                          PayableToken.pink,
                          PayableToken.master,
                        ]) ...[
                          PokeBallOrb(token: t, size: 30),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '璀璨宝石：宝可梦',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '收集宝可梦球 · 捕捉与免费进化 · 率先 18 分夺冠',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppPalette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 24),

                    // Recover interrupted host room checkpoint if present.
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

                    // Resume saved solo game card.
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

                    // Start new solo game.
                    _ActionCard(
                      key: const Key('new_solo_btn'),
                      icon: Icons.catching_pokemon,
                      accent: AppPalette.gold,
                      title: '单机对战',
                      subtitle: '随时离线开局，挑战 2–4 人电脑对手，自动断点续玩',
                      onTap: _openSoloSetup,
                    ),
                    const SizedBox(height: 12),

                    // Host & Join multiplayer room cards.
                    Row(
                      children: [
                        Expanded(
                          child: _CompactTileCard(
                            key: const Key('host_room_btn'),
                            icon: Icons.cell_tower_rounded,
                            accent: AppPalette.cyanEvo,
                            title: '创建房间',
                            subtitle: '手机当房主 · 4人开麦',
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

                    // Utility row.
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => showQuickRulesSheet(context),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.menu_book_rounded, size: 18),
                            label: const Text('规则速查'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _openSettingsSheet,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.tune_rounded, size: 18),
                            label: const Text('偏好设置'),
                          ),
                        ),
                      ],
                    ),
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
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppPalette.surface.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withValues(alpha: 0.65), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: 0.14),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, size: 28, color: accent),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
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
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppPalette.surface.withValues(alpha: 0.86),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withValues(alpha: 0.5), width: 1.2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 22, color: accent),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 2),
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
    );
  }
}
