// Separated tabletop resource controls in cohesive GBA/Retro styling:
// 1. PublicSupplyBank — placed in the upper public tabletop area (above the card grid on
//    phones/portrait tablets; directly beneath opponents on landscape tablets) so players
//    never confuse the public ball pool with their own personal balls.
// 2. BottomTrainerDock — anchored at the bottom strictly as the local trainer's personal
//    dashboard: score + hand-ball count (X/10) + Reserved/Team buttons, plus an explicitly
//    labeled 2-row resource table ("手球" with mini Pokéball icons vs. "折扣" with mini
//    card-striped discount badges) and contextual Discard / Free-Evolution strips.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../data/cards.dart';
import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../animations/table_fx_overlay.dart';
import '../theme.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

/// Shared public Pokéball supply bank placed in the upper tabletop zone so it is
/// physically and visually distinct from the player's own bottom ball tray.
class PublicSupplyBank extends StatelessWidget {
  final GameSessionController controller;
  final TableAnchorRegistry? anchors;
  final bool tabletConsoleMode;
  final bool showBallNames;

  const PublicSupplyBank({
    super.key,
    required this.controller,
    this.anchors,
    this.tabletConsoleMode = false,
    this.showBallNames = false,
  });

  void _haptic() {
    if (controller.hapticsEnabled) {
      HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final game = controller.game;
    final myTurn = controller.isMyTurn;
    final canPickBalls =
        myTurn && !game.awaitingDiscard && !game.awaitingEvolve;
    final pool = game.tokenPool;
    final draft = controller.draftTakeColors;
    final takeTwo = controller.draftTakeTwo;
    final hasSelection = draft.isNotEmpty;

    return LayoutBuilder(
      builder: (context, box) {
        final availW = box.maxWidth.isFinite ? box.maxWidth : 380.0;
        final roomyTablet = tabletConsoleMode && availW >= 360.0;
        final showNames = roomyTablet && showBallNames;
        // Phone compact mode includes a sleek 30dp vertical "球池" tag on the left.
        final sideTagW = tabletConsoleMode ? 0.0 : 34.0;
        final ballSz = tabletConsoleMode
            ? math.min(48.0, ((availW - 44.0) / 6.0).clamp(32.0, 48.0))
            : math.min(44.0, ((availW - sideTagW - 32.0) / 6.0).clamp(32.0, 44.0));

        final ballsRow = Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final c in colorOrder)
              KeyedSubtree(
                key: anchors?.keyFor('bank_${c.key}'),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PokeBallOrb(
                      key: Key('supply_${c.key}'),
                      token: PayableToken.fromBallColor(c),
                      size: ballSz,
                      count: pool.ofColor(c),
                      selected: draft.contains(c),
                      selectedBadge:
                          draft.contains(c) ? (takeTwo ? 2 : 1) : null,
                      enabled: canPickBalls,
                      onTap: () {
                        _haptic();
                        unawaited(
                          GameAudioManager.instance.playSfx(SfxCue.ballPick),
                        );
                        controller.toggleSupplyBall(c);
                      },
                    ),
                    if (showNames) ...[
                      const SizedBox(height: 3),
                      Text(
                        visualOfColor(c).ballTypeZh,
                        style: const TextStyle(
                          fontSize: 9.5,
                          color: AppPalette.textSecondary,
                          height: 1.0,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            KeyedSubtree(
              key: anchors?.keyFor('bank_master'),
              child: Tooltip(
                message: '大师球仅可通过预订普通卡获得',
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PokeBallOrb(
                      key: const Key('supply_master'),
                      token: PayableToken.master,
                      size: ballSz,
                      count: pool.master,
                      enabled: true,
                    ),
                    if (showNames) ...[
                      const SizedBox(height: 3),
                      const Text(
                        '大师球',
                        style: TextStyle(
                          fontSize: 9.5,
                          color: AppPalette.legendaryAccent,
                          height: 1.0,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );

        final draftBar = hasSelection
            ? Container(
                margin: const EdgeInsets.only(top: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: retroPanelDecoration(
                  color: AppPalette.surface,
                  borderColor: AppPalette.gold,
                  borderWidth: 1.5,
                  radius: 7,
                  hardShadowOffset: 1.5,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        takeTwo
                            ? '已选：2 颗${visualOfColor(draft.first).nameZh}'
                            : '已选 ${draft.length} 种：${draft.map((c) => visualOfColor(c).shortZh).join(" + ")}'
                                '${draft.length == 1 && pool.ofColor(draft.first) >= takeTwoMinPile ? "（再点取2同色）" : ""}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: AppPalette.gold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () {
                        _haptic();
                        controller.clearDraftTake();
                      },
                      child: const Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Text(
                          '清空',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppPalette.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      key: const Key('confirm_take_btn'),
                      onPressed: () {
                        _haptic();
                        controller.confirmDraftTake();
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: AppPalette.gold,
                        foregroundColor: AppPalette.inkDark,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        '确认取球',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : null;

        return KeyedSubtree(
          key: anchors?.keyFor('bank_tray'),
          child: Container(
            key: const Key('public_supply_bank'),
            padding: EdgeInsets.symmetric(
              horizontal: tabletConsoleMode ? 9 : 7,
              vertical: tabletConsoleMode ? (roomyTablet ? 7 : 5) : 5,
            ),
            decoration: retroPanelDecoration(
              color: const Color(0xEB0E221D),
              borderColor: hasSelection
                  ? AppPalette.gold
                  : canPickBalls
                      ? AppPalette.emerald.withValues(alpha: 0.72)
                      : AppPalette.borderSubtle,
              borderWidth: hasSelection ? 1.8 : (canPickBalls ? 1.3 : 1.1),
              radius: tabletConsoleMode ? 9 : 8,
              glowColor: hasSelection ? AppPalette.gold : null,
              hardShadowOffset: tabletConsoleMode ? 2.0 : 1.8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tabletConsoleMode) ...[
                  Row(
                    children: [
                      Icon(
                        Icons.catching_pokemon,
                        size: 14,
                        color: canPickBalls
                            ? AppPalette.emerald
                            : AppPalette.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        '公共球池',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          canPickBalls ? '点球拿取（3异色 / 2同色余4+）' : '等待对手行动',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: canPickBalls
                                ? AppPalette.emerald
                                : AppPalette.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: roomyTablet ? 7 : 5),
                  ballsRow,
                ] else
                  Row(
                    children: [
                      // Sleek vertical "公共球池" badge cleanly distinguishing bank from personal dock.
                      Container(
                        width: 28,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        decoration: BoxDecoration(
                          color: canPickBalls
                              ? AppPalette.emerald.withValues(alpha: 0.18)
                              : AppPalette.surface,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: canPickBalls
                                ? AppPalette.emerald.withValues(alpha: 0.8)
                                : AppPalette.borderSubtle,
                            width: 0.9,
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '球池',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w900,
                                color: canPickBalls
                                    ? AppPalette.emerald
                                    : AppPalette.textSecondary,
                                height: 1.05,
                              ),
                            ),
                            const SizedBox(height: 1.5),
                            Text(
                              canPickBalls ? '点取' : '公共',
                              style: const TextStyle(
                                fontSize: 8,
                                color: AppPalette.textSecondary,
                                height: 1.05,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 5),
                      Expanded(child: ballsRow),
                    ],
                  ),
                ?draftBar,
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Bottom personal trainer dashboard — displays ONLY the local player's own status:
/// score, hand-ball limit (X/10), Reserved/Team drawer buttons, explicitly labeled
/// "手球" (held ball tokens) vs. "折扣" (permanent card discounts) rows, and
/// contextual Discard / Free-Evolution action bars.
class BottomTrainerDock extends StatelessWidget {
  final GameSessionController controller;
  final VoidCallback onOpenReserved;
  final VoidCallback onOpenTeam;
  final Widget? localVideoPreview;
  final TableAnchorRegistry? anchors;
  final bool tabletConsoleMode;
  final bool inlineReservedVisible;

  const BottomTrainerDock({
    super.key,
    required this.controller,
    required this.onOpenReserved,
    required this.onOpenTeam,
    this.localVideoPreview,
    this.anchors,
    this.tabletConsoleMode = false,
    this.inlineReservedVisible = false,
  });

  void _haptic() {
    if (controller.hapticsEnabled) {
      HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final game = controller.game;
    final viewer = controller.viewerIndex != null
        ? game.players[controller.viewerIndex!]
        : null;
    final myTurn = controller.isMyTurn;

    return LayoutBuilder(
      builder: (context, dockBox) {
        final dockW = dockBox.maxWidth.isFinite ? dockBox.maxWidth : 400.0;
        final roomyTablet = tabletConsoleMode && dockW >= 360.0;

        Widget? phaseStrip;
        if (myTurn && game.awaitingDiscard && viewer != null) {
          phaseStrip = _DiscardStrip(
            player: viewer,
            draft: controller.draftDiscard,
            ballSize: roomyTablet ? 42.0 : 35.0,
            onAdjust: (t, d) {
              _haptic();
              controller.adjustDiscard(t, d);
            },
            onConfirm: () {
              _haptic();
              controller.confirmDiscard();
            },
          );
        } else if (myTurn && game.awaitingEvolve && viewer != null) {
          final evos = legalEvolutions(game, viewer);
          phaseStrip = _EvolutionStrip(
            evolutions: evos,
            onEvolve: (e) {
              if (controller.hapticsEnabled) HapticFeedback.mediumImpact();
              controller.dispatchAction(e);
            },
            onSkip: () {
              _haptic();
              controller.dispatchAction(const EndTurnAction());
            },
          );
        }

        return Container(
          key: const Key('personal_trainer_dock'),
          padding: EdgeInsets.fromLTRB(
            roomyTablet ? 10 : 8,
            roomyTablet ? 8 : 6,
            roomyTablet ? 10 : 8,
            roomyTablet ? 9 : 7,
          ),
          decoration: tabletConsoleMode
              ? retroPanelDecoration(
                  color: const Color(0xF5142822),
                  borderColor:
                      myTurn ? AppPalette.gold : AppPalette.borderSubtle,
                  borderWidth: myTurn ? 2.0 : 1.4,
                  radius: 10,
                  glowColor: myTurn ? AppPalette.gold : null,
                  hardShadowOffset: 2.5,
                )
              : BoxDecoration(
                  color: const Color(0xF5142822),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(11)),
                  border: Border(
                    top: BorderSide(
                      color: myTurn ? AppPalette.gold : AppPalette.borderSubtle,
                      width: myTurn ? 2.0 : 1.4,
                    ),
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0xAA050C09),
                      offset: Offset(0, -2.5),
                      blurRadius: 0,
                    ),
                  ],
                ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (phaseStrip != null) ...[
                phaseStrip,
                SizedBox(height: roomyTablet ? 8 : 6),
              ],
              if (viewer != null)
                KeyedSubtree(
                  key: anchors?.keyFor('player_${controller.viewerIndex}'),
                  child: _MyTrainerDashboard(
                    player: viewer,
                    isMyTurn: myTurn,
                    largeLayout: roomyTablet,
                    hideReservedPill: inlineReservedVisible,
                    anchors: anchors,
                    localVideoPreview:
                        controller.localCameraOn ? localVideoPreview : null,
                    onOpenReserved: onOpenReserved,
                    onOpenTeam: onOpenTeam,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _DiscardStrip extends StatelessWidget {
  final PlayerState player;
  final TokenPool draft;
  final double ballSize;
  final void Function(PayableToken, int) onAdjust;
  final VoidCallback onConfirm;

  const _DiscardStrip({
    required this.player,
    required this.draft,
    this.ballSize = 36.0,
    required this.onAdjust,
    required this.onConfirm,
  });

  @override
  Widget build(BuildContext context) {
    final excess = player.tokens.total - handLimit;
    final remaining = excess - draft.total;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: retroPanelDecoration(
        color: const Color(0xFF33260F),
        borderColor: AppPalette.gold,
        borderWidth: 1.6,
        radius: 7,
        hardShadowOffset: 1.5,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.warning_amber_rounded,
                  size: 16, color: AppPalette.gold),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  remaining > 0
                      ? '手球超限（${player.tokens.total}/10），请点击弃回 $remaining 颗'
                      : '已选好 $excess 颗，点击确认弃回',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.gold,
                  ),
                ),
              ),
              FilledButton(
                key: const Key('confirm_discard_btn'),
                onPressed: remaining == 0 ? onConfirm : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppPalette.gold,
                  foregroundColor: AppPalette.inkDark,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '确认弃回',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final t in payableOrder)
                if (player.tokens[t] > 0)
                  GestureDetector(
                    key: Key('discard_${t.key}'),
                    onTap: () {
                      if (remaining > 0 && draft[t] < player.tokens[t]) {
                        onAdjust(t, 1);
                      } else if (draft[t] > 0) {
                        onAdjust(t, -1);
                      }
                    },
                    onLongPress: draft[t] > 0 ? () => onAdjust(t, -1) : null,
                    child: PokeBallOrb(
                      token: t,
                      size: ballSize,
                      count: player.tokens[t] - draft[t],
                      selected: draft[t] > 0,
                      selectedBadge: draft[t] > 0 ? draft[t] : null,
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EvolutionStrip extends StatelessWidget {
  final List<EvolveAction> evolutions;
  final void Function(EvolveAction) onEvolve;
  final VoidCallback onSkip;

  const _EvolutionStrip({
    required this.evolutions,
    required this.onEvolve,
    required this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: retroPanelDecoration(
        color: const Color(0xFF0E3440),
        borderColor: AppPalette.cyanEvo,
        borderWidth: 1.8,
        radius: 7,
        glowColor: AppPalette.cyanEvo,
        hardShadowOffset: 1.5,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome,
                  size: 16, color: AppPalette.cyanEvo),
              const SizedBox(width: 5),
              const Expanded(
                child: Text(
                  '免费进化就绪！（回合末，不花宝可梦球）',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    color: AppPalette.cyanEvo,
                  ),
                ),
              ),
              TextButton(
                key: const Key('skip_evolve_btn'),
                onPressed: onSkip,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '跳过',
                  style: TextStyle(fontSize: 11.5, color: Colors.white70),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: evolutions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, idx) {
                final evo = evolutions[idx];
                final fromCard = cardById[evo.fromCardId]!;
                final toCard = cardById[evo.toCardId]!;
                return GestureDetector(
                  key: Key('evolve_btn_$idx'),
                  onTap: () => onEvolve(evo),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.cyanEvo.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: AppPalette.cyanEvo,
                        width: 1.2,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PokemonSprite(
                          dexId: fromCard.dexId,
                          nameZh: fromCard.nameZh,
                          accentColor: fromCard.bonus,
                          size: 28,
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 4),
                          child: Icon(
                            Icons.arrow_forward_rounded,
                            size: 14,
                            color: AppPalette.gold,
                          ),
                        ),
                        PokemonSprite(
                          dexId: toCard.dexId,
                          nameZh: toCard.nameZh,
                          accentColor: toCard.bonus,
                          size: 30,
                        ),
                        const SizedBox(width: 6),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${toCard.nameZh} (+${toCard.points}分)',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                height: 1.1,
                              ),
                            ),
                            Text(
                              '${fromCard.nameZh} → 免费进化',
                              style: const TextStyle(
                                fontSize: 9,
                                color: AppPalette.cyanEvo,
                                height: 1.1,
                              ),
                            ),
                          ],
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
    );
  }
}

/// Crystal-clear personal trainer dashboard with:
/// - Top header: Score (`9/18分`), Hand-Ball Limit (`手球 8/10`), and Reserved/Team pills
/// - Explicitly labeled 2-row resource grid:
///     Row 1 (`手球`): Authentic mini Pokéball icons + held counts (FX landing anchors!)
///     Row 2 (`折扣`): Card-striped permanent discount chips (`+1`, `0`, `百搭`)
class _MyTrainerDashboard extends StatelessWidget {
  final PlayerState player;
  final bool isMyTurn;
  final bool largeLayout;
  final bool hideReservedPill;
  final TableAnchorRegistry? anchors;
  final Widget? localVideoPreview;
  final VoidCallback onOpenReserved;
  final VoidCallback onOpenTeam;

  const _MyTrainerDashboard({
    required this.player,
    required this.isMyTurn,
    this.largeLayout = false,
    this.hideReservedPill = false,
    this.anchors,
    required this.localVideoPreview,
    required this.onOpenReserved,
    required this.onOpenTeam,
  });

  @override
  Widget build(BuildContext context) {
    final totalTokens = player.tokens.total;
    final nearLimit = totalTokens >= handLimit - 2;
    final overLimit = totalTokens > handLimit;
    final row1H = largeLayout ? 28.0 : 24.0;
    final row2H = largeLayout ? 22.0 : 19.0;
    final labelW = largeLayout ? 36.0 : 30.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Compact Trainer Header: Score + Hand-Ball Cap + Quick Drawer Pills.
        Row(
          children: [
            if (localVideoPreview != null) ...[
              ClipOval(
                child: SizedBox(
                  width: largeLayout ? 30 : 24,
                  height: largeLayout ? 30 : 24,
                  child: localVideoPreview!,
                ),
              ),
              const SizedBox(width: 6),
            ],
            // Score badge.
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: largeLayout ? 9 : 7,
                vertical: largeLayout ? 3.5 : 2.5,
              ),
              decoration: BoxDecoration(
                color: AppPalette.gold.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: AppPalette.gold.withValues(alpha: 0.85),
                  width: 1.2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '${player.points}',
                    style: TextStyle(
                      fontSize: largeLayout ? 16 : 14,
                      fontWeight: FontWeight.w900,
                      color: AppPalette.gold,
                      height: 1.0,
                    ),
                  ),
                  Text(
                    '/$winThreshold分',
                    style: TextStyle(
                      fontSize: largeLayout ? 10.5 : 9.5,
                      fontWeight: FontWeight.w700,
                      color: AppPalette.textSecondary,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            // Hand-ball total / 10-ball cap badge.
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: largeLayout ? 8 : 6,
                vertical: largeLayout ? 3.5 : 2.5,
              ),
              decoration: BoxDecoration(
                color: overLimit
                    ? Colors.deepOrangeAccent.withValues(alpha: 0.24)
                    : nearLimit
                        ? AppPalette.gold.withValues(alpha: 0.14)
                        : AppPalette.surface,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: overLimit
                      ? Colors.deepOrangeAccent
                      : nearLimit
                          ? AppPalette.gold.withValues(alpha: 0.7)
                          : AppPalette.borderSubtle,
                  width: 1.0,
                ),
              ),
              child: Text(
                '手球 $totalTokens/$handLimit',
                style: TextStyle(
                  fontSize: largeLayout ? 11 : 10,
                  fontWeight: FontWeight.w800,
                  color: overLimit
                      ? Colors.orangeAccent
                      : nearLimit
                          ? AppPalette.gold
                          : AppPalette.textPrimary,
                  height: 1.05,
                ),
              ),
            ),
            const Spacer(),
            if (!hideReservedPill) ...[
              KeyedSubtree(
                key: anchors?.keyFor('my_reserved_tray'),
                child: _HeaderActionPill(
                  key: const Key('open_reserved_btn'),
                  label: '预订 ${player.reserved.length}/$maxReserved',
                  highlight: player.reserved.any((c) => canAfford(player, c)),
                  large: largeLayout,
                  onTap: onOpenReserved,
                ),
              ),
              const SizedBox(width: 5),
            ],
            _HeaderActionPill(
              key: const Key('open_team_btn'),
              label: '队伍 ${player.purchased.length}',
              highlight: false,
              large: largeLayout,
              onTap: onOpenTeam,
            ),
          ],
        ),
        SizedBox(height: largeLayout ? 7 : 5),

        // 2. Explicitly Labeled 2-Row Personal Resource Table ("手球" vs "折扣").
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Explicit row legend column so players immediately tell balls vs. card discounts!
            SizedBox(
              width: labelW,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    height: row1H,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppPalette.surface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: AppPalette.borderSubtle,
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      '手球',
                      style: TextStyle(
                        fontSize: largeLayout ? 10.5 : 9,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.cardFace,
                        height: 1.0,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3.5),
                  Container(
                    height: row2H,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppPalette.emerald.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4.5),
                      border: Border.all(
                        color: AppPalette.emerald.withValues(alpha: 0.45),
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      '折扣',
                      style: TextStyle(
                        fontSize: largeLayout ? 10.5 : 9,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.emerald,
                        height: 1.0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 5),
            // 6 aligned color columns (Red / Blue / Black / Pink / Yellow / Master).
            Expanded(
              child: Row(
                children: [
                  for (var i = 0; i < colorOrder.length; i++) ...[
                    if (i > 0) SizedBox(width: largeLayout ? 5 : 3.5),
                    Expanded(
                      child: _PersonalColorColumn(
                        token: PayableToken.fromBallColor(colorOrder[i]),
                        tokens: player.tokens.ofColor(colorOrder[i]),
                        bonus: player.bonuses[colorOrder[i]],
                        row1Height: row1H,
                        row2Height: row2H,
                        large: largeLayout,
                        orbAnchorKey:
                            anchors?.keyFor('my_token_${colorOrder[i].key}'),
                      ),
                    ),
                  ],
                  SizedBox(width: largeLayout ? 5 : 3.5),
                  Expanded(
                    child: _PersonalColorColumn(
                      token: PayableToken.master,
                      tokens: player.tokens.master,
                      bonus: null,
                      row1Height: row1H,
                      row2Height: row2H,
                      large: largeLayout,
                      orbAnchorKey: anchors?.keyFor('my_token_master'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PersonalColorColumn extends StatelessWidget {
  final PayableToken token;
  final int tokens;
  final int? bonus;
  final double row1Height;
  final double row2Height;
  final bool large;
  final Key? orbAnchorKey;

  const _PersonalColorColumn({
    required this.token,
    required this.tokens,
    required this.bonus,
    required this.row1Height,
    required this.row2Height,
    this.large = false,
    this.orbAnchorKey,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final hasTokens = tokens > 0;
    final hasBonus = bonus != null && bonus! > 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1 ("手球"): Authentic mini Pokéball icon + bold token count (keyed for FX landing!).
        Container(
          key: orbAnchorKey,
          height: row1Height,
          padding: EdgeInsets.symmetric(horizontal: large ? 5 : 3),
          decoration: BoxDecoration(
            color: hasTokens
                ? Color.alphaBlend(
                    vis.primary.withValues(alpha: 0.28),
                    AppPalette.surface,
                  )
                : Colors.white.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: hasTokens
                  ? vis.light.withValues(alpha: 0.92)
                  : Colors.white12,
              width: hasTokens ? 1.3 : 0.8,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Opacity(
                  opacity: hasTokens ? 1.0 : 0.42,
                  child: MiniBallIcon(
                    token: token,
                    size: large ? 17.5 : 14.0,
                    withHalo: hasTokens,
                  ),
                ),
                SizedBox(width: large ? 4 : 2.5),
                Text(
                  '$tokens',
                  style: TextStyle(
                    fontSize: large ? 14 : 12,
                    fontWeight: FontWeight.w900,
                    color: hasTokens ? AppPalette.cardFace : Colors.white38,
                    height: 1.0,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 3.5),
        // Row 2 ("折扣"): Mini card-topped rectangular chip mirroring physical bonus cards!
        Container(
          height: row2Height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: hasBonus
                ? Color.alphaBlend(
                    vis.dark.withValues(alpha: 0.85),
                    AppPalette.bgDeep,
                  )
                : Colors.white.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(4.5),
            border: Border.all(
              color: hasBonus
                  ? vis.light.withValues(alpha: 0.85)
                  : Colors.white12,
              width: hasBonus ? 1.1 : 0.8,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Miniature card color header stripe when permanent discount > 0.
              if (bonus != null)
                Container(
                  height: 3.0,
                  color: hasBonus
                      ? vis.primary
                      : vis.primary.withValues(alpha: 0.22),
                ),
              Expanded(
                child: Center(
                  child: Text(
                    bonus == null ? '百搭' : (hasBonus ? '+$bonus' : '0'),
                    style: TextStyle(
                      fontSize: bonus == null
                          ? (large ? 9.5 : 8.5)
                          : (large ? 11 : 9.5),
                      fontWeight: FontWeight.w900,
                      color: hasBonus
                          ? AppPalette.cardFace
                          : bonus == null
                              ? AppPalette.legendaryAccent
                                  .withValues(alpha: 0.72)
                              : Colors.white30,
                      height: 1.0,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HeaderActionPill extends StatelessWidget {
  final String label;
  final bool highlight;
  final bool large;
  final VoidCallback onTap;

  const _HeaderActionPill({
    super.key,
    required this.label,
    required this.highlight,
    this.large = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: large ? 10 : 8,
          vertical: large ? 4 : 3,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: highlight
              ? AppPalette.emerald.withValues(alpha: 0.24)
              : AppPalette.surfaceElevated,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: highlight ? AppPalette.emerald : AppPalette.borderSubtle,
            width: highlight ? 1.4 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: large ? 11.5 : 10.5,
            fontWeight: FontWeight.w800,
            color: highlight ? AppPalette.emerald : AppPalette.textPrimary,
            height: 1.05,
          ),
        ),
      ),
    );
  }
}
