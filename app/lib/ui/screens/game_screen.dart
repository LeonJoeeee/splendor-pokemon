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
    final desired = GameAudioManager.isClimaxPhase(c.game)
        ? BgmTrack.finalRound
        : BgmTrack.table;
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

  Set<String> _evolutionTargetIds(GameState game, PlayerState? viewer) {
    if (viewer == null) return const {};
    final ids = <String>{};
    for (final evo in legalEvolutions(game, viewer)) {
      ids.add(evo.toCardId);
    }
    return ids;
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
                        ? () {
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
        final evoTargets = _evolutionTargetIds(game, viewer);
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
              child: LayoutBuilder(
                builder: (context, screenBox) {
                  final screenSize = screenBox.biggest;
                  final landscapeTablet = isLandscapeTabletLayout(screenSize);
                  final portraitTablet = isPortraitTabletLayout(screenSize);

                  return Stack(
                    children: [
                      if (landscapeTablet)
                        _buildLandscapeTabletLayout(
                          context: context,
                          game: game,
                          viewer: viewer,
                          evoTargets: evoTargets,
                          evoProgress: evoProgress,
                          canReserve: canReserve,
                        )
                      else
                        Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth:
                                  portraitTablet ? 780.0 : double.infinity,
                            ),
                            child: _buildPortraitLayout(
                              context: context,
                              game: game,
                              viewer: viewer,
                              evoTargets: evoTargets,
                              evoProgress: evoProgress,
                              canReserve: canReserve,
                              portraitTablet: portraitTablet,
                            ),
                          ),
                        ),

                      // Non-blocking 60fps/144Hz tabletop animation overlay.
                      TableFxOverlay(
                        controller: _fxController,
                        anchors: _anchors,
                      ),

                      // Inline dismissible error banner if a move fails validation.
                      if (c.errorMessage != null)
                        Positioned(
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
                        ),

                      // Victory & tiebreak summary modal overlay.
                      if (game.isGameOver)
                        ValueListenableBuilder<bool>(
                          valueListenable: TableFxPrefs.animationsEnabled,
                          builder: (_, animOn, _) =>
                              ValueListenableBuilder<bool>(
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
                  );
                },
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
                affordable: viewer != null &&
                    game.decks[PileKey.legendary]!.faceUp.first != null &&
                    canAfford(
                      viewer,
                      game.decks[PileKey.legendary]!.faceUp.first!,
                    ),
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
                affordable: viewer != null &&
                    game.decks[PileKey.rare]!.faceUp.first != null &&
                    canAfford(
                      viewer,
                      game.decks[PileKey.rare]!.faceUp.first!,
                    ),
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

  /// Landscape dual-pane tabletop layout crafted for 13.3" 3:2 (Xiaomi Pad 9 Pro Max)
  /// and 16:10 Android tablets.
  Widget _buildLandscapeTabletLayout({
    required BuildContext context,
    required GameState game,
    required PlayerState? viewer,
    required Set<String> evoTargets,
    required List<EvolutionProgressItem> evoProgress,
    required bool canReserve,
  }) {
    return Padding(
      key: const Key('landscape_tablet_layout'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // LEFT PANE (61%): Large physical-proportion Pokémon card board.
          Expanded(
            flex: 61,
            child: LayoutBuilder(
              builder: (context, box) {
                final availH = box.maxHeight;
                final availW = box.maxWidth;
                final deckW = (availW * 0.068).clamp(44.0, 58.0);
                final cardW = ((availW - deckW - 8.0 - 24.0) / 4.0)
                    .clamp(92.0, 220.0);
                final specialH = (availH * 0.135).clamp(76.0, 114.0);
                final maxRowH = math.max(
                  100.0,
                  (availH - specialH - 28.0) / 3.0,
                );
                final idealRowH = (cardW * 1.36).clamp(124.0, 265.0);
                final rowH = math.min(maxRowH, idealRowH);

                return Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    SizedBox(
                      height: specialH,
                      child: _buildSpecialCardsRow(game, viewer, gap: 10.0),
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
                          evoTargets: evoTargets,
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

          // RIGHT PANE (39%): Persistent Trainer Command Console.
          // Upper public half = Turn Ticker + Opponents + Public Supply Bank.
          // Lower personal half = Evolution Tracker + Inline Reserved Hand + Personal Dock.
          Expanded(
            flex: 39,
            child: LayoutBuilder(
              builder: (context, rightBox) {
                final spaciousH = rightBox.maxHeight >= 640.0;
                final gap = spaciousH ? 8.0 : 5.0;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Top Turn Ticker + inline quick action icons (Voice/Cam/Rules/Log/Menu).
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

                    // 2. Spacious 3-Opponent HUD strip (100% width).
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

                    // 3. Public Supply Ball Bank — positioned in the upper public zone,
                    //    cleanly separated from the player's own bottom resource dock!
                    PublicSupplyBank(
                      controller: c,
                      anchors: _anchors,
                      tabletConsoleMode: true,
                      showBallNames: spaciousH,
                    ),
                    SizedBox(height: gap),

                    // 4. Personal Evolution Tracker Strip.
                    if (viewer != null) ...[
                      SizedBox(
                        height: evoProgress.isEmpty
                            ? (spaciousH ? 40 : 28)
                            : (spaciousH ? 80 : 60),
                        child: EvolutionTrackerStrip(
                          items: evoProgress,
                          expanded: spaciousH,
                          onTapItem: (item) {
                            final target = item.availableTarget;
                            if (target != null) {
                              _openCardSheet(
                                target,
                                fromReserved: !item.availableOnBoard,
                              );
                            } else {
                              showPlayerInspectorSheet(
                                context: context,
                                player: viewer,
                                isSelf: true,
                              );
                            }
                          },
                        ),
                      ),
                      SizedBox(height: gap),

                      // 5. Inline 3-slot Reserved Hand panel (always visible on tablet!).
                      Expanded(
                        child: KeyedSubtree(
                          key: _anchors.keyFor('my_reserved_tray'),
                          child: _InlineReservedPanel(
                            player: viewer,
                            evolutionTargetIds: evoTargets,
                            onTapCard: (card) =>
                                _openCardSheet(card, fromReserved: true),
                          ),
                        ),
                      ),
                      SizedBox(height: gap),
                    ] else
                      const Spacer(),

                    // 6. Redesigned Bottom Personal Trainer Dashboard ("手球" vs "折扣").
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
                          evolutionTargetIds: evoTargets,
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
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Portrait layout (compact phone 360-430dp + proportional portrait tablet up to 780dp).
  Widget _buildPortraitLayout({
    required BuildContext context,
    required GameState game,
    required PlayerState? viewer,
    required Set<String> evoTargets,
    required List<EvolutionProgressItem> evoProgress,
    required bool canReserve,
    required bool portraitTablet,
  }) {
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(8, portraitTablet ? 8 : 5, 8, 3),
          child: OpponentTopBar(
            controller: c,
            anchors: _anchors,
            videoBuilder: widget.videoBuilder,
            largeLayout: portraitTablet,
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
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
          child: _TurnTickerStrip(
            controller: c,
            animateTransition:
                _allowRefillAnim && TableFxPrefs.animationsEnabled.value,
            large: portraitTablet,
          ),
        ),
        // Public Supply Ball Bank placed ABOVE the card grid so players never
        // confuse the shared ball pool with their own personal bottom ball dock.
        Padding(
          padding: EdgeInsets.fromLTRB(8, 0, 8, portraitTablet ? 6 : 4),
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
                final deckW = portraitTablet ? 44.0 : 28.0;
                final cardGap = portraitTablet ? 7.0 : 4.0;
                final specialH = portraitTablet
                    ? (availH * 0.115).clamp(72.0, 96.0)
                    : (availH * 0.132).clamp(54.0, 68.0);
                // On very short viewports (e.g. 360x640 during free evolution / discard),
                // temporarily yield EvolutionTrackerStrip so the 3 card rows never overflow.
                final trackerH = (availH < 340 && !portraitTablet)
                    ? 0.0
                    : hasEvoItems
                        ? (portraitTablet
                            ? (availH * 0.11).clamp(72.0, 88.0)
                            : (availH * 0.135).clamp(52.0, 72.0))
                        : (availH >= 380 ? (portraitTablet ? 36.0 : 24.0) : 0.0);
                final gapTotal = trackerH > 0 ? 22.0 : 16.0;
                final cardW = ((availW - deckW - 5.0 - cardGap * 3) / 4.0)
                    .clamp(56.0, 185.0);
                final idealRowH = portraitTablet
                    ? (cardW * 1.40).clamp(130.0, 224.0)
                    : (cardW * 1.48).clamp(88.0, 144.0);
                final maxRowH = math.max(
                  48.0,
                  (availH - specialH - trackerH - gapTotal) / 3.0,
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
                              gap: portraitTablet ? 8.0 : 6.0,
                            ),
                          ),
                          const SizedBox(height: 5),
                          for (final stage in const [3, 2, 1]) ...[
                            SizedBox(
                              height: rowH,
                              child: _NormalTierRow(
                                stage: stage,
                                deck: game.decks[PileKey.fromStage(stage)]!,
                                deckRemaining:
                                    c.deckRemaining(PileKey.fromStage(stage)),
                                viewer: viewer,
                                evoTargets: evoTargets,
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
                            if (stage != 1)
                              SizedBox(height: portraitTablet ? 6.0 : 4.5),
                          ],
                        ],
                      ),
                    ),
                    if (trackerH > 0 && viewer != null) ...[
                      const SizedBox(height: 5),
                      SizedBox(
                        height: trackerH,
                        child: EvolutionTrackerStrip(
                          items: evoProgress,
                          expanded: portraitTablet,
                          onTapItem: (item) {
                            final target = item.availableTarget;
                            if (target != null) {
                              _openCardSheet(
                                target,
                                fromReserved: !item.availableOnBoard,
                              );
                            } else {
                              showPlayerInspectorSheet(
                                context: context,
                                player: viewer,
                                isSelf: true,
                              );
                            }
                          },
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 5),
        BottomTrainerDock(
          controller: c,
          anchors: _anchors,
          tabletConsoleMode: portraitTablet,
          localVideoPreview: widget.localVideoPreview,
          onOpenReserved: () {
            if (viewer == null) return;
            showReservedSheet(
              context: context,
              player: viewer,
              canActNow: c.isMyTurn &&
                  !game.awaitingDiscard &&
                  !game.awaitingEvolve,
              evolutionTargetIds: evoTargets,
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
    final turnLabel = controller.isMyTurn
        ? (game.awaitingDiscard
            ? '请弃球至 10 颗'
            : game.awaitingEvolve
                ? '可免费进化！'
                : '轮到你了')
        : '${current.name} 思考中…';

    return AnimatedContainer(
      duration: animateTransition
          ? const Duration(milliseconds: 260)
          : Duration.zero,
      curve: Curves.easeOutCubic,
      height: large ? 34 : 24,
      padding: EdgeInsets.symmetric(horizontal: large ? 12 : 10),
      decoration: retroPanelDecoration(
        color: isFinalRound
            ? const Color(0xFF4A1B12)
            : controller.isMyTurn
                ? const Color(0xFF283A1C)
                : AppPalette.surface.withValues(alpha: 0.85),
        borderColor: isFinalRound
            ? Colors.deepOrangeAccent
            : controller.isMyTurn
                ? AppPalette.gold
                : AppPalette.borderSubtle,
        borderWidth: (controller.isMyTurn || isFinalRound) ? 1.5 : 1.1,
        radius: large ? 8 : 6,
        glowColor: isFinalRound
            ? Colors.deepOrangeAccent
            : controller.isMyTurn
                ? AppPalette.gold
                : null,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          Container(
            width: large ? 9 : 7,
            height: large ? 9 : 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: controller.isMyTurn
                  ? AppPalette.emerald
                  : AppPalette.gold,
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
                fontSize: large ? 13.5 : 11,
                fontWeight: FontWeight.w800,
                color: controller.isMyTurn ? AppPalette.gold : Colors.white,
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
          width: 34,
          height: 34,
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
            size: 18,
            color: active ? activeColor : AppPalette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Persistent 3-slot Reserved Hand panel displayed directly inside the landscape
/// tablet right console so players see and tap their reserved Pokémon at a glance.
class _InlineReservedPanel extends StatelessWidget {
  final PlayerState player;
  final Set<String> evolutionTargetIds;
  final void Function(CardDef card) onTapCard;

  const _InlineReservedPanel({
    required this.player,
    required this.evolutionTargetIds,
    required this.onTapCard,
  });

  @override
  Widget build(BuildContext context) {
    final hasReady = player.reserved.any(
      (c) => canAfford(player, c) || evolutionTargetIds.contains(c.id),
    );
    return Container(
      key: const Key('inline_reserved_panel'),
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.90),
        borderColor: hasReady
            ? AppPalette.emerald.withValues(alpha: 0.85)
            : AppPalette.borderSubtle,
        borderWidth: hasReady ? 1.5 : 1.2,
        radius: 9,
        hardShadowOffset: 2.0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.bookmark_rounded,
                size: 16,
                color: AppPalette.legendaryAccent,
              ),
              const SizedBox(width: 5),
              Text(
                '我的预订区（${player.reserved.length}/$maxReserved）',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  player.reserved.isEmpty ? '点选普通卡或牌库预订 +1大师球' : '点卡即可捕捉',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppPalette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final slotW = ((box.maxWidth - 16) / 3.0).clamp(56.0, 172.0);
                final cardH = math.max(
                  0.0,
                  math.min(box.maxHeight, slotW * 1.48),
                );
                return Center(
                  child: SizedBox(
                    height: cardH,
                    child: Row(
                      children: [
                        for (var i = 0; i < maxReserved; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Expanded(
                            child: i < player.reserved.length
                                ? Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      BoardCardTile(
                                        key: Key(
                                            'inline_res_${player.reserved[i].id}'),
                                        card: player.reserved[i],
                                        affordable: canAfford(
                                            player, player.reserved[i]),
                                        buyStatus: evaluateCardBuyStatus(
                                          player,
                                          player.reserved[i],
                                        ),
                                        isEvolutionTarget: evolutionTargetIds
                                            .contains(player.reserved[i].id),
                                        viewerBonuses: player.bonuses,
                                        onTap: () =>
                                            onTapCard(player.reserved[i]),
                                      ),
                                      if (player.blindReservedIds
                                          .contains(player.reserved[i].id))
                                        Positioned(
                                          left: 4,
                                          top: 24,
                                          child: IgnorePointer(
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 4,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xE6311D52),
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                                border: Border.all(
                                                  color:
                                                      AppPalette.legendaryAccent,
                                                  width: 0.9,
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
                                          ),
                                        ),
                                    ],
                                  )
                                : Container(
                                    decoration: BoxDecoration(
                                      color: AppPalette.surface
                                          .withValues(alpha: 0.35),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppPalette.borderSubtle
                                            .withValues(alpha: 0.7),
                                        width: 1.1,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.bookmark_border_rounded,
                                          size: 20,
                                          color: Colors.white
                                              .withValues(alpha: 0.22),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          '空位 ${i + 1}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.white
                                                .withValues(alpha: 0.32),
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
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _NormalTierRow extends StatelessWidget {
  final int stage;
  final DeckState deck;
  final int deckRemaining;
  final PlayerState? viewer;
  final Set<String> evoTargets;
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
    required this.evoTargets,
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
                        affordable: viewer != null &&
                            canAfford(viewer!, deck.faceUp[i]!),
                        buyStatus: evaluateCardBuyStatus(
                          viewer,
                          deck.faceUp[i]!,
                        ),
                        isEvolutionTarget:
                            evoTargets.contains(deck.faceUp[i]!.id),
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
