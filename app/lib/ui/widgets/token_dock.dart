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
import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../animations/table_fx_overlay.dart';
import '../theme.dart';
import 'card_helpers.dart';
import 'pixel_frame.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

/// Shared public Pokéball supply bank placed in the upper tabletop zone so it is
/// physically and visually distinct from the player's own bottom ball tray.
class PublicSupplyBank extends StatelessWidget {
  final GameSessionController controller;
  final TableAnchorRegistry? anchors;
  final bool tabletConsoleMode;

  const PublicSupplyBank({
    super.key,
    required this.controller,
    this.anchors,
    this.tabletConsoleMode = false,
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
        // Phone compact mode includes a sleek 30dp vertical "球池" tag on the left.
        final sideTagW = tabletConsoleMode ? 0.0 : 34.0;
        final ballSz = tabletConsoleMode
            ? (roomyTablet
                ? math.min(54.0, ((availW - 36.0) / 6.0).clamp(36.0, 54.0))
                : math.min(46.0, ((availW - 36.0) / 6.0).clamp(32.0, 46.0)))
            : math.min(36.0, ((availW - sideTagW - 24.0) / 6.0).clamp(30.0, 36.0));

        final bankStatusText = canPickBalls
            ? '点球拿取（3异色 / 2同色余4+）'
            : myTurn && game.awaitingDiscard
                ? '请先在下方弃回多余手球'
                : myTurn && game.awaitingEvolve
                    ? '回合末进化阶段（本回合取球已结束）'
                    : '等待对手行动';
        final bankStatusColor = canPickBalls
            ? AppPalette.emerald
            : myTurn && game.awaitingDiscard
                ? Colors.orangeAccent
                : myTurn && game.awaitingEvolve
                    ? AppPalette.cyanEvo
                    : AppPalette.textSecondary;
        final sideSubText = canPickBalls
            ? '点取'
            : myTurn && game.awaitingDiscard
                ? '弃球'
                : myTurn && game.awaitingEvolve
                    ? '进化'
                    : '等待';

        final ballsRow = Row(
          children: [
            for (final c in colorOrder)
              Expanded(
                child: KeyedSubtree(
                  key: anchors?.keyFor('bank_${c.key}'),
                  child: Semantics(
                    label: '${visualOfColor(c).nameZh}，剩余 ${pool.ofColor(c)} 颗',
                    button: true,
                    enabled: canPickBalls,
                    child: GestureDetector(
                      key: Key('supply_${c.key}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: canPickBalls
                          ? () {
                              _haptic();
                              unawaited(
                                GameAudioManager.instance.playSfx(SfxCue.ballPick),
                              );
                              controller.toggleSupplyBall(c);
                            }
                          : null,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: tabletConsoleMode ? 58.0 : 46.0,
                        ),
                        child: Center(
                          child: PokeBallOrb(
                            token: PayableToken.fromBallColor(c),
                            size: ballSz,
                            count: pool.ofColor(c),
                            selected: draft.contains(c),
                            selectedBadge:
                                draft.contains(c) ? (takeTwo ? 2 : 1) : null,
                            enabled: canPickBalls,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: KeyedSubtree(
                key: anchors?.keyFor('bank_master'),
                child: Tooltip(
                  message: '大师球仅可通过预订普通卡获得',
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: tabletConsoleMode ? 58.0 : 46.0,
                    ),
                    child: Center(
                      child: Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: [
                          PokeBallOrb(
                            key: const Key('supply_master'),
                            token: PayableToken.master,
                            size: ballSz,
                            count: pool.master,
                            enabled: canPickBalls,
                          ),
                          Positioned(
                            top: -6,
                            right: -7,
                            child: PixelBevelBox(
                              fill: const Color(0xFF33195C),
                              borderColor: const Color(0xFFD9BEFF),
                              borderWidth: 1.0,
                              notch: 1.2,
                              shadowY: 1.2,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3.8,
                                vertical: 1.0,
                              ),
                              child: Text(
                                '订',
                                style: TextStyle(
                                  fontSize: roomyTablet ? 9.0 : 7.8,
                                  fontWeight: FontWeight.w900,
                                  color: const Color(0xFFF3EAFF),
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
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
          child: PixelBevelBox(
            key: const Key('public_supply_bank'),
            fill: const Color(0xFF0E221C),
            fillBottom: const Color(0xFF0A1A15),
            // Three-tier border discipline: quiet structural border normally,
            // bright gold ONLY while balls are actively selected!
            borderColor: hasSelection
                ? AppPalette.gold
                : AppPalette.borderMuted,
            borderWidth: hasSelection ? 1.8 : 1.3,
            notch: tabletConsoleMode ? 3.0 : 2.5,
            shadowY: tabletConsoleMode ? 2.2 : 1.8,
            outerGlow: hasSelection ? AppPalette.gold : null,
            padding: EdgeInsets.fromLTRB(
              tabletConsoleMode ? 10 : 7,
              tabletConsoleMode ? (roomyTablet ? 9 : 7) : 8,
              tabletConsoleMode ? 10 : 7,
              tabletConsoleMode ? (roomyTablet ? 10 : 8) : 7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tabletConsoleMode) ...[
                  Row(
                    children: [
                      Icon(
                        Icons.catching_pokemon,
                        size: 13.5,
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
                          shadows: [AppPalette.pixelTextShadow],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          bankStatusText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: bankStatusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: roomyTablet ? 10 : 7),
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
                                : bankStatusColor.withValues(alpha: 0.65),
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
                              sideSubText,
                              style: TextStyle(
                                fontSize: 8,
                                fontWeight: FontWeight.w800,
                                color: bankStatusColor,
                                height: 1.05,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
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

        final inDiscardMode = myTurn && game.awaitingDiscard && viewer != null;
        final inEvolveMode = myTurn && game.awaitingEvolve && viewer != null;
        Widget? phaseStrip;
        if (inDiscardMode) {
          phaseStrip = _DiscardBanner(
            player: viewer,
            draft: controller.draftDiscard,
            onConfirm: () {
              _haptic();
              controller.confirmDiscard();
            },
          );
        } else if (inEvolveMode) {
          final evos = buildEvolutionOptionDisplays(game, viewer);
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

        // Three-tier border discipline: calm moss-bronze container border normally;
        // tactical highlight strictly for Evolve/Discard phases (subtle gold trim on own turn).
        final dockBorderColor = inEvolveMode
            ? AppPalette.cyanEvo
            : inDiscardMode
                ? Colors.orangeAccent
                : myTurn
                    ? const Color(0xFFC8A543)
                    : AppPalette.borderMuted;

        final dockChild = Column(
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
                  discardMode: inDiscardMode,
                  evolveMode: inEvolveMode,
                  draftDiscard: controller.draftDiscard,
                  onAdjustDiscard: (t, delta) {
                    _haptic();
                    controller.adjustDiscard(t, delta);
                  },
                  anchors: anchors,
                  localVideoPreview:
                      controller.localCameraOn ? localVideoPreview : null,
                  onOpenReserved: onOpenReserved,
                  onOpenTeam: onOpenTeam,
                ),
              ),
          ],
        );

        if (tabletConsoleMode) {
          return PixelBevelBox(
            key: const Key('personal_trainer_dock'),
            fill: const Color(0xFF10241E),
            fillBottom: const Color(0xFF0A1814),
            borderColor: dockBorderColor,
            borderWidth: (inEvolveMode || inDiscardMode) ? 1.9 : 1.5,
            notch: 3.5,
            shadowY: 2.5,
            outerGlow: (inEvolveMode || inDiscardMode) ? dockBorderColor : null,
            padding: EdgeInsets.fromLTRB(
              roomyTablet ? 10 : 8,
              roomyTablet ? 8 : 6,
              roomyTablet ? 10 : 8,
              roomyTablet ? 9 : 7,
            ),
            child: dockChild,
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
          decoration: BoxDecoration(
            color: const Color(0xF510241E),
            border: Border(
              top: BorderSide(
                color: dockBorderColor,
                width: (inEvolveMode || inDiscardMode) ? 2.0 : 1.6,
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
          child: dockChild,
        );
      },
    );
  }
}

/// Compact single-line Discard prompt bar. Actual ball tapping happens
/// directly on the Hero bottom "手球" row below — ZERO duplicate ball row!
class _DiscardBanner extends StatelessWidget {
  final PlayerState player;
  final TokenPool draft;
  final VoidCallback onConfirm;

  const _DiscardBanner({
    required this.player,
    required this.draft,
    required this.onConfirm,
  });

  @override
  Widget build(BuildContext context) {
    final excess = player.tokens.total - handLimit;
    final remaining = excess - draft.total;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: retroPanelDecoration(
        color: const Color(0xFF3A280E),
        borderColor: Colors.orangeAccent,
        borderWidth: 1.6,
        radius: 8,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 17,
            color: Colors.orangeAccent,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              remaining > 0
                  ? '手球超限（${player.tokens.total}/10）· 请点下方手球弃回 $remaining 颗'
                  : '已选好弃回 $excess 颗，请确认',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                color: Color(0xFFFFDE8A),
                height: 1.15,
              ),
            ),
          ),
          const SizedBox(width: 6),
          FilledButton(
            key: const Key('confirm_discard_btn'),
            onPressed: remaining == 0 ? onConfirm : null,
            style: FilledButton.styleFrom(
              backgroundColor: AppPalette.gold,
              foregroundColor: AppPalette.inkDark,
              disabledBackgroundColor: Colors.white12,
              disabledForegroundColor: Colors.white38,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '确认弃回',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }
}

class _EvolutionStrip extends StatelessWidget {
  final List<EvolutionOptionDisplay> evolutions;
  final void Function(EvolveAction) onEvolve;
  final VoidCallback onSkip;

  const _EvolutionStrip({
    required this.evolutions,
    required this.onEvolve,
    required this.onSkip,
  });

  Widget _buildSubtitle(EvolutionOptionDisplay opt, {required bool fullWidth}) {
    final fromCard = opt.fromCard;
    final toCard = opt.toCard;
    if (opt.duplicateTag == null) {
      return Text(
        '${fromCard.nameZh} → ${opt.locationLabel}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fullWidth ? 9.5 : 9.0,
          fontWeight: FontWeight.w700,
          color: AppPalette.cyanEvo,
          height: 1.1,
        ),
      );
    }

    // Duplicate same-species target: show exact board/reserved location + card cost
    // pips (the unique differentiator between two identical-name Lv2 cards).
    final costs = sortedCardCosts(toCard);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${opt.locationLabel} ·',
          style: const TextStyle(
            fontSize: 9.0,
            fontWeight: FontWeight.w800,
            color: AppPalette.cyanEvo,
            height: 1.1,
          ),
        ),
        const SizedBox(width: 3),
        for (var i = 0; i < costs.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          MiniBallIcon(token: costs[i].$1, size: 10.0),
          const SizedBox(width: 1.5),
          Text(
            '${costs[i].$2}',
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w900,
              color: AppPalette.cardFace,
              height: 1.05,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildEvoButton(
    EvolutionOptionDisplay opt,
    int idx, {
    required bool fullWidth,
  }) {
    final fromCard = opt.fromCard;
    final toCard = opt.toCard;
    final netGain = opt.netVpGain;
    final gainTag = netGain > 0 ? ' (净+$netGain分)' : '';
    final dupTag = opt.duplicateTag;
    final ctaText = dupTag != null ? '选$dupTag' : '进化';

    final titleRow = Row(
      mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (dupTag != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
            decoration: BoxDecoration(
              color: AppPalette.gold,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AppPalette.inkDark, width: 0.9),
            ),
            child: Text(
              dupTag,
              style: const TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w900,
                color: AppPalette.inkDark,
                height: 1.0,
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
        if (fullWidth)
          Expanded(
            child: Text(
              '${toCard.nameZh}$gainTag',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.1,
              ),
            ),
          )
        else
          Text(
            '${toCard.nameZh}$gainTag',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              height: 1.1,
            ),
          ),
      ],
    );

    final infoColumn = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        titleRow,
        const SizedBox(height: 2.5),
        _buildSubtitle(opt, fullWidth: fullWidth),
      ],
    );

    return GestureDetector(
      key: Key('evolve_btn_$idx'),
      behavior: HitTestBehavior.opaque,
      onTap: () => onEvolve(opt.action),
      child: Container(
        height: 50,
        padding: EdgeInsets.symmetric(
          horizontal: fullWidth ? 10 : 8,
          vertical: 4,
        ),
        decoration: BoxDecoration(
          color: AppPalette.cyanEvo.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: AppPalette.cyanEvo,
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
          children: [
            PokemonSprite(
              dexId: fromCard.dexId,
              nameZh: fromCard.nameZh,
              accentColor: fromCard.bonus,
              size: fullWidth ? 30 : 25,
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: fullWidth ? 4 : 2.5),
              child: Icon(
                Icons.arrow_forward_rounded,
                size: fullWidth ? 15 : 13,
                color: AppPalette.gold,
              ),
            ),
            PokemonSprite(
              dexId: toCard.dexId,
              nameZh: toCard.nameZh,
              accentColor: toCard.bonus,
              size: fullWidth ? 32 : 27,
            ),
            SizedBox(width: fullWidth ? 7 : 5.5),
            if (fullWidth) Expanded(child: infoColumn) else infoColumn,
            SizedBox(width: fullWidth ? 8 : 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: dupTag != null ? AppPalette.gold : AppPalette.cyanEvo,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    ctaText,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: AppPalette.inkDark,
                      height: 1.0,
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 14,
                    color: AppPalette.inkDark,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasDuplicateSpecies = evolutions.any((e) => e.duplicateTag != null);
    final headerText = hasDuplicateSpecies
        ? '免费进化就绪（同名卡已标 A/B，按位置与费用区分）'
        : evolutions.length > 1
            ? '免费进化就绪（共 ${evolutions.length} 项可选，不花球）'
            : '免费进化就绪！（回合末，不花宝可梦球）';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: retroPanelDecoration(
        color: const Color(0xFF0E3440),
        borderColor: AppPalette.cyanEvo,
        borderWidth: 1.8,
        radius: 8,
        glowColor: AppPalette.cyanEvo,
        hardShadowOffset: 1.5,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.auto_awesome,
                size: 16,
                color: AppPalette.cyanEvo,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  headerText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    color: AppPalette.cyanEvo,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                key: const Key('skip_evolve_btn'),
                onPressed: onSkip,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppPalette.cardFace,
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.45),
                    width: 1.1,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                child: const Text(
                  '跳过进化',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (evolutions.length == 1)
            _buildEvoButton(evolutions.first, 0, fullWidth: true)
          else
            SizedBox(
              height: 50,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: evolutions.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, idx) =>
                    _buildEvoButton(evolutions[idx], idx, fullWidth: false),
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
  final bool discardMode;
  final bool evolveMode;
  final TokenPool draftDiscard;
  final void Function(PayableToken, int) onAdjustDiscard;
  final TableAnchorRegistry? anchors;
  final Widget? localVideoPreview;
  final VoidCallback onOpenReserved;
  final VoidCallback onOpenTeam;

  const _MyTrainerDashboard({
    required this.player,
    required this.isMyTurn,
    this.largeLayout = false,
    this.hideReservedPill = false,
    this.discardMode = false,
    this.evolveMode = false,
    this.draftDiscard = TokenPool.zero,
    required this.onAdjustDiscard,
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
    // First-Principles Hero Sizing: Personal Hand Balls ("手球") and Permanent
    // Discounts ("折扣") are checked every turn and get generous visual prominence!
    final screenH = MediaQuery.sizeOf(context).height;
    final compactTablet = largeLayout && screenH < 660.0;
    final compactPhone = !largeLayout && screenH < 720.0;
    final row1H = largeLayout
        ? (compactTablet ? 38.0 : 54.0)
        : (compactPhone ? 30.0 : 38.0);
    final row2H = largeLayout
        ? (compactTablet ? 26.0 : 36.0)
        : (compactPhone ? 22.0 : 27.0);
    final labelW = largeLayout ? 40.0 : 32.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Crisp Trainer Header: Score + Hand-Ball Cap + Quick Drawer Pills.
        Row(
          children: [
            if (localVideoPreview != null) ...[
              ClipOval(
                child: SizedBox(
                  width: largeLayout ? 32 : 24,
                  height: largeLayout ? 32 : 24,
                  child: localVideoPreview!,
                ),
              ),
              const SizedBox(width: 6),
            ],
            // Score badge.
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: largeLayout ? 10 : 8,
                vertical: largeLayout ? 4 : 3,
              ),
              decoration: BoxDecoration(
                color: AppPalette.gold.withValues(alpha: 0.20),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: AppPalette.gold.withValues(alpha: 0.90),
                  width: 1.3,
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
                      fontSize: largeLayout ? 18 : 15,
                      fontWeight: FontWeight.w900,
                      color: AppPalette.gold,
                      height: 1.0,
                    ),
                  ),
                  Text(
                    '/$winThreshold分',
                    style: TextStyle(
                      fontSize: largeLayout ? 11.5 : 10,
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
                horizontal: largeLayout ? 9 : 7,
                vertical: largeLayout ? 4 : 3,
              ),
              decoration: BoxDecoration(
                color: overLimit
                    ? Colors.deepOrangeAccent.withValues(alpha: 0.24)
                    : nearLimit
                        ? AppPalette.gold.withValues(alpha: 0.16)
                        : AppPalette.surface,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: overLimit
                      ? Colors.deepOrangeAccent
                      : nearLimit
                          ? AppPalette.gold.withValues(alpha: 0.75)
                          : AppPalette.borderSubtle,
                  width: 1.1,
                ),
              ),
              child: Text(
                '手球 $totalTokens/$handLimit',
                style: TextStyle(
                  fontSize: largeLayout ? 12.5 : 10.5,
                  fontWeight: FontWeight.w900,
                  color: overLimit
                      ? Colors.orangeAccent
                      : nearLimit
                          ? AppPalette.gold
                          : AppPalette.textPrimary,
                  height: 1.05,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!hideReservedPill) ...[
                        KeyedSubtree(
                          key: anchors?.keyFor('my_reserved_tray'),
                          child: _HeaderActionPill(
                            key: const Key('open_reserved_btn'),
                            label: '预订 ${player.reserved.length}/$maxReserved',
                            icon: largeLayout ? Icons.bookmark_rounded : null,
                            highlight: !discardMode &&
                                !evolveMode &&
                                player.reserved.any((c) => canAfford(player, c)),
                            large: largeLayout,
                            onTap: onOpenReserved,
                          ),
                        ),
                        const SizedBox(width: 5),
                      ],
                      _HeaderActionPill(
                        key: const Key('open_team_btn'),
                        label: '队伍 ${player.purchased.length}',
                        icon: largeLayout ? Icons.catching_pokemon : null,
                        highlight: false,
                        large: largeLayout,
                        onTap: onOpenTeam,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: largeLayout ? (compactTablet ? 6 : 9) : 6),

        // 2. Hero 2-Row Personal Resource Table ("手球" vs "折扣").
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
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: AppPalette.borderSubtle,
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      '手球',
                      style: TextStyle(
                        fontSize: largeLayout ? 12 : 9.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.cardFace,
                        height: 1.0,
                      ),
                    ),
                  ),
                  SizedBox(height: largeLayout ? 5 : 4),
                  Container(
                    height: row2H,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppPalette.emerald.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(5.5),
                      border: Border.all(
                        color: AppPalette.emerald.withValues(alpha: 0.55),
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      '折扣',
                      style: TextStyle(
                        fontSize: largeLayout ? 12 : 9.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.emerald,
                        height: 1.0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: largeLayout ? 6 : 5),
            // 6 aligned color columns (Red / Blue / Black / Pink / Yellow / Master).
            Expanded(
              child: Builder(
                builder: (_) {
                  final excess = math.max(0, player.tokens.total - handLimit);
                  final remainingDiscard = math.max(0, excess - draftDiscard.total);
                  void handleDiscardTap(PayableToken tok, int held) {
                    if (!discardMode || held <= 0) return;
                    final sel = draftDiscard[tok];
                    if (remainingDiscard > 0 && sel < held) {
                      onAdjustDiscard(tok, 1);
                    } else if (sel > 0) {
                      onAdjustDiscard(tok, -1);
                    }
                  }

                  return Row(
                    children: [
                      for (var i = 0; i < colorOrder.length; i++) ...[
                        if (i > 0) SizedBox(width: largeLayout ? 6 : 4),
                        Expanded(
                          child: _PersonalColorColumn(
                            token: PayableToken.fromBallColor(colorOrder[i]),
                            tokens: player.tokens.ofColor(colorOrder[i]),
                            bonus: player.bonuses[colorOrder[i]],
                            row1Height: row1H,
                            row2Height: row2H,
                            large: largeLayout && !compactTablet,
                            discardMode: discardMode,
                            discardSelected: draftDiscard[
                                PayableToken.fromBallColor(colorOrder[i])],
                            onTapDiscard: () => handleDiscardTap(
                              PayableToken.fromBallColor(colorOrder[i]),
                              player.tokens.ofColor(colorOrder[i]),
                            ),
                            onLongPressDiscard: () => onAdjustDiscard(
                              PayableToken.fromBallColor(colorOrder[i]),
                              -1,
                            ),
                            orbAnchorKey:
                                anchors?.keyFor('my_token_${colorOrder[i].key}'),
                          ),
                        ),
                      ],
                      SizedBox(width: largeLayout ? 6 : 4),
                      Expanded(
                        child: _PersonalColorColumn(
                          token: PayableToken.master,
                          tokens: player.tokens.master,
                          bonus: null,
                          row1Height: row1H,
                          row2Height: row2H,
                          large: largeLayout && !compactTablet,
                          discardMode: discardMode,
                          discardSelected: draftDiscard.master,
                          onTapDiscard: () => handleDiscardTap(
                            PayableToken.master,
                            player.tokens.master,
                          ),
                          onLongPressDiscard: () =>
                              onAdjustDiscard(PayableToken.master, -1),
                          orbAnchorKey: anchors?.keyFor('my_token_master'),
                        ),
                      ),
                    ],
                  );
                },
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
  final bool discardMode;
  final int discardSelected;
  final VoidCallback? onTapDiscard;
  final VoidCallback? onLongPressDiscard;
  final Key? orbAnchorKey;

  const _PersonalColorColumn({
    required this.token,
    required this.tokens,
    required this.bonus,
    required this.row1Height,
    required this.row2Height,
    this.large = false,
    this.discardMode = false,
    this.discardSelected = 0,
    this.onTapDiscard,
    this.onLongPressDiscard,
    this.orbAnchorKey,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final hasTokens = tokens > 0;
    final displayCount = discardMode ? math.max(0, tokens - discardSelected) : tokens;
    final canTapToDiscard = discardMode && hasTokens;
    final hasBonus = bonus != null && bonus! > 0;
    final isBlack = token == PayableToken.black;
    final ballIconSz = (row1Height * 0.60).clamp(18.0, 33.0);
    final countFontSz = large ? 20.0 : (row1Height >= 35.0 ? 15.5 : 13.0);
    final bonusFontSz = bonus == null
        ? (large ? 12.5 : 10.5)
        : (large ? 15.5 : (row2Height >= 25.0 ? 12.5 : 10.5));

    // Calm recessed tray styling when read-only (fixes affordance inversion vs. PublicSupplyBank);
    // transforms into unmistakable interactive amber buttons during Discard phase!
    final Color trayBg;
    final Color trayBorder;
    final double trayBorderW;
    if (canTapToDiscard) {
      trayBg = discardSelected > 0
          ? const Color(0xFF4F2B10)
          : const Color(0xFF2E2712);
      trayBorder = discardSelected > 0
          ? Colors.deepOrangeAccent
          : Colors.orangeAccent;
      trayBorderW = discardSelected > 0 ? 2.0 : 1.5;
    } else if (hasTokens) {
      trayBg = const Color(0xFF0C1C17);
      trayBorder = vis.primary.withValues(alpha: isBlack ? 0.65 : 0.58);
      trayBorderW = 1.1;
    } else {
      trayBg = Colors.white.withValues(alpha: 0.03);
      trayBorder = Colors.white10;
      trayBorderW = 0.8;
    }

    Widget handCell = Container(
      key: orbAnchorKey,
      height: row1Height,
      padding: EdgeInsets.symmetric(horizontal: large ? 6 : 3.5),
      decoration: BoxDecoration(
        color: trayBg,
        borderRadius: BorderRadius.circular(large ? 5 : 4.5),
        border: Border.all(color: trayBorder, width: trayBorderW),
        boxShadow: canTapToDiscard
            ? [
                BoxShadow(
                  color: trayBorder.withValues(alpha: 0.34),
                  blurRadius: 6,
                ),
              ]
            : null,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Opacity(
                    opacity: displayCount > 0 || hasTokens ? 1.0 : 0.32,
                    child: MiniBallIcon(
                      token: token,
                      size: ballIconSz,
                      withHalo: hasTokens,
                    ),
                  ),
                  SizedBox(width: large ? 5 : 3),
                  Text(
                    '$displayCount',
                    style: TextStyle(
                      fontSize: countFontSz,
                      fontWeight: FontWeight.w900,
                      color: discardSelected > 0
                          ? Colors.orangeAccent
                          : hasTokens
                              ? AppPalette.cardFace
                              : Colors.white30,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Crisp "百搭" badge ONLY on large 54dp tablet cells (top-right, clear of numeral);
          // omitted on compact phone cells where the purple Master Ball icon is already unmistakable.
          if (bonus == null && large && !canTapToDiscard)
            Positioned(
              right: 3,
              top: 2,
              child: Text(
                '百搭',
                style: TextStyle(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  color: AppPalette.legendaryAccent.withValues(alpha: 0.85),
                  height: 1.0,
                ),
              ),
            ),
          // Interactive discard count badge (-1, -2...) on top-right when selected!
          if (discardSelected > 0)
            Positioned(
              right: -3,
              top: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.deepOrangeAccent,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: AppPalette.inkDark, width: 1.0),
                ),
                child: Text(
                  '-$discardSelected',
                  style: TextStyle(
                    fontSize: large ? 10 : 8.5,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    height: 1.0,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (canTapToDiscard) {
      handCell = GestureDetector(
        key: Key('discard_${token.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTapDiscard,
        onLongPress: discardSelected > 0 ? onLongPressDiscard : null,
        child: handCell,
      );
    }

    // Row 2 ("折扣"): Gleaming Solid-Color Tactile Pixel Gem Tiles for 0.1s scanning!
    // Obsidian Black uses cool steel-silver top gleam + slate border (NO gold border,
    // cleanly decoupled from Yellow tile and golden dock accents!).
    final Color bonusFill = hasBonus
        ? (isBlack ? const Color(0xFF2E3846) : vis.primary)
        : const Color(0xFF12241F);
    final Color bonusBorder = hasBonus
        ? (isBlack ? const Color(0xFF8B9BB2) : AppPalette.borderPixel)
        : const Color(0xFF28473D);
    final Color bonusTopGleam = isBlack
        ? const Color(0xFFCBD5E1)
        : vis.light.withValues(alpha: 0.72);
    final Color bonusFg = hasBonus ? vis.onColor : Colors.white30;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1 ("手球"): Recessed personal tray (becomes interactive amber tap button during discard!).
        handCell,
        SizedBox(height: large ? 5 : 4),
        // Row 2 ("折扣"): Gleaming Solid-Color Tactile Pixel Gem Tile!
        Container(
          height: row2Height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: bonusFill,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: bonusBorder,
              width: hasBonus ? 1.3 : 0.9,
            ),
            boxShadow: hasBonus
                ? const [
                    BoxShadow(
                      color: Color(0x77040B08),
                      offset: Offset(0, 1.6),
                      blurRadius: 0,
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              if (hasBonus) ...[
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: large ? 3.0 : 2.2,
                  child: ColoredBox(color: bonusTopGleam),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: large ? 2.2 : 1.6,
                  child: ColoredBox(color: Colors.black.withValues(alpha: 0.28)),
                ),
              ],
              Center(
                child: Text(
                  bonus == null ? '—' : (hasBonus ? '+$bonus' : '0'),
                  style: TextStyle(
                    fontSize: bonusFontSz,
                    fontWeight: FontWeight.w900,
                    color: bonusFg,
                    height: 1.0,
                    shadows: hasBonus && bonusFg == Colors.white
                        ? const [AppPalette.pixelTextShadow]
                        : null,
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
  final IconData? icon;
  final bool highlight;
  final bool large;
  final VoidCallback onTap;

  const _HeaderActionPill({
    super.key,
    required this.label,
    this.icon,
    required this.highlight,
    this.large = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        height: large ? 32 : 28,
        child: PixelBevelBox(
          fill: highlight
              ? const Color(0xFF174537)
              : AppPalette.surfaceElevated,
          fillBottom: highlight
              ? const Color(0xFF0E2C23)
              : AppPalette.surface,
          borderColor: highlight
              ? AppPalette.emerald
              : AppPalette.borderMuted,
          borderWidth: highlight ? 1.5 : 1.2,
          notch: 2.0,
          shadowY: 1.5,
          padding: EdgeInsets.symmetric(
            horizontal: large ? 10 : 6.5,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: large ? 13.5 : 11,
                  color: highlight ? AppPalette.emerald : AppPalette.gold,
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: large ? 12 : 10,
                  fontWeight: FontWeight.w900,
                  color: highlight ? AppPalette.emerald : AppPalette.textPrimary,
                  height: 1.05,
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: large ? 15 : 13,
                color: highlight ? AppPalette.emerald : AppPalette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
