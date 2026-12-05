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
import '../theme.dart';
import '../widgets/card_action_sheet.dart';
import '../widgets/card_helpers.dart';
import '../widgets/card_tile.dart';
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
    final desired = c.game.endTriggeredByPlayerIndex != null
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
          GameAudioManager.instance.playEvents(events, viewerIndex: c.viewerIndex),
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
                    color: enabled ? AppPalette.gold : AppPalette.textSecondary,
                  ),
                  title: const Text('对局音效（SFX）'),
                  subtitle: const Text('取球、捕捉、进化与回合 8-bit 提示音'),
                  value: enabled,
                  onChanged: (v) =>
                      unawaited(GameAudioManager.instance.setSfxEnabled(v)),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: TableFxPrefs.animationsEnabled,
                builder: (_, enabled, _) => SwitchListTile(
                  secondary: Icon(
                    enabled
                        ? Icons.auto_awesome_rounded
                        : Icons.motion_photos_off_rounded,
                    color: enabled ? AppPalette.gold : AppPalette.textSecondary,
                  ),
                  title: const Text('桌面动画特效'),
                  subtitle: const Text('飞牌、飞球、对手动作气泡与进化光环'),
                  value: enabled,
                  onChanged: (v) {
                    TableFxPrefs.setEnabled(v);
                    if (!v) {
                      _fxGen++;
                      _fxController.clearAll();
                    }
                  },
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
              child: Stack(
                children: [
                  Column(
                    children: [
                      // 1. Top opponents & voice/camera controls.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 5, 8, 3),
                        child: OpponentTopBar(
                          controller: c,
                          anchors: _anchors,
                          videoBuilder: widget.videoBuilder,
                          onTapPlayer: (idx) => showPlayerInspectorSheet(
                            context: context,
                            player: game.players[idx],
                            isSelf: idx == c.viewerIndex,
                            enlargedVideo:
                                widget.videoBuilder?.call(context, idx, true),
                          ),
                          onOpenMenu: _openGameMenu,
                        ),
                      ),

                      // 2. Compact turn status ticker.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
                        child: _TurnTickerStrip(
                          controller: c,
                          animateTransition: _allowRefillAnim &&
                              TableFxPrefs.animationsEnabled.value,
                        ),
                      ),

                      // 3. Space-reclaimed tabletop center:
                      //    Compact physical-ratio Rare/Legendary + 3x4 Normal Cards
                      //    plus live Personal Evolution Tracker Strip directly above the dock!
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: LayoutBuilder(
                            builder: (context, box) {
                              final availH = box.maxHeight;
                              final availW = box.maxWidth;
                              final hasEvoItems = evoProgress.isNotEmpty;
                              final specialH =
                                  (availH * 0.128).clamp(54.0, 68.0);
                              final trackerH = hasEvoItems
                                  ? (availH * 0.135).clamp(56.0, 72.0)
                                  : (availH >= 380 ? 24.0 : 0.0);
                              final gapTotal =
                                  trackerH > 0 ? 22.0 : 16.0;
                              final cardW =
                                  ((availW - 28.0 - 5.0 - 12.0) / 4.0)
                                      .clamp(56.0, 112.0);
                              final idealRowH =
                                  (cardW * 1.48).clamp(88.0, 144.0);
                              final maxRowH = math.max(
                                72.0,
                                (availH - specialH - trackerH - gapTotal) / 3.0,
                              );
                              final rowH = math.min(maxRowH, idealRowH);

                              return Column(
                                children: [
                                  // Balanced physical-ratio card tableau.
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceEvenly,
                                      children: [
                                        SizedBox(
                                          height: specialH,
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: KeyedSubtree(
                                                  key: _anchors.keyFor(
                                                      'slot_legendary_0'),
                                                  child: CardRefillReveal(
                                                    cardKeyId: game
                                                            .decks[PileKey
                                                                .legendary]!
                                                            .faceUp
                                                            .first
                                                            ?.id ??
                                                        '',
                                                    enabled: _allowRefillAnim &&
                                                        TableFxPrefs
                                                            .animationsEnabled
                                                            .value,
                                                    child: SpecialCardTile(
                                                      card: game
                                                          .decks[
                                                              PileKey.legendary]!
                                                          .faceUp
                                                          .first,
                                                      deckRemaining:
                                                          c.deckRemaining(
                                                              PileKey.legendary),
                                                      isLegendary: true,
                                                      affordable: viewer !=
                                                              null &&
                                                          game
                                                                  .decks[PileKey
                                                                      .legendary]!
                                                                  .faceUp
                                                                  .first !=
                                                              null &&
                                                          canAfford(
                                                            viewer,
                                                            game
                                                                .decks[PileKey
                                                                    .legendary]!
                                                                .faceUp
                                                                .first!,
                                                          ),
                                                      viewerBonuses:
                                                          viewer?.bonuses,
                                                      onTap: () {
                                                        final card = game
                                                            .decks[PileKey
                                                                .legendary]!
                                                            .faceUp
                                                            .first;
                                                        if (card != null) {
                                                          _openCardSheet(
                                                            card,
                                                            fromReserved: false,
                                                          );
                                                        }
                                                      },
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: KeyedSubtree(
                                                  key: _anchors
                                                      .keyFor('slot_rare_0'),
                                                  child: CardRefillReveal(
                                                    cardKeyId: game
                                                            .decks[PileKey.rare]!
                                                            .faceUp
                                                            .first
                                                            ?.id ??
                                                        '',
                                                    enabled: _allowRefillAnim &&
                                                        TableFxPrefs
                                                            .animationsEnabled
                                                            .value,
                                                    child: SpecialCardTile(
                                                      card: game
                                                          .decks[PileKey.rare]!
                                                          .faceUp
                                                          .first,
                                                      deckRemaining:
                                                          c.deckRemaining(
                                                              PileKey.rare),
                                                      isLegendary: false,
                                                      affordable: viewer !=
                                                              null &&
                                                          game
                                                                  .decks[PileKey
                                                                      .rare]!
                                                                  .faceUp
                                                                  .first !=
                                                              null &&
                                                          canAfford(
                                                            viewer,
                                                            game
                                                                .decks[PileKey
                                                                    .rare]!
                                                                .faceUp
                                                                .first!,
                                                          ),
                                                      viewerBonuses:
                                                          viewer?.bonuses,
                                                      onTap: () {
                                                        final card = game
                                                            .decks[
                                                                PileKey.rare]!
                                                            .faceUp
                                                            .first;
                                                        if (card != null) {
                                                          _openCardSheet(
                                                            card,
                                                            fromReserved: false,
                                                          );
                                                        }
                                                      },
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 5),
                                        for (final stage in const [3, 2, 1]) ...[
                                          SizedBox(
                                            height: rowH,
                                            child: _NormalTierRow(
                                              stage: stage,
                                              deck: game.decks[
                                                  PileKey.fromStage(stage)]!,
                                              deckRemaining: c.deckRemaining(
                                                  PileKey.fromStage(stage)),
                                              viewer: viewer,
                                              evoTargets: evoTargets,
                                              canReserveDeck: canReserve,
                                              anchors: _anchors,
                                              refillAnimEnabled:
                                                  _allowRefillAnim &&
                                                      TableFxPrefs
                                                          .animationsEnabled
                                                          .value,
                                              onTapDeck: () =>
                                                  _confirmBlindReserve(stage),
                                              onTapCard: (card) =>
                                                  _openCardSheet(
                                                card,
                                                fromReserved: false,
                                              ),
                                            ),
                                          ),
                                          if (stage != 1)
                                            const SizedBox(height: 4.5),
                                        ],
                                      ],
                                    ),
                                  ),
                                  // Reclaimed vertical slot: Personal Evolution Tracker Strip
                                  // (shows ONLY owned evolvable Pokémon + missing discounts).
                                  if (trackerH > 0 && viewer != null) ...[
                                    const SizedBox(height: 5),
                                    SizedBox(
                                      height: trackerH,
                                      child: EvolutionTrackerStrip(
                                        items: evoProgress,
                                        onTapItem: (item) {
                                          final target = item.availableTarget;
                                          if (target != null) {
                                            _openCardSheet(
                                              target,
                                              fromReserved:
                                                  !item.availableOnBoard,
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

                      // 4. Bottom thumb dock (tokens / discard / evolve + my status).
                      BottomTrainerDock(
                        controller: c,
                        anchors: _anchors,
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
                  ),

                  // Non-blocking 60fps tabletop animation overlay (cards, balls, evolutions, banners).
                  TableFxOverlay(
                    controller: _fxController,
                    anchors: _anchors,
                  ),

                  // Inline dismissible error banner if a move fails validation.
                  if (c.errorMessage != null)
                    Positioned(
                      top: 84,
                      left: 16,
                      right: 16,
                      child: Material(
                        color: Colors.redAccent.shade700,
                        borderRadius: BorderRadius.circular(12),
                        elevation: 6,
                        child: InkWell(
                          onTap: c.clearError,
                          borderRadius: BorderRadius.circular(12),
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
                    _VictoryOverlay(
                      game: game,
                      viewerIndex: c.viewerIndex,
                      showConfetti: _allowRefillAnim &&
                          TableFxPrefs.animationsEnabled.value,
                      onRematch: widget.onRematch,
                      onExit: widget.onExit,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TurnTickerStrip extends StatelessWidget {
  final GameSessionController controller;
  final bool animateTransition;

  const _TurnTickerStrip({
    required this.controller,
    required this.animateTransition,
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
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 10),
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
        radius: 6,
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
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: controller.isMyTurn
                  ? AppPalette.emerald
                  : AppPalette.gold,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '第${game.turnNumber}回合 · $turnLabel',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: controller.isMyTurn ? AppPalette.gold : Colors.white,
            ),
          ),
          if (isFinalRound) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.deepOrangeAccent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                '最终轮',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              controller.statusBanner ?? '',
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
            onTap: onTapDeck,
          ),
        ),
        const SizedBox(width: 5),
        for (var i = 0; i < deck.faceUp.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(
            child: KeyedSubtree(
              key: anchors.keyFor('slot_${stage}_$i'),
              child: deck.faceUp[i] == null
                  ? Container(
                      decoration: BoxDecoration(
                        color: AppPalette.surface.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white10),
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        '已空',
                        style: TextStyle(fontSize: 10, color: Colors.white24),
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
