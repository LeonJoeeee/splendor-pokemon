// Home screen: resume solo game, start solo, host/join room, rules & settings.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../engine/types.dart';
import '../../net/room_host.dart';
import '../../state/ai_pace_prefs.dart';
import '../../state/app_updater.dart';
import '../../state/game_serialization.dart';
import '../../state/solo_controller.dart';
import '../../state/storage.dart';
import '../animations/table_fx_overlay.dart';
import '../layout_metrics.dart';
import '../theme.dart';
import '../widgets/custom_audio_sheet.dart';
import '../widgets/pixel_frame.dart';
import '../widgets/player_drawers.dart';
import '../widgets/pokeball_widget.dart';
import '../widgets/update_dialog.dart';
import 'game_screen.dart';
import 'remote_room_flow.dart';
import 'room_screens.dart';
import 'solo_setup_screen.dart';

class HomeScreen extends StatefulWidget {
  final SoloSaveRepository saveRepo;
  final AppSettingsStore settingsStore;
  final HostCheckpointStore? hostCheckpointStore;
  final AppUpdater? appUpdater;
  final Future<void> Function(AppSettings settings)? onHostRemoteRoom;
  final Future<void> Function(AppSettings settings, String invite)?
      onJoinRemoteRoom;

  const HomeScreen({
    super.key,
    required this.saveRepo,
    required this.settingsStore,
    this.hostCheckpointStore,
    this.appUpdater,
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
  AppVersionInfo _versionInfo = const AppVersionInfo(
    versionCode: kFallbackAppVersionCode,
    versionName: kFallbackAppVersionName,
  );
  UpdateCheckResult? _availableUpdate;
  bool _loading = true;

  HostCheckpointStore get _checkpointStore =>
      widget.hostCheckpointStore ?? HostCheckpointStore(AtomicFileStore());

  AppUpdater get _updater => widget.appUpdater ?? AppUpdater();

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
    unawaited(_refreshVersionAndCheckUpdate(settings.updateFeedUrl));
  }

  Future<void> _refreshVersionAndCheckUpdate(String feedUrl) async {
    final version = await _updater.getCurrentVersion();
    if (!mounted) return;
    if (version.versionCode != _versionInfo.versionCode ||
        version.versionName != _versionInfo.versionName) {
      setState(() => _versionInfo = version);
    }
    if (feedUrl.isNotEmpty) {
      await _silentCheckUpdate(feedUrl);
    }
  }

  Future<void> _silentCheckUpdate(String feedUrl) async {
    try {
      final res = await _updater.checkForUpdate(
        feedUrl,
        timeout: const Duration(seconds: 3),
      );
      if (!mounted) return;
      if (res.hasUpdate) {
        setState(() => _availableUpdate = res);
      } else if (_availableUpdate != null) {
        setState(() => _availableUpdate = null);
      }
    } catch (_) {
      // Silent background probe: never annoy the user when offline or update server is unreachable.
    }
  }

  Future<void> _openUpdateDialog({UpdateCheckResult? preloaded}) async {
    await showAppUpdateDialog(
      context: context,
      updater: _updater,
      feedUrl: _settings.updateFeedUrl,
      initialResult: preloaded,
      onOpenSettings: _openSettingsSheet,
    );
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
            autoStartTimers: false,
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
    final updateUrlCtrl = TextEditingController(text: _settings.updateFeedUrl);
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
                const SizedBox(height: 10),
                TextField(
                  controller: updateUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: '一键升级源地址（latest.json，可选）',
                    helperText: '支持局域网 / 自托管内网或自定义 HTTP(S) 更新清单地址',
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
                  builder: (_, customBgms, _) =>
                      ValueListenableBuilder<Map<SfxCue, String>>(
                    valueListenable: GameAudioManager.instance.customSfxNames,
                    builder: (_, customSfx, _) {
                      final totalCustom = customBgms.length + customSfx.length;
                      return ListTile(
                        key: const Key('open_custom_audio_btn'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(
                          Icons.library_music_rounded,
                          color: AppPalette.gold,
                        ),
                        title: const Text(
                          '自定义背景音乐与经典音效',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: AppPalette.gold,
                          ),
                        ),
                        subtitle: Text(
                          totalCustom == 0
                              ? '可导入《目标是宝可梦大师》《竹兰战》及进化/收服音效'
                              : '已自定义 $totalCustom 项本地音频（点此管理或试听）',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppPalette.textSecondary,
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showCustomAudioSheet(ctx),
                      );
                    },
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
                  builder: (_, animOn, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SwitchListTile(
                        key: const Key('pref_table_anim_switch'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('桌面基础动画'),
                        subtitle: const Text('飞牌、飞球、对手动作气泡与翻牌入场'),
                        value: animOn,
                        onChanged: (v) => unawaited(TableFxPrefs.setEnabled(v)),
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable: TableFxPrefs.fancyEffectsEnabled,
                        builder: (_, fancyOn, _) => SwitchListTile(
                          key: const Key('pref_fancy_fx_switch'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('复杂演出特效'),
                          subtitle: const Text(
                            '经典收服摇球三金星、GBA 进化剧场与胜利礼花（可单独关闭）',
                          ),
                          value: animOn && fancyOn,
                          onChanged: animOn
                              ? (v) => unawaited(TableFxPrefs.setFancyEnabled(v))
                              : null,
                        ),
                      ),
                    ],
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
                      updateFeedUrl: updateUrlCtrl.text.trim(),
                    );
                    await widget.settingsStore.save(next);
                    if (!ctx.mounted) return;
                    Navigator.of(ctx).pop();
                    setState(() {
                      _settings = next;
                      _availableUpdate = null;
                    });
                    if (next.updateFeedUrl.isNotEmpty) {
                      unawaited(_silentCheckUpdate(next.updateFeedUrl));
                    }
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
    updateUrlCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: RetroFeltBackground(
        showCenterEmblem: true,
        showMatBorder: true,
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
                          primary: true,
                          onTap: () => _openHostRoomFlow(
                            checkpointData: _hostCheckpoint,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_savedSolo != null) ...[
                        _ActionCard(
                          key: const Key('resume_solo_btn'),
                          icon: Icons.play_arrow_rounded,
                          accent: AppPalette.emerald,
                          title: '继续单机对局',
                          subtitle:
                              '${_savedSolo!.game.players.first.name} · 第${_savedSolo!.game.turnNumber}回合 · ${_savedSolo!.game.players.first.points}/18分 · ${_savedSolo!.game.players.length}人${_savedSolo!.difficulty.labelZh}',
                          primary: true,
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
                        primary: _savedSolo == null && _hostCheckpoint == null,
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
                      // Compact golden pixel OTA update ribbon tucked cleanly BELOW
                      // main gameplay CTAs so it never buries "继续单机对局" or steals cyan!
                      if (_availableUpdate != null &&
                          _availableUpdate!.hasUpdate) ...[
                        const SizedBox(height: 12),
                        Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: const Key('home_update_banner_btn'),
                            onTap: () => _openUpdateDialog(
                              preloaded: _availableUpdate,
                            ),
                            child: PixelBevelBox(
                              fill: const Color(0xFF2B2410),
                              fillBottom: const Color(0xFF1D180A),
                              borderColor: AppPalette.gold,
                              borderWidth: 1.6,
                              notch: 3.0,
                              shadowY: 2.2,
                              highlightColor:
                                  AppPalette.goldBright.withValues(alpha: 0.32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.system_update_rounded,
                                    size: 17,
                                    color: AppPalette.goldBright,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Flexible(
                                          flex: 3,
                                          child: Text(
                                            '发现新版本 v${_availableUpdate!.manifest.versionName}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w900,
                                              color: AppPalette.goldBright,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        const Flexible(
                                          flex: 2,
                                          child: Text(
                                            '· 点此一键升级',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: AppPalette.textSecondary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: AppPalette.goldBright,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: _PixelUtilityBtn(
                              icon: Icons.menu_book_rounded,
                              label: '规则速查',
                              onTap: () => showQuickRulesSheet(context),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _PixelUtilityBtn(
                              icon: Icons.tune_rounded,
                              label: '偏好设置',
                              onTap: _openSettingsSheet,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _PixelUtilityBtn(
                              key: const Key('check_update_btn'),
                              icon: Icons.system_update_rounded,
                              label: '检查更新',
                              onTap: () => _openUpdateDialog(),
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
                                          color: AppPalette.goldBright,
                                          shadows: [
                                            AppPalette.titleTextShadow,
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      const Text(
                                        '收集宝可梦球 · 捕捉与免费进化 · 满 18 分触发最终轮',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          color: AppPalette.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 22),
                                      Text(
                                        '${_versionInfo.displayLabel} · Splendor: Pokémon 非官方非商用同人作品 · 与 Nintendo / Pokémon / Asmodee 无关',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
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
                                color: AppPalette.goldBright,
                                shadows: [
                                  AppPalette.titleTextShadow,
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            const Text(
                              '收集宝可梦球 · 捕捉与免费进化 · 满 18 分触发最终轮',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppPalette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 22),
                            ...actionCards,
                            const SizedBox(height: 24),
                            Text(
                              '${_versionInfo.displayLabel} · Splendor: Pokémon 非官方非商用同人作品\n与 Nintendo / Pokémon / Asmodee 无关',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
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
  final bool primary;
  final VoidCallback onTap;

  const _ActionCard({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    this.primary = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: PixelBevelBox(
          fill: primary
              ? Color.alphaBlend(accent.withValues(alpha: 0.16), AppPalette.surface)
              : AppPalette.surfaceElevated,
          fillBottom: primary ? const Color(0xFF0E2B22) : AppPalette.surface,
          borderColor: primary ? accent : AppPalette.borderMuted,
          borderWidth: primary ? 1.9 : 1.4,
          notch: 3.5,
          shadowY: 3.0,
          outerGlow: primary ? accent : null,
          cornerRivets: primary,
          rivetColor: accent,
          padding: const EdgeInsets.all(13),
          child: Row(
            children: [
              // Unified square pixel icon cartridge across all Home cards!
              PixelBevelBox(
                fill: accent.withValues(alpha: 0.20),
                borderColor: accent.withValues(alpha: 0.85),
                borderWidth: 1.3,
                notch: 2.0,
                shadowY: 1.5,
                padding: const EdgeInsets.all(8),
                child: Icon(icon, size: 24, color: accent),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        shadows: [AppPalette.pixelTextShadow],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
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
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: PixelBevelBox(
          fill: AppPalette.surfaceElevated,
          fillBottom: AppPalette.surface,
          borderColor: AppPalette.borderMuted,
          borderWidth: 1.4,
          notch: 3.5,
          shadowY: 2.8,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PixelBevelBox(
                fill: accent.withValues(alpha: 0.18),
                borderColor: accent.withValues(alpha: 0.80),
                borderWidth: 1.2,
                notch: 2.0,
                shadowY: 1.4,
                padding: const EdgeInsets.all(7),
                child: Icon(icon, size: 20, color: accent),
              ),
              const SizedBox(height: 9),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w900,
                  shadows: [AppPalette.pixelTextShadow],
                ),
              ),
              const SizedBox(height: 2.5),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppPalette.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PixelUtilityBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _PixelUtilityBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: PixelBevelBox(
          fill: AppPalette.surfaceElevated,
          fillBottom: AppPalette.surface,
          borderColor: AppPalette.borderMuted,
          borderWidth: 1.3,
          notch: 2.5,
          shadowY: 2.2,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: AppPalette.gold),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 32-Bit Pokémon Stadium Pixel Crest Plaque: Poké Ball + Pikachu + cleanly
/// centered 6-ball row (with generous vertical breathing space below Pikachu's feet!).
class _HomeCoverEmblem extends StatelessWidget {
  final bool large;

  const _HomeCoverEmblem({this.large = false});

  @override
  Widget build(BuildContext context) {
    final s = large ? 1.30 : 1.0;
    const balls = [
      PayableToken.red,
      PayableToken.blue,
      PayableToken.yellow,
      PayableToken.pink,
      PayableToken.black,
      PayableToken.master,
    ];
    return Center(
      child: PixelBevelBox(
        fill: const Color(0xFF143027),
        fillBottom: const Color(0xFF0C2019),
        borderColor: AppPalette.gold,
        borderWidth: large ? 2.2 : 1.8,
        notch: large ? 5.0 : 4.0,
        shadowY: large ? 4.0 : 3.0,
        cornerRivets: true,
        rivetColor: AppPalette.goldBright,
        padding: EdgeInsets.fromLTRB(20 * s, 12 * s, 20 * s, 12 * s),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 176 * s,
              height: 98 * s,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 112 * s,
                    height: 112 * s,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          AppPalette.gold.withValues(alpha: 0.28),
                          const Color(0xFFD9383A).withValues(alpha: 0.10),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 14 * s,
                    top: 10 * s,
                    child: PokeBallOrb(
                      token: PayableToken.red,
                      size: 74 * s,
                    ),
                  ),
                  Positioned(
                    right: 8 * s,
                    top: 0,
                    child: Image.asset(
                      'assets/sprites/25.png',
                      width: 90 * s,
                      height: 90 * s,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (_, _, _) => Padding(
                        padding: EdgeInsets.only(top: 14 * s, right: 8 * s),
                        child: PokeBallOrb(
                          token: PayableToken.master,
                          size: 62 * s,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // +12dp vertical breathing gap so Pikachu's feet never crowd the 6 balls!
            SizedBox(height: 12 * s),
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < balls.length; i++) ...[
                  if (i > 0) SizedBox(width: 7 * s),
                  PokeBallOrb(token: balls[i], size: 22 * s),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
