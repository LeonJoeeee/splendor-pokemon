// Unified portrait mobile tabletop screen shared by Solo and Multiplayer sessions.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../engine/engine.dart';
import '../../state/ai_pace_prefs.dart';
import '../../state/game_session.dart';
import '../animations/table_fx_events.dart';
import '../animations/table_fx_overlay.dart';
import '../layout_metrics.dart';
import '../theme.dart';
import '../widgets/card_action_sheet.dart';
import '../widgets/card_helpers.dart';
import '../widgets/card_tile.dart';
import '../widgets/custom_audio_sheet.dart';
import '../widgets/evolution_tracker_strip.dart';
import '../widgets/opponent_bar.dart';
import '../widgets/player_drawers.dart';
import '../widgets/pokeball_widget.dart';
import '../widgets/pokemon_sprite.dart';
import '../widgets/token_dock.dart';

class GameScreen extends StatefulWidget {
  final GameSessionController controller;
  final VoidCallback onExit;
  final VoidCallback? onRematch;
  final VideoBubbleBuilder? videoBuilder;
  final Widget? localVideoPreview;

  const GameScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.onRematch,
    this.videoBuilder,
    this.localVideoPreview,
  });

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  GameSessionController get c => widget.controller;

  final TableAnchorRegistry _anchors = TableAnchorRegistry();
  final TableFxController _fxController = TableFxController();

  GameState? _prevGame;
  int? _prevStateVersion;
  bool _allowRefillAnim = false;
  int _fxGen = 0;

  @override
  void initState() {
    super.initState();
    _syncBaselineFromController();
    _syncTableAudio();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant GameScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _fxGen++;
      _fxController.clearAll();
      _syncBaselineFromController();
      _syncTableAudio();
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _fxGen++;
    _fxController.clearAll();
    // Preserve voice ducking if returning to an active Agora voice lobby for rematch!
    if (!c.hasMediaControls) {
      unawaited(GameAudioManager.instance.setVoiceCallActive(false));
    }
    unawaited(GameAudioManager.instance.setBgmTrack(BgmTrack.lobby));
    super.dispose();
  }

  void _syncTableAudio() {
    unawaited(GameAudioManager.instance.setVoiceCallActive(c.hasMediaControls));
    if (!c.hasActiveGame) return;
    final desired = GameAudioManager.battleTrackForState(c.game);
    unawaited(GameAudioManager.instance.setBgmTrack(desired));
  }

  void _syncBaselineFromController() {
    if (widget.controller.hasActiveGame) {
      _prevGame = widget.controller.game;
      _prevStateVersion = widget.controller.stateVersion;
    } else {
      _prevGame = null;
      _prevStateVersion = null;
    }
    _allowRefillAnim = false;
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (!c.hasActiveGame) {
      _fxGen++;
      _fxController.clearAll();
      _prevGame = null;
      _prevStateVersion = null;
      _allowRefillAnim = false;
      return;
    }
    final nextGame = c.game;
    final nextVer = c.stateVersion;
    final prevGame = _prevGame;
    final prevVer = _prevStateVersion;

    if (prevGame == null || prevVer == null) {
      _prevGame = nextGame;
      _prevStateVersion = nextVer;
      _allowRefillAnim = false;
      return;
    }

    if (nextVer == prevVer) {
      // Pure UI update (draft selection, AI thinking indicator, media toggle, etc.)
      return;
    }

    // Strictly animate ONLY consecutive transitions (newVer == prevVer + 1) of the same match!
    // On resync/reconnect version gap, rewind, or rematch, clear pending FX cleanly.
    final sameMatch = nextGame.rngSeed == prevGame.rngSeed &&
        nextGame.players.length == prevGame.players.length &&
        nextGame.turnNumber >= prevGame.turnNumber;
    if (nextVer == prevVer + 1 && sameMatch) {
      // Snapshot mounted anchor coordinates BEFORE Flutter rebuilds the next phase
      // (so `_SupplyBallTray` -> `_DiscardStrip` transitions still launch balls from exact spots!).
      _fxController.captureAnchors();
      _allowRefillAnim = true;
      final events = detectTableTransition(
        prevGame,
        nextGame,
        viewerIndex: c.viewerIndex,
      );
      _prevGame = nextGame;
      _prevStateVersion = nextVer;
      if (events.isNotEmpty) {
        unawaited(
          GameAudioManager.instance.playEvents(
            events,
            viewerIndex: c.viewerIndex,
            nextGame: nextGame,
          ),
        );
        final emitGen = _fxGen;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && emitGen == _fxGen) {
            _fxController.emit(events, viewerIndex: c.viewerIndex);
          }
        });
      }
    } else {
      _fxGen++;
      _allowRefillAnim = false;
      _fxController.clearAll();
      _prevGame = nextGame;
      _prevStateVersion = nextVer;
      _syncTableAudio();
    }
  }

  Map<String, String> _evolutionTargetBadges(
    GameState game,
    PlayerState? viewer,
  ) {
    if (viewer == null || (c.isMyTurn && game.awaitingDiscard)) return const {};
    return buildEvolutionTargetBadges(game, viewer);
  }

  void _openCardSheet(CardDef card, {required bool fromReserved}) {
    showCardActionSheet(
      context: context,
      controller: c,
      card: card,
      fromReserved: fromReserved,
      onBuy: () {
        if (c.hapticsEnabled) HapticFeedback.mediumImpact();
        final viewer = c.viewerIndex != null
            ? c.game.players[c.viewerIndex!]
            : null;
        final buy = viewer != null
            ? buildBuyAction(viewer, card, fromReserved: fromReserved)
            : null;
        if (buy != null) c.dispatchAction(buy);
      },
      onReserve: fromReserved
          ? null
          : () {
              if (c.hapticsEnabled) HapticFeedback.lightImpact();
              c.dispatchAction(ReserveAction.board(card.id));
            },
      onEvolve: (evo) {
        if (c.hapticsEnabled) HapticFeedback.mediumImpact();
        c.dispatchAction(evo);
      },
    );
  }

  void _confirmBlindReserve(int stage) {
    final pile = PileKey.fromStage(stage);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: c,
        builder: (ctx, _) {
          final game = c.game;
          final viewer =
              c.viewerIndex != null ? game.players[c.viewerIndex!] : null;
          final remaining = c.deckRemaining(pile);
          final canActMain =
              c.isMyTurn && !game.awaitingDiscard && !game.awaitingEvolve;
          final canReserve = canActMain &&
              remaining > 0 &&
              viewer != null &&
              viewer.reserved.length < maxReserved;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '第 $stage 阶牌库（剩余 $remaining 张）',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '盲订将从牌库顶暗抽 1 张加入你的预订区（对手看不到卡面）${game.tokenPool.master > 0 ? "，并获得 1 颗大师球" : "（当前无剩余大师球）"}。',
                    style: const TextStyle(color: AppPalette.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: canReserve
                        ? () async {
                            if (game.tokenPool.master <= 0) {
                              final ok = await confirmReserveWithoutMasterBall(
                                ctx,
                                cardLabel: '第 $stage 阶牌库顶（盲订）',
                              );
                              if (!ok || !ctx.mounted) return;
                            }
                            if (!ctx.mounted) return;
                            Navigator.of(ctx).pop();
                            if (c.hapticsEnabled) HapticFeedback.lightImpact();
                            c.dispatchAction(ReserveAction.deck(stage));
                          }
                        : null,
                    icon: const Icon(Icons.bookmark_add),
                    label: Text(
                      remaining <= 0
                          ? '该层牌库已空'
                          : canReserve
                              ? '盲订第 $stage 阶牌库顶'
                              : !canActMain
                                  ? '等待你的回合'
                                  : '预订区已满（3/3）',
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openGameMenu() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (c.roomCode != null)
                ListTile(
                  leading: const Icon(Icons.meeting_room_rounded,
                      color: AppPalette.gold),
                  title: Text('房间号：${c.roomCode}'),
                  subtitle: const Text('轻点复制发给好友'),
                  trailing: const Icon(Icons.copy, size: 18),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: c.roomCode!));
                    Navigator.of(ctx).pop();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制房间号')),
                    );
                  },
                ),
              if (c.hasMediaControls)
                ListTile(
                  leading: Icon(
                    c.localSpeakerOn
                        ? Icons.volume_up_rounded
                        : Icons.hearing_rounded,
                  ),
                  title: Text(c.localSpeakerOn ? '当前：扬声器外放' : '当前：听筒/耳机'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    c.toggleSpeaker();
                  },
                ),
              ValueListenableBuilder<bool>(
                valueListenable: GameAudioManager.instance.bgmEnabled,
                builder: (_, enabled, _) => SwitchListTile(
                  secondary: Icon(
                    enabled
                        ? Icons.music_note_rounded
                        : Icons.music_off_rounded,
                    color: enabled ? AppPalette.gold : AppPalette.textSecondary,
                  ),
                  title: const Text('背景音乐（BGM）'),
                  subtitle: Text(
                    c.hasMediaControls ? '语音频道开启时自动降音闪避' : '8-bit 掌机风格原创配乐',
                  ),
                  value: enabled,
                  onChanged: (v) =>
                      unawaited(GameAudioManager.instance.setBgmEnabled(v)),
                ),
              ),
                ValueListenableBuilder<bool>(
                  valueListenable: GameAudioManager.instance.sfxEnabled,
                  builder: (_, enabled, _) => SwitchListTile(
                    secondary: Icon(
                      enabled
                          ? Icons.graphic_eq_rounded
                          : Icons.volume_off_rounded,
                      color:
                          enabled ? AppPalette.gold : AppPalette.textSecondary,
                    ),
                    title: const Text('对局音效（SFX）'),
                    subtitle: const Text('取球、经典收服、进化与回合 8-bit 提示音'),
                    value: enabled,
                    onChanged: (v) =>
                        unawaited(GameAudioManager.instance.setSfxEnabled(v)),
                  ),
                ),
                ListTile(
                  key: const Key('in_game_custom_audio_btn'),
                  leading: const Icon(
                    Icons.library_music_rounded,
                    color: AppPalette.gold,
                  ),
                  title: const Text('自定义音乐与经典音效'),
                  subtitle: const Text('可导入《目标是宝可梦大师》《竹兰战》及进化/收服音效'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showCustomAudioSheet(context);
                  },
                ),
              ValueListenableBuilder<bool>(
                valueListenable: TableFxPrefs.animationsEnabled,
                builder: (_, enabled, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      secondary: Icon(
                        enabled
                            ? Icons.auto_awesome_rounded
                            : Icons.motion_photos_off_rounded,
                        color:
                            enabled ? AppPalette.gold : AppPalette.textSecondary,
                      ),
                      title: const Text('桌面基础动画'),
                      subtitle: const Text('飞牌、飞球、对手动作气泡与翻牌入场'),
                      value: enabled,
                      onChanged: (v) {
                        unawaited(TableFxPrefs.setEnabled(v));
                        if (!v) {
                          _fxGen++;
                          _fxController.clearAll();
                        }
                      },
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: TableFxPrefs.fancyEffectsEnabled,
                      builder: (_, fancyOn, _) => SwitchListTile(
                        key: const Key('in_game_fancy_fx_switch'),
                        secondary: Icon(
                          (enabled && fancyOn)
                              ? Icons.celebration_rounded
                              : Icons.blur_off_rounded,
                          color: (enabled && fancyOn)
                              ? AppPalette.cyanEvo
                              : AppPalette.textSecondary,
                        ),
                        title: const Text('复杂演出特效'),
                        subtitle: const Text('经典收服摇球、GBA 进化剧场与胜利礼花'),
                        value: enabled && fancyOn,
                        onChanged: enabled
                            ? (v) {
                                unawaited(TableFxPrefs.setFancyEnabled(v));
                                if (!v) {
                                  _fxGen++;
                                  _fxController.clearAll();
                                }
                              }
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
              if (c.canControlAiPace)
                ValueListenableBuilder<AiPaceSpeed>(
                  valueListenable: AiPacePrefs.speed,
                  builder: (_, pace, _) => Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.speed_rounded,
                            size: 20,
                            color: AppPalette.gold,
                          ),
                          SizedBox(width: 14),
                          Text(
                            '电脑出牌节奏（即时生效）',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<AiPaceSpeed>(
                        key: const Key('in_game_pace_selector'),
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
              ),
              ListTile(
                leading: const Icon(Icons.menu_book_rounded),
                title: const Text('规则速查'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  showQuickRulesSheet(context);
                },
              ),
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: const Text('本局记录'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showLogSheet();
                },
              ),
              ListTile(
                leading: const Icon(Icons.exit_to_app_rounded,
                    color: Colors.redAccent),
                title: Text(
                  c.isOnline ? '离开房间返回首页' : '保存并返回首页',
                  style: const TextStyle(color: Colors.redAccent),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  widget.onExit();
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _showLogSheet() {
    final logs = c.game.log.reversed.toList();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: SizedBox(
          height: 360,
          child: logs.isEmpty
              ? const Center(
                  child: Text(
                    '暂无对局记录',
                    style: TextStyle(color: AppPalette.textSecondary),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: logs.length,
                  separatorBuilder: (_, _) => const Divider(height: 12),
                  itemBuilder: (_, i) => Text(
                    logs[i],
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (!c.hasActiveGame) {
          return const Scaffold(
            backgroundColor: AppPalette.bgDeep,
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final game = c.game;
        final viewer =
            c.viewerIndex != null ? game.players[c.viewerIndex!] : null;
        final evoTargetBadges = _evolutionTargetBadges(game, viewer);
        final evoProgress = viewer != null
            ? buildEvolutionProgress(game, viewer)
            : const <EvolutionProgressItem>[];
        final canReserve = c.isMyTurn &&
            !game.awaitingDiscard &&
            !game.awaitingEvolve &&
            viewer != null &&
            viewer.reserved.length < maxReserved;

        return Scaffold(
          backgroundColor: AppPalette.bgDeep,
          body: RetroFeltBackground(
            child: SafeArea(
              child: Stack(
                children: [
                  LayoutBuilder(
                    builder: (context, screenBox) {
                      final screenSize = screenBox.biggest;
                      final landscapeTablet =
                          isLandscapeTabletLayout(screenSize);
                      if (landscapeTablet) {
                        return _buildLandscapeTabletLayout(
                          context: context,
                          game: game,
                          viewer: viewer,
                          evoTargetBadges: evoTargetBadges,
                          evoProgress: evoProgress,
                          canReserve: canReserve,
                        );
                      }
                      return _buildPhonePortraitLayout(
                        context: context,
                        game: game,
                        viewer: viewer,
                        evoTargetBadges: evoTargetBadges,
                        evoProgress: evoProgress,
                        canReserve: canReserve,
                      );
                    },
                  ),

                  // Non-blocking 60fps/144Hz tabletop animation overlay — kept
                  // outside LayoutBuilder so orientation/size transitions never
                  // remount it or drop active animations.
                  TableFxOverlay(
                    controller: _fxController,
                    anchors: _anchors,
                  ),

                  // Inline dismissible error banner if a move fails validation.
                  if (c.errorMessage != null)
                    Builder(
                      builder: (context) {
                        final screenSize = MediaQuery.sizeOf(context);
                        final landscapeTablet =
                            isLandscapeTabletLayout(screenSize);
                        return Positioned(
                          top: landscapeTablet ? 52 : 84,
                          left: landscapeTablet ? screenSize.width * 0.25 : 16,
                          right: landscapeTablet ? screenSize.width * 0.25 : 16,
                          child: Material(
                            color: Colors.redAccent.shade700,
                            borderRadius: BorderRadius.circular(10),
                            elevation: 6,
                            child: InkWell(
                              onTap: c.clearError,
                              borderRadius: BorderRadius.circular(10),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.error_outline,
                                        size: 18, color: Colors.white),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        c.errorMessage!,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    const Icon(Icons.close,
                                        size: 16, color: Colors.white70),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),

                  // Victory & tiebreak summary modal overlay.
                  if (game.isGameOver)
                    ValueListenableBuilder<bool>(
                      valueListenable: TableFxPrefs.animationsEnabled,
                      builder: (_, animOn, _) => ValueListenableBuilder<bool>(
                        valueListenable: TableFxPrefs.fancyEffectsEnabled,
                        builder: (_, fancyOn, _) => _VictoryOverlay(
                          game: game,
                          viewerIndex: c.viewerIndex,
                          showConfetti:
                              _allowRefillAnim && animOn && fancyOn,
                          onRematch: widget.onRematch,
                          onExit: widget.onExit,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSpecialCardsRow(
    GameState game,
    PlayerState? viewer, {
    double gap = 6.0,
    bool suppressBuyHighlight = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: KeyedSubtree(
            key: _anchors.keyFor('slot_legendary_0'),
            child: CardRefillReveal(
              cardKeyId: game.decks[PileKey.legendary]!.faceUp.first?.id ?? '',
              enabled: _allowRefillAnim && TableFxPrefs.animationsEnabled.value,
              child: SpecialCardTile(
                card: game.decks[PileKey.legendary]!.faceUp.first,
                deckRemaining: c.deckRemaining(PileKey.legendary),
                isLegendary: true,
                affordable: !suppressBuyHighlight &&
                    viewer != null &&
                    game.decks[PileKey.legendary]!.faceUp.first != null &&
                    canAfford(
                      viewer,
                      game.decks[PileKey.legendary]!.faceUp.first!,
                    ),
                dimmed: suppressBuyHighlight,
                viewerBonuses: viewer?.bonuses,
                onTap: () {
                  final card = game.decks[PileKey.legendary]!.faceUp.first;
                  if (card != null) _openCardSheet(card, fromReserved: false);
                },
              ),
            ),
          ),
        ),
        SizedBox(width: gap),
        Expanded(
          child: KeyedSubtree(
            key: _anchors.keyFor('slot_rare_0'),
            child: CardRefillReveal(
              cardKeyId: game.decks[PileKey.rare]!.faceUp.first?.id ?? '',
              enabled: _allowRefillAnim && TableFxPrefs.animationsEnabled.value,
              child: SpecialCardTile(
                card: game.decks[PileKey.rare]!.faceUp.first,
                deckRemaining: c.deckRemaining(PileKey.rare),
                isLegendary: false,
                affordable: !suppressBuyHighlight &&
                    viewer != null &&
                    game.decks[PileKey.rare]!.faceUp.first != null &&
                    canAfford(
                      viewer,
                      game.decks[PileKey.rare]!.faceUp.first!,
                    ),
                dimmed: suppressBuyHighlight,
                viewerBonuses: viewer?.bonuses,
                onTap: () {
                  final card = game.decks[PileKey.rare]!.faceUp.first;
                  if (card != null) _openCardSheet(card, fromReserved: false);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _showAllEvolutionsSheet(
    PlayerState viewer,
    List<EvolutionProgressItem> items,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.auto_awesome, color: AppPalette.cyanEvo, size: 18),
                  const SizedBox(width: 6),
                  Text(
                    '全部可进化宝可梦（${items.length}只）',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const Spacer(),
                  const Text(
                    '显示进化净增分',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppPalette.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.55,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final item = items[idx];
                    final target = item.availableTarget;
                    final net = item.netVpGain;
                    return InkWell(
                      onTap: target != null
                          ? () {
                              Navigator.of(ctx).pop();
                              _openCardSheet(
                                target,
                                fromReserved: !item.availableOnBoard,
                              );
                            }
                          : null,
                      borderRadius: BorderRadius.circular(9),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: retroPanelDecoration(
                          color: item.readyNow
                              ? const Color(0xFF103E4C)
                              : AppPalette.surface,
                          borderColor: item.readyNow
                              ? AppPalette.cyanEvo
                              : item.bonusesMet
                                  ? AppPalette.emerald
                                  : AppPalette.borderSubtle,
                          borderWidth: item.readyNow ? 1.6 : 1.1,
                          radius: 9,
                          hardShadowOffset: 1.5,
                        ),
                        child: Row(
                          children: [
                            PokemonSprite(
                              dexId: item.ownedCard.dexId,
                              nameZh: item.ownedCard.nameZh,
                              accentColor: item.ownedCard.bonus,
                              size: 32,
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 5),
                              child: Icon(
                                Icons.arrow_forward_rounded,
                                size: 15,
                                color: AppPalette.gold,
                              ),
                            ),
                            PokemonSprite(
                              dexId: item.targetSample.dexId,
                              nameZh: item.targetSample.nameZh,
                              accentColor: item.targetSample.bonus,
                              size: 36,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${item.ownedCard.nameZh} → ${item.targetSample.nameZh}${net > 0 ? " (净+$net分)" : ""}',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                      color: AppPalette.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      MiniBallIcon.fromColor(
                                        item.requiredColor,
                                        size: 13,
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          item.readyNow
                                              ? (item.availableOnBoard
                                                  ? '已在场上 · 点此查看或进化'
                                                  : '在预订区 · 点此查看或进化')
                                              : item.bonusesMet
                                                  ? '折扣已满 (${item.currentCount}/${item.requiredCount}) · 等待翻出'
                                                  : '还差 ${item.missingCount} 个折扣 (${item.currentCount}/${item.requiredCount})',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: item.readyNow
                                                ? AppPalette.cyanEvo
                                                : item.bonusesMet
                                                    ? AppPalette.emerald
                                                    : AppPalette.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            if (target != null)
                              const Icon(
                                Icons.chevron_right_rounded,
                                color: AppPalette.cyanEvo,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// First-Principles Landscape Dual-Pane Tabletop Layout crafted for Android
  /// tablets (Xiaomi Pad 9 Pro Max 13.3" 3:2, 16:10 tablets, and landscape windows).
  /// Tablets lock strictly to landscape; portrait-tablet bloat is removed.
  Widget _buildLandscapeTabletLayout({
    required BuildContext context,
    required GameState game,
    required PlayerState? viewer,
    required Map<String, String> evoTargetBadges,
    required List<EvolutionProgressItem> evoProgress,
    required bool canReserve,
  }) {
    final suppressBuyHighlight =
        c.isMyTurn && (game.awaitingEvolve || game.awaitingDiscard);
    return Padding(
      key: const Key('landscape_tablet_layout'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // LEFT PANE (58%): Large physical-proportion Pokémon card board.
          Expanded(
            flex: 58,
            child: LayoutBuilder(
              builder: (context, box) {
                final availH = box.maxHeight;
                final availW = box.maxWidth;
                final deckW = (availW * 0.068).clamp(42.0, 56.0);
                final cardW = ((availW - deckW - 8.0 - 24.0) / 4.0)
                    .clamp(88.0, 215.0);
                final specialH = (availH * 0.132).clamp(74.0, 112.0);
                final maxRowH = math.max(
                  96.0,
                  (availH - specialH - 28.0) / 3.0,
                );
                final idealRowH = (cardW * 1.38).clamp(120.0, 265.0);
                final rowH = math.min(maxRowH, idealRowH);

                return Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    SizedBox(
                      height: specialH,
                      child: _buildSpecialCardsRow(
                        game,
                        viewer,
                        gap: 10.0,
                        suppressBuyHighlight: suppressBuyHighlight,
                      ),
                    ),
                    for (final stage in const [3, 2, 1])
                      SizedBox(
                        height: rowH,
                        child: _NormalTierRow(
                          stage: stage,
                          deck: game.decks[PileKey.fromStage(stage)]!,
                          deckRemaining:
                              c.deckRemaining(PileKey.fromStage(stage)),
                          viewer: viewer,
                          evoTargetBadges: evoTargetBadges,
                          suppressBuyHighlight: suppressBuyHighlight,
                          canReserveDeck: canReserve,
                          anchors: _anchors,
                          refillAnimEnabled: _allowRefillAnim &&
                              TableFxPrefs.animationsEnabled.value,
                          deckWidth: deckW,
                          cardGap: 8.0,
                          onTapDeck: () => _confirmBlindReserve(stage),
                          onTapCard: (card) => _openCardSheet(
                            card,
                            fromReserved: false,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),

          const SizedBox(width: 12),

          // RIGHT PANE (42%): First-Principles Trainer Command Console.
          // Gestalt Grouping:
          //   [TOP PUBLIC ZONE]    Turn Ticker -> Opponents -> Enlarged Public Ball Bank
          //   [SUBTLE BREATHING]   Gentle divider separating Public vs. Personal zones
          //   [BOTTOM PERSONAL]    No-Scroll 2-Row Evo Matrix -> Physical Reserved Cards -> Hero Hand/Discount Dock
          Expanded(
            flex: 42,
            child: LayoutBuilder(
              builder: (context, rightBox) {
                final availH = rightBox.maxHeight;
                final hasDraftBar = c.draftTakeColors.isNotEmpty;
                final hasEvolveStrip = c.isMyTurn && game.awaitingEvolve;
                final hasDiscardBanner = c.isMyTurn && game.awaitingDiscard;
                final inModalPhase = hasEvolveStrip || hasDiscardBanner;

                // Dynamic height budgeting guarantees zero clipping even at 1024x680
                // with active draft bar or modal phase, while reclaiming 3:2 flagship
                // tablet surplus height directly into physical-proportion Reserved cards
                // & 56dp supply balls (eliminating any mid-column dead void!).
                final tallTablet = availH >= 820.0;
                final standardTablet = availH >= 720.0;
                final spaciousH = availH >= 660.0;
                final gap = tallTablet ? 10.0 : (standardTablet ? 8.0 : 5.0);

                // Keep ball names consistent across tablets (>= 640dp) unless a draft bar is open on short screens.
                final showBallNames =
                    tallTablet || (spaciousH && !hasDraftBar);
                // Match phone UX: hide EvolutionTrackerStrip during modal Evolve/Discard
                // so there are ZERO duplicate cyan evolution zones & ZERO hidden scroll!
                final showEvoTracker = viewer != null && !inModalPhase;
                final evoMaxRows =
                    (tallTablet || (standardTablet && !hasDraftBar)) ? 2 : 1;

                // Estimate fixed zones first, then allocate remaining height into Reserved cards
                // (up to 194dp on tall 3:2 tablets!) so cards feel physical and the right column
                // balances seamlessly with the full-height left board!
                final tickerH = spaciousH ? 38.0 : 34.0;
                final oppH = spaciousH ? 92.0 : 74.0;
                final bankH = (showBallNames
                        ? (tallTablet ? 112.0 : 104.0)
                        : 84.0) +
                    (hasDraftBar ? 44.0 : 0.0);
                final evoCount = evoProgress.length;
                final actualEvoRows = !showEvoTracker
                    ? 0
                    : evoCount == 0
                        ? 0
                        : (evoCount >= 4 && evoMaxRows == 2 ? 2 : 1);
                final evoH = !showEvoTracker
                    ? 0.0
                    : actualEvoRows == 0
                        ? 34.0
                        : (spaciousH
                            ? (actualEvoRows == 2 ? 142.0 : 86.0)
                            : (actualEvoRows == 2 ? 112.0 : 70.0));
                final dockH = (spaciousH ? 168.0 : 146.0) +
                    (hasEvolveStrip ? 96.0 : 0.0) +
                    (hasDiscardBanner ? 50.0 : 0.0);
                final fixedNonResH = tickerH +
                    oppH +
                    bankH +
                    evoH +
                    dockH +
                    gap * (showEvoTracker ? 5 : 4) +
                    22.0; // divider + reserved panel chrome base
                final freeForReserved =
                    viewer == null ? 0.0 : (availH - fixedNonResH - 40.0);
                final double reservedSlotH = tallTablet
                    ? freeForReserved.clamp(150.0, 198.0)
                    : standardTablet
                        ? freeForReserved.clamp(124.0, 166.0)
                        : freeForReserved.clamp(100.0, 128.0);
                final compactReserved = reservedSlotH < 118.0;

                final totalEstH = fixedNonResH +
                    (viewer == null ? 0.0 : (reservedSlotH + 40.0));
                final needsScroll = availH < totalEstH;

                final consoleColumn = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize:
                      needsScroll ? MainAxisSize.min : MainAxisSize.max,
                  children: [
                    // 1. Top Turn Ticker + inline quick action icons.
                    Row(
                      children: [
                        Expanded(
                          child: _TurnTickerStrip(
                            controller: c,
                            animateTransition: _allowRefillAnim &&
                                TableFxPrefs.animationsEnabled.value,
                            large: true,
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (c.hasMediaControls) ...[
                          _TabletQuickBtn(
                            icon: c.localMicMuted ? Icons.mic_off : Icons.mic,
                            active: !c.localMicMuted,
                            activeColor: AppPalette.emerald,
                            tooltip: c.localMicMuted ? '开启麦克风' : '静音',
                            onTap: c.toggleMic,
                          ),
                          const SizedBox(width: 4),
                          _TabletQuickBtn(
                            icon: c.localCameraOn
                                ? Icons.videocam
                                : Icons.videocam_off,
                            active: c.localCameraOn,
                            activeColor: AppPalette.cyanEvo,
                            tooltip:
                                c.localCameraOn ? '关闭摄像头' : '开启摄像头',
                            onTap: c.toggleCamera,
                          ),
                          const SizedBox(width: 4),
                        ],
                        _TabletQuickBtn(
                          icon: Icons.menu_book_rounded,
                          active: false,
                          activeColor: AppPalette.gold,
                          tooltip: '规则速查',
                          onTap: () => showQuickRulesSheet(context),
                        ),
                        const SizedBox(width: 4),
                        _TabletQuickBtn(
                          icon: Icons.history_rounded,
                          active: false,
                          activeColor: AppPalette.gold,
                          tooltip: '本局记录',
                          onTap: _showLogSheet,
                        ),
                        const SizedBox(width: 4),
                        _TabletQuickBtn(
                          icon: Icons.menu_rounded,
                          active: false,
                          activeColor: AppPalette.gold,
                          tooltip: '菜单与设置',
                          onTap: _openGameMenu,
                        ),
                      ],
                    ),
                    SizedBox(height: gap),

                    // 2. Crisp 3-Opponent HUD strip.
                    OpponentTopBar(
                      controller: c,
                      anchors: _anchors,
                      videoBuilder: widget.videoBuilder,
                      showUtilityColumn: false,
                      largeLayout: spaciousH,
                      onTapPlayer: (idx) => showPlayerInspectorSheet(
                        context: context,
                        player: game.players[idx],
                        isSelf: idx == c.viewerIndex,
                        enlargedVideo:
                            widget.videoBuilder?.call(context, idx, true),
                      ),
                      onOpenMenu: _openGameMenu,
                    ),
                    SizedBox(height: gap),

                    // 3. Public Supply Ball Bank (upper public zone).
                    PublicSupplyBank(
                      controller: c,
                      anchors: _anchors,
                      tabletConsoleMode: true,
                      showBallNames: showBallNames,
                    ),

                    // Gestalt Zone Boundary: crisp divider between Public Info (top)
                    // and cohesive Personal Command Deck (bottom) — bounded height, zero huge void!
                    if (!needsScroll)
                      Expanded(
                        child: Center(
                          child: Container(
                            height: 1.0,
                            margin: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.transparent,
                                  AppPalette.gold.withValues(alpha: 0.30),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      SizedBox(height: gap + 2),

                    // 4. Personal Command Deck: Evolution Matrix + Reserved Cards + Personal Dock.
                    if (showEvoTracker) ...[
                      EvolutionTrackerStrip(
                        items: evoProgress,
                        expanded: spaciousH,
                        maxRows: evoMaxRows,
                        onTapItem: (item) {
                          final target = item.availableTarget;
                          if (target != null) {
                            _openCardSheet(
                              target,
                              fromReserved: !item.availableOnBoard,
                            );
                          } else {
                            _showAllEvolutionsSheet(viewer, evoProgress);
                          }
                        },
                        onTapMore: () =>
                            _showAllEvolutionsSheet(viewer, evoProgress),
                      ),
                      SizedBox(height: gap),
                    ],

                    if (viewer != null) ...[
                      // 5. Physical-Proportion 3-Slot Reserved Panel (dimmed during Discard).
                      Opacity(
                        opacity: hasDiscardBanner ? 0.60 : 1.0,
                        child: KeyedSubtree(
                          key: _anchors.keyFor('my_reserved_tray'),
                          child: _InlineReservedPanel(
                            player: viewer,
                            evolutionBadgeLabels: evoTargetBadges,
                            suppressBuyHighlight: suppressBuyHighlight,
                            phaseSubtitle: hasDiscardBanner
                                ? '请先在下方弃回多余手球'
                                : hasEvolveStrip
                                    ? '仅可点击青框进化卡'
                                    : null,
                            slotHeight: reservedSlotH,
                            compact: compactReserved,
                            anchors: _anchors,
                            onTapCard: (card) =>
                                _openCardSheet(card, fromReserved: true),
                          ),
                        ),
                      ),
                      SizedBox(height: gap),
                    ],

                    // 6. Hero Bottom Personal Trainer Dashboard (Big "手球" + Big "折扣"!).
                    BottomTrainerDock(
                      controller: c,
                      anchors: _anchors,
                      tabletConsoleMode: true,
                      inlineReservedVisible: viewer != null,
                      localVideoPreview: widget.localVideoPreview,
                      onOpenReserved: () {
                        if (viewer == null) return;
                        showReservedSheet(
                          context: context,
                          player: viewer,
                          canActNow: c.isMyTurn &&
                              !game.awaitingDiscard &&
                              !game.awaitingEvolve,
                          evolutionBadgeLabels: evoTargetBadges,
                          onTapCard: (card) =>
                              _openCardSheet(card, fromReserved: true),
                        );
                      },
                      onOpenTeam: () {
                        if (viewer == null) return;
                        showPlayerInspectorSheet(
                          context: context,
                          player: viewer,
                          isSelf: true,
                        );
                      },
                    ),
                  ],
                );

                if (needsScroll) {
                  return SingleChildScrollView(child: consoleColumn);
                }
                return consoleColumn;
              },
            ),
          ),
        ],
      ),
    );
  }

  /// First-Principles Portrait Layout dedicated exclusively to mobile phones (360-430dp).
  Widget _buildPhonePortraitLayout({
    required BuildContext context,
    required GameState game,
    required PlayerState? viewer,
    required Map<String, String> evoTargetBadges,
    required List<EvolutionProgressItem> evoProgress,
    required bool canReserve,
  }) {
    final suppressBuyHighlight =
        c.isMyTurn && (game.awaitingEvolve || game.awaitingDiscard);
    final hasPhonePhaseStrip = suppressBuyHighlight;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 3),
          child: OpponentTopBar(
            controller: c,
            anchors: _anchors,
            videoBuilder: widget.videoBuilder,
            // Move utility icons to the Turn Ticker bar below, freeing +37-68dp width for opponent cards!
            showUtilityColumn: false,
            largeLayout: false,
            onTapPlayer: (idx) => showPlayerInspectorSheet(
              context: context,
              player: game.players[idx],
              isSelf: idx == c.viewerIndex,
              enlargedVideo: widget.videoBuilder?.call(context, idx, true),
            ),
            onOpenMenu: _openGameMenu,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 1, 8, 3),
          child: Row(
            children: [
              Expanded(
                child: _TurnTickerStrip(
                  controller: c,
                  animateTransition:
                      _allowRefillAnim && TableFxPrefs.animationsEnabled.value,
                  large: false,
                ),
              ),
              const SizedBox(width: 5),
              if (c.hasMediaControls) ...[
                _PhoneQuickBtn(
                  icon: c.localMicMuted ? Icons.mic_off : Icons.mic,
                  active: !c.localMicMuted,
                  activeColor: AppPalette.emerald,
                  tooltip: c.localMicMuted ? '开启麦克风' : '静音',
                  onTap: c.toggleMic,
                ),
                const SizedBox(width: 4),
                _PhoneQuickBtn(
                  icon: c.localCameraOn ? Icons.videocam : Icons.videocam_off,
                  active: c.localCameraOn,
                  activeColor: AppPalette.cyanEvo,
                  tooltip: c.localCameraOn ? '关闭摄像头' : '开启摄像头',
                  onTap: c.toggleCamera,
                ),
                const SizedBox(width: 4),
              ],
              _PhoneQuickBtn(
                icon: Icons.menu_rounded,
                active: false,
                activeColor: AppPalette.gold,
                tooltip: '菜单与规则',
                onTap: _openGameMenu,
              ),
            ],
          ),
        ),
        // Public Supply Ball Bank placed cleanly ABOVE the card market.
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: PublicSupplyBank(
            controller: c,
            anchors: _anchors,
            tabletConsoleMode: false,
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: LayoutBuilder(
              builder: (context, box) {
                final availH = box.maxHeight;
                final availW = box.maxWidth;
                final hasEvoItems = evoProgress.isNotEmpty;
                const deckW = 33.0;
                const cardGap = 4.0;
                final specialH = (availH * 0.135).clamp(58.0, 70.0);

                // Compute exact adaptive row count for no-scroll Phone Evolution Matrix.
                // Automatically hide the tracker during modal Evolve/Discard phases so
                // there is ZERO duplicate evolution card and +70dp taller board cards!
                final int evoRows;
                final double estTrackerH;
                if (hasPhonePhaseStrip || availH < 340 || viewer == null) {
                  evoRows = 0;
                  estTrackerH = 0.0;
                } else if (!hasEvoItems) {
                  evoRows = availH >= 390 ? 1 : 0;
                  estTrackerH = evoRows > 0 ? 26.0 : 0.0;
                } else {
                  final wantsTwoRows = evoProgress.length >= 4 && availH >= 500;
                  evoRows = wantsTwoRows ? 2 : 1;
                  estTrackerH = wantsTwoRows ? 116.0 : 76.0;
                }

                final gapTotal = estTrackerH > 0 ? 19.0 : 14.0;
                final cardW = ((availW - deckW - 5.0 - cardGap * 3) / 4.0)
                    .clamp(56.0, 120.0);
                final idealRowH = (cardW * 1.46).clamp(84.0, 142.0);
                final maxRowH = math.max(
                  48.0,
                  (availH - specialH - estTrackerH - gapTotal) / 3.0,
                );
                final rowH = math.min(maxRowH, idealRowH);

                return Column(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          SizedBox(
                            height: specialH,
                            child: _buildSpecialCardsRow(
                              game,
                              viewer,
                              gap: 6.0,
                              suppressBuyHighlight: suppressBuyHighlight,
                            ),
                          ),
                          const SizedBox(height: 4),
                          for (final stage in const [3, 2, 1]) ...[
                            SizedBox(
                              height: rowH,
                              child: _NormalTierRow(
                                stage: stage,
                                deck: game.decks[PileKey.fromStage(stage)]!,
                                deckRemaining:
                                    c.deckRemaining(PileKey.fromStage(stage)),
                                viewer: viewer,
                                evoTargetBadges: evoTargetBadges,
                                suppressBuyHighlight: suppressBuyHighlight,
                                canReserveDeck: canReserve,
                                anchors: _anchors,
                                refillAnimEnabled: _allowRefillAnim &&
                                    TableFxPrefs.animationsEnabled.value,
                                deckWidth: deckW,
                                cardGap: cardGap,
                                onTapDeck: () => _confirmBlindReserve(stage),
                                onTapCard: (card) => _openCardSheet(
                                  card,
                                  fromReserved: false,
                                ),
                              ),
                            ),
                            if (stage != 1) const SizedBox(height: 4.0),
                          ],
                        ],
                      ),
                    ),
                    if (evoRows > 0 && viewer != null) ...[
                      const SizedBox(height: 4),
                      EvolutionTrackerStrip(
                        items: evoProgress,
                        expanded: false,
                        maxRows: evoRows,
                        onTapItem: (item) {
                          final target = item.availableTarget;
                          if (target != null) {
                            _openCardSheet(
                              target,
                              fromReserved: !item.availableOnBoard,
                            );
                          } else {
                            _showAllEvolutionsSheet(viewer, evoProgress);
                          }
                        },
                        onTapMore: () =>
                            _showAllEvolutionsSheet(viewer, evoProgress),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 4),
        BottomTrainerDock(
          controller: c,
          anchors: _anchors,
          tabletConsoleMode: false,
          localVideoPreview: widget.localVideoPreview,
          onOpenReserved: () {
            if (viewer == null) return;
            showReservedSheet(
              context: context,
              player: viewer,
              canActNow: c.isMyTurn &&
                  !game.awaitingDiscard &&
                  !game.awaitingEvolve,
              evolutionBadgeLabels: evoTargetBadges,
              onTapCard: (card) => _openCardSheet(card, fromReserved: true),
            );
          },
          onOpenTeam: () {
            if (viewer == null) return;
            showPlayerInspectorSheet(
              context: context,
              player: viewer,
              isSelf: true,
            );
          },
        ),
      ],
    );
  }
}

class _TurnTickerStrip extends StatelessWidget {
  final GameSessionController controller;
  final bool animateTransition;
  final bool large;

  const _TurnTickerStrip({
    required this.controller,
    required this.animateTransition,
    this.large = false,
  });

  @override
  Widget build(BuildContext context) {
    final game = controller.game;
    final current = game.currentPlayer;
    final isFinalRound = game.endTriggeredByPlayerIndex != null;
    final myTurn = controller.isMyTurn;
    final inEvolve = myTurn && game.awaitingEvolve;
    final inDiscard = myTurn && game.awaitingDiscard;
    final turnLabel = myTurn
        ? (inDiscard
            ? '请弃球至 10 颗'
            : inEvolve
                ? '可免费进化！'
                : '轮到你了')
        : '${current.name} 思考中…';

    final Color bgColor;
    final Color borderColor;
    final Color dotColor;
    final Color labelColor;
    if (isFinalRound) {
      bgColor = const Color(0xFF4A1B12);
      borderColor = Colors.deepOrangeAccent;
      dotColor = Colors.deepOrangeAccent;
      labelColor = const Color(0xFFFFD8A8);
    } else if (inEvolve) {
      bgColor = const Color(0xFF0E3440);
      borderColor = AppPalette.cyanEvo;
      dotColor = AppPalette.cyanEvo;
      labelColor = AppPalette.cyanEvo;
    } else if (inDiscard) {
      bgColor = const Color(0xFF3E290D);
      borderColor = Colors.orangeAccent;
      dotColor = Colors.orangeAccent;
      labelColor = const Color(0xFFFFDE8A);
    } else if (myTurn) {
      bgColor = const Color(0xFF283A1C);
      borderColor = AppPalette.gold;
      dotColor = AppPalette.emerald;
      labelColor = AppPalette.gold;
    } else {
      bgColor = AppPalette.surface.withValues(alpha: 0.85);
      borderColor = AppPalette.borderSubtle;
      dotColor = AppPalette.gold;
      labelColor = Colors.white;
    }

    return AnimatedContainer(
      duration: animateTransition
          ? const Duration(milliseconds: 260)
          : Duration.zero,
      curve: Curves.easeOutCubic,
      height: large ? 38 : 30,
      padding: EdgeInsets.symmetric(horizontal: large ? 12 : 10),
      decoration: retroPanelDecoration(
        color: bgColor,
        borderColor: borderColor,
        borderWidth: (myTurn || isFinalRound) ? 1.6 : 1.1,
        radius: large ? 8 : 7,
        glowColor: (myTurn || isFinalRound) ? borderColor : null,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          Container(
            width: large ? 9 : 7.5,
            height: large ? 9 : 7.5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dotColor,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            flex: 3,
            child: Text(
              '第${game.turnNumber}回合 · $turnLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: large ? 13.5 : 11.5,
                fontWeight: FontWeight.w900,
                color: labelColor,
              ),
            ),
          ),
          if (isFinalRound) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.deepOrangeAccent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                '最终轮',
                style: TextStyle(
                  fontSize: large ? 10.5 : 9,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
          ],
          if ((controller.statusBanner ?? '').isNotEmpty) ...[
            const SizedBox(width: 6),
            Expanded(
              flex: 2,
              child: Text(
                controller.statusBanner!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: large ? 11.5 : 10,
                  color: AppPalette.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TabletQuickBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final String tooltip;
  final VoidCallback onTap;

  const _TabletQuickBtn({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 38,
          height: 38,
          decoration: retroPanelDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.22)
                : AppPalette.surface,
            borderColor: active ? activeColor : AppPalette.borderSubtle,
            borderWidth: active ? 1.5 : 1.2,
            radius: 8,
            hardShadowOffset: 1.5,
          ),
          child: Icon(
            icon,
            size: 19,
            color: active ? activeColor : AppPalette.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _PhoneQuickBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final String tooltip;
  final VoidCallback onTap;

  const _PhoneQuickBtn({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: 32,
          height: 30,
          decoration: retroPanelDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.22)
                : AppPalette.surface,
            borderColor: active ? activeColor : AppPalette.borderSubtle,
            borderWidth: active ? 1.5 : 1.2,
            radius: 7,
            hardShadowOffset: 1.5,
          ),
          child: Icon(
            icon,
            size: 17,
            color: active ? activeColor : AppPalette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// First-Principles Physical-Proportion 3-Slot Reserved Panel for Landscape Tablets.
/// Matches the main board's exact card grammar (colored top band, descending color-coded
/// cost column on the left, large centered sprite on the right, inline "暗订" badge in the
/// header so it NEVER covers Pokémon faces!).
class _InlineReservedPanel extends StatelessWidget {
  final PlayerState player;
  final Map<String, String> evolutionBadgeLabels;
  final bool suppressBuyHighlight;
  final String? phaseSubtitle;
  final double slotHeight;
  final bool compact;
  final TableAnchorRegistry anchors;
  final void Function(CardDef card) onTapCard;

  const _InlineReservedPanel({
    required this.player,
    required this.evolutionBadgeLabels,
    this.suppressBuyHighlight = false,
    this.phaseSubtitle,
    this.slotHeight = 140.0,
    this.compact = false,
    required this.anchors,
    required this.onTapCard,
  });

  @override
  Widget build(BuildContext context) {
    final hasReady = player.reserved.any(
      (c) =>
          evolutionBadgeLabels.containsKey(c.id) ||
          (!suppressBuyHighlight && canAfford(player, c)),
    );
    final slotH = slotHeight;

    return Container(
      key: const Key('inline_reserved_panel'),
      padding: EdgeInsets.fromLTRB(9, compact ? 5 : 7, 9, compact ? 6 : 8),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.90),
        borderColor: hasReady
            ? AppPalette.emerald.withValues(alpha: 0.85)
            : AppPalette.borderSubtle,
        borderWidth: hasReady ? 1.5 : 1.2,
        radius: 9,
        hardShadowOffset: 1.8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.bookmark_rounded,
                size: 14,
                color: AppPalette.legendaryAccent,
              ),
              const SizedBox(width: 5),
              Text(
                '我的预订区（${player.reserved.length}/$maxReserved）',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  phaseSubtitle ??
                      (player.reserved.isEmpty
                          ? '预订普通卡/牌库 +1大师球'
                          : '点卡即可捕捉或进化'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppPalette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 4 : 6),
          SizedBox(
            height: slotH,
            child: Row(
              children: [
                for (var i = 0; i < maxReserved; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: i < player.reserved.length
                        ? KeyedSubtree(
                            key: anchors.keyFor(
                                'my_reserved_card_${player.reserved[i].id}'),
                            child: _CompactReservedCardTile(
                              key: Key('inline_res_${player.reserved[i].id}'),
                              card: player.reserved[i],
                              player: player,
                              isBlind: player.blindReservedIds
                                  .contains(player.reserved[i].id),
                              isEvolutionTarget: evolutionBadgeLabels
                                  .containsKey(player.reserved[i].id),
                              evolutionBadgeText:
                                  evolutionBadgeLabels[player.reserved[i].id],
                              suppressBuyHighlight: suppressBuyHighlight,
                              compact: compact,
                              onTap: () => onTapCard(player.reserved[i]),
                            ),
                          )
                        : Container(
                            decoration: BoxDecoration(
                              color: AppPalette.surface.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppPalette.borderSubtle
                                    .withValues(alpha: 0.65),
                                width: 1.0,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.bookmark_border_rounded,
                                  size: 16,
                                  color: Colors.white.withValues(alpha: 0.24),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '空位 ${i + 1}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: Colors.white.withValues(alpha: 0.34),
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Physical-proportion mini Pokémon card tile for the tablet inline reserved panel:
/// - Top colored header: VP (high-contrast onColor) + Name + inline "暗订" badge + Bonus ball
/// - Body: Left descending color-tinted cost column (100% matching BoardCardTile!) + Right centered sprite
/// - Bottom micro-strip: evolution route + status tag
class _CompactReservedCardTile extends StatelessWidget {
  final CardDef card;
  final PlayerState player;
  final bool isBlind;
  final bool isEvolutionTarget;
  final String? evolutionBadgeText;
  final bool suppressBuyHighlight;
  final bool compact;
  final VoidCallback onTap;

  const _CompactReservedCardTile({
    super.key,
    required this.card,
    required this.player,
    required this.isBlind,
    required this.isEvolutionTarget,
    this.evolutionBadgeText,
    this.suppressBuyHighlight = false,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bonusVis = visualOfColor(card.bonus);
    final rawStatus = evaluateCardBuyStatus(player, card);
    final status =
        suppressBuyHighlight ? CardBuyStatus.unavailable : rawStatus;
    final evoReq = primaryEvolveRequirement(card);
    final evoTarget = speciesRepresentative(card.evolvesToSpeciesId);

    final Color borderColor;
    final double borderW;
    String? badgeLabel;
    Color? badgeBg;
    Color badgeFg = AppPalette.inkDark;
    if (isEvolutionTarget) {
      borderColor = AppPalette.cyanEvo;
      borderW = 2.1;
      badgeLabel = evolutionBadgeText ?? '进化↑';
      badgeBg = AppPalette.cyanEvo;
    } else if (status == CardBuyStatus.direct) {
      borderColor = AppPalette.emerald;
      borderW = 1.9;
      badgeLabel = '可捕';
      badgeBg = AppPalette.emerald;
    } else if (status == CardBuyStatus.viaMaster) {
      borderColor = AppPalette.gold;
      borderW = 1.8;
      badgeLabel = '大师';
      badgeBg = AppPalette.gold;
    } else {
      borderColor = bonusVis.primary.withValues(alpha: 0.65);
      borderW = 1.2;
    }

    // Match main board cost order: descending by amount!
    final costs = <(PayableToken, int, bool)>[];
    for (final t in payableOrder) {
      final raw = card.cost[t];
      if (raw <= 0) continue;
      final disc = t == PayableToken.master
          ? 0
          : player.bonuses[t.asBallColor!];
      final rem = math.max(0, raw - disc);
      costs.add((t, raw, rem == 0));
    }
    costs.sort((a, b) => b.$2.compareTo(a.$2));

    final headerFg = bonusVis.onColor;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppPalette.cardFace, bonusVis.cardTint],
          ),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor, width: borderW),
          boxShadow: [
            const BoxShadow(
              color: Color(0x88050C09),
              offset: Offset(0, 2),
              blurRadius: 0,
            ),
            if (isEvolutionTarget || status != CardBuyStatus.unavailable)
              BoxShadow(
                color: borderColor.withValues(alpha: 0.34),
                blurRadius: 6,
              ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Colored header bar: VP + Name + inline "暗订" pill + Bonus Pokéball.
            Container(
              height: compact ? 22 : 25,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [bonusVis.light, bonusVis.primary],
                ),
                border: const Border(
                  bottom: BorderSide(color: Color(0x8819221F), width: 0.9),
                ),
              ),
              child: Row(
                children: [
                  if (card.points > 0) ...[
                    Text(
                      '${card.points}',
                      style: TextStyle(
                        fontSize: compact ? 13.5 : 15.5,
                        fontWeight: FontWeight.w900,
                        color: headerFg,
                        height: 1.0,
                        shadows: headerFg == Colors.white
                            ? const [
                                Shadow(
                                  color: AppPalette.inkDark,
                                  offset: Offset(1, 1),
                                ),
                              ]
                            : null,
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      card.nameZh,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compact ? 10.5 : 12,
                        fontWeight: FontWeight.w900,
                        color: headerFg,
                        height: 1.05,
                      ),
                    ),
                  ),
                  if (isBlind) ...[
                    const SizedBox(width: 3),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xF02B174A),
                        borderRadius: BorderRadius.circular(3.5),
                        border: Border.all(
                          color: AppPalette.legendaryAccent,
                          width: 0.85,
                        ),
                      ),
                      child: const Text(
                        '暗订',
                        style: TextStyle(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.cardFace,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 3),
                  MiniBallIcon.fromColor(
                    card.bonus,
                    size: compact ? 13.5 : 16,
                    withHalo: true,
                  ),
                ],
              ),
            ),

            // Body: Left descending colored cost column + Right centered artwork (matches BoardCardTile!).
            Expanded(
              child: LayoutBuilder(
                builder: (context, bodyBox) {
                  final hasFooter =
                      (evoReq != null && evoTarget != null) || badgeLabel != null;
                  final footerH = hasFooter ? (compact ? 17.0 : 20.0) : 0.0;
                  final artAreaH = math.max(30.0, bodyBox.maxHeight - footerH);
                  final spriteSz = math
                      .min(artAreaH * 0.86, bodyBox.maxWidth * 0.56)
                      .clamp(38.0, 74.0);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            5,
                            compact ? 2 : 4,
                            5,
                            compact ? 1 : 2,
                          ),
                          child: Row(
                            children: [
                              // Left: Descending color-tinted cost column matching BoardCardTile!
                              Align(
                                alignment: Alignment.bottomLeft,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.bottomLeft,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      for (var i = 0; i < costs.length; i++) ...[
                                        if (i > 0)
                                          SizedBox(height: compact ? 2 : 3),
                                        Builder(
                                          builder: (_) {
                                            final (tok, raw, covered) = costs[i];
                                            final tVis = visualOfToken(tok);
                                            return Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 4.5,
                                                vertical: 1.8,
                                              ),
                                              decoration: BoxDecoration(
                                                color: covered
                                                    ? const Color(0xFFDCFCE7)
                                                    : Color.alphaBlend(
                                                        tVis.primary.withValues(
                                                            alpha: 0.18),
                                                        Colors.white,
                                                      ),
                                                borderRadius:
                                                    BorderRadius.circular(4.5),
                                                border: Border.all(
                                                  color: covered
                                                      ? AppPalette.emerald
                                                      : tVis.primary.withValues(
                                                          alpha: 0.72),
                                                  width: 0.9,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  MiniBallIcon(
                                                    token: tok,
                                                    size: compact ? 11.5 : 13.5,
                                                  ),
                                                  const SizedBox(width: 3),
                                                  Text(
                                                    '$raw',
                                                    style: TextStyle(
                                                      fontSize:
                                                          compact ? 10.5 : 12,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      color: covered
                                                          ? const Color(
                                                              0xFF15803D)
                                                          : AppPalette.inkDark,
                                                      height: 1.0,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              // Right: Big centered Pokémon sprite with subtle circular emblem.
                              Expanded(
                                child: Center(
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      Container(
                                        width: spriteSz * 0.90,
                                        height: spriteSz * 0.90,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: bonusVis.primary
                                              .withValues(alpha: 0.11),
                                        ),
                                      ),
                                      PokemonSprite(
                                        dexId: card.dexId,
                                        nameZh: card.nameZh,
                                        accentColor: card.bonus,
                                        size: spriteSz,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Bottom micro-strip: evolution route + action badge (never overlapping sprite!).
                      if (hasFooter)
                        Container(
                          height: footerH,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          decoration: BoxDecoration(
                            color: AppPalette.cardFace.withValues(alpha: 0.88),
                            border: Border(
                              top: BorderSide(
                                color: bonusVis.primary.withValues(alpha: 0.25),
                                width: 0.7,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              if (evoReq != null && evoTarget != null)
                                Expanded(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '${evoReq.$2}',
                                          style: const TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w900,
                                            color: AppPalette.inkDark,
                                          ),
                                        ),
                                        const SizedBox(width: 1.5),
                                        MiniBallIcon.fromColor(
                                          evoReq.$1,
                                          size: 11,
                                        ),
                                        Text(
                                          '→${evoTarget.nameZh}',
                                          style: const TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                            color: AppPalette.inkDark,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              else
                                const Spacer(),
                              if (badgeLabel != null) ...[
                                const SizedBox(width: 3),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4.5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeBg,
                                    borderRadius: BorderRadius.circular(3.5),
                                    border: Border.all(
                                      color: AppPalette.inkDark,
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Text(
                                    badgeLabel,
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w900,
                                      color: badgeFg,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NormalTierRow extends StatelessWidget {
  final int stage;
  final DeckState deck;
  final int deckRemaining;
  final PlayerState? viewer;
  final Map<String, String> evoTargetBadges;
  final bool suppressBuyHighlight;
  final bool canReserveDeck;
  final TableAnchorRegistry anchors;
  final bool refillAnimEnabled;
  final double deckWidth;
  final double cardGap;
  final VoidCallback onTapDeck;
  final void Function(CardDef card) onTapCard;

  const _NormalTierRow({
    required this.stage,
    required this.deck,
    required this.deckRemaining,
    required this.viewer,
    required this.evoTargetBadges,
    this.suppressBuyHighlight = false,
    required this.canReserveDeck,
    required this.anchors,
    required this.refillAnimEnabled,
    this.deckWidth = 28.0,
    this.cardGap = 4.0,
    required this.onTapDeck,
    required this.onTapCard,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        KeyedSubtree(
          key: anchors.keyFor('deck_$stage'),
          child: DeckStubTile(
            key: Key('deck_tier_$stage'),
            stage: stage,
            remaining: deckRemaining,
            canReserve: canReserveDeck,
            width: deckWidth,
            onTap: onTapDeck,
          ),
        ),
        SizedBox(width: cardGap + 1),
        for (var i = 0; i < deck.faceUp.length; i++) ...[
          if (i > 0) SizedBox(width: cardGap),
          Expanded(
            child: KeyedSubtree(
              key: anchors.keyFor('slot_${stage}_$i'),
              child: deck.faceUp[i] == null
                  ? Container(
                      decoration: BoxDecoration(
                        color: AppPalette.surface.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white10),
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        '已空',
                        style: TextStyle(fontSize: 11, color: Colors.white24),
                      ),
                    )
                  : CardRefillReveal(
                      cardKeyId: deck.faceUp[i]!.id,
                      enabled: refillAnimEnabled,
                      child: BoardCardTile(
                        key: Key('card_${deck.faceUp[i]!.id}'),
                        card: deck.faceUp[i]!,
                        affordable: !suppressBuyHighlight &&
                            viewer != null &&
                            canAfford(viewer!, deck.faceUp[i]!),
                        buyStatus: suppressBuyHighlight
                            ? CardBuyStatus.unavailable
                            : evaluateCardBuyStatus(
                                viewer,
                                deck.faceUp[i]!,
                              ),
                        isEvolutionTarget:
                            evoTargetBadges.containsKey(deck.faceUp[i]!.id),
                        evolutionBadgeText:
                            evoTargetBadges[deck.faceUp[i]!.id],
                        suppressEvoMetHighlight: suppressBuyHighlight,
                        dimmed: suppressBuyHighlight &&
                            !evoTargetBadges.containsKey(deck.faceUp[i]!.id),
                        viewerBonuses: viewer?.bonuses,
                        onTap: () => onTapCard(deck.faceUp[i]!),
                      ),
                    ),
            ),
          ),
        ],
      ],
    );
  }
}

class _VictoryOverlay extends StatelessWidget {
  final GameState game;
  final int? viewerIndex;
  final bool showConfetti;
  final VoidCallback? onRematch;
  final VoidCallback onExit;

  const _VictoryOverlay({
    required this.game,
    required this.viewerIndex,
    required this.showConfetti,
    required this.onRematch,
    required this.onExit,
  });

  @override
  Widget build(BuildContext context) {
    final winners = gameWinners(game);
    final winnerIds = winners.map((w) => w.id).toSet();
    final sorted = List<PlayerState>.of(game.players)
      ..sort((a, b) {
        final c1 = b.points.compareTo(a.points);
        if (c1 != 0) return c1;
        final c2 = b.evolved.length.compareTo(a.evolved.length);
        if (c2 != 0) return c2;
        return b.totalOwnedCount.compareTo(a.totalOwnedCount);
      });
    final viewerWon = viewerIndex != null &&
        winnerIds.contains(game.players[viewerIndex!].id);

    return Stack(
      children: [
        Container(
          color: Colors.black.withValues(alpha: 0.72),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 360),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppPalette.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: AppPalette.gold, width: 2),
              ),
              child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              viewerWon ? Icons.emoji_events_rounded : Icons.flag_rounded,
              size: 46,
              color: AppPalette.gold,
            ),
            const SizedBox(height: 8),
            Text(
              winners.length > 1
                  ? '平局共享冠军！'
                  : viewerWon
                      ? '恭喜夺冠！'
                      : '${winners.first.name} 获胜',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: AppPalette.gold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '共 ${game.turnNumber} 回合 · 平局按进化数 → 宝可梦总数判定',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppPalette.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < sorted.length; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: winnerIds.contains(sorted[i].id)
                      ? AppPalette.gold.withValues(alpha: 0.16)
                      : AppPalette.bgMid,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: winnerIds.contains(sorted[i].id)
                        ? AppPalette.gold
                        : AppPalette.borderSubtle,
                  ),
                ),
                child: Row(
                  children: [
                    Text(
                      '#${i + 1}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        color: AppPalette.gold,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        sorted[i].name,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                    Text(
                      '${sorted[i].points}分 · 进化${sorted[i].evolved.length} · 持有${sorted[i].totalOwnedCount}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppPalette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: onExit,
                    child: const Text('返回首页'),
                  ),
                ),
                if (onRematch != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: onRematch,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppPalette.gold,
                        foregroundColor: const Color(0xFF0F172A),
                      ),
                      child: const Text(
                        '再来一局',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    ),
    ),
        if (viewerWon && showConfetti)
          Positioned.fill(
            child: VictoryConfettiOverlay(
              enabled: showConfetti,
            ),
          ),
      ],
    );
  }
}
