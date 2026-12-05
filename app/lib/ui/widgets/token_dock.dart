// Thumb-friendly GBA/Retro bottom dock: authentic 6-Pokéball supply picker,
// contextual discard / free-evolution bars, and persistent trainer HUD strip.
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
        final supplyBallSz = tabletConsoleMode
            ? math.min(52.0, ((dockW - 44.0) / 6.0).clamp(34.0, 52.0))
            : 40.0;

        Widget topBand;
        if (myTurn && game.awaitingDiscard && viewer != null) {
          topBand = _DiscardStrip(
            player: viewer,
            draft: controller.draftDiscard,
            ballSize: roomyTablet ? 44.0 : 36.0,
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
          topBand = _EvolutionStrip(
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
        } else {
          topBand = _SupplyBallTray(
            controller: controller,
            anchors: anchors,
            ballSize: supplyBallSz,
            showBallNames: roomyTablet,
            onTapBall: (c) {
              _haptic();
              unawaited(GameAudioManager.instance.playSfx(SfxCue.ballPick));
              controller.toggleSupplyBall(c);
            },
            onConfirm: () {
              _haptic();
              controller.confirmDraftTake();
            },
            onClear: () {
              _haptic();
              controller.clearDraftTake();
            },
          );
        }

        return Container(
          padding: EdgeInsets.fromLTRB(
            roomyTablet ? 10 : 8,
            roomyTablet ? 10 : 6,
            roomyTablet ? 10 : 8,
            roomyTablet ? 10 : 6,
          ),
          decoration: tabletConsoleMode
              ? retroPanelDecoration(
                  color: const Color(0xF5122620),
                  borderColor:
                      myTurn ? AppPalette.gold : AppPalette.borderSubtle,
                  borderWidth: myTurn ? 2.0 : 1.4,
                  radius: 10,
                  glowColor: myTurn ? AppPalette.gold : null,
                  hardShadowOffset: 2.5,
                )
              : BoxDecoration(
                  color: const Color(0xF5122620),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(10)),
                  border: Border(
                    top: BorderSide(
                      color: myTurn ? AppPalette.gold : AppPalette.borderSubtle,
                      width: myTurn ? 1.8 : 1.3,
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
              KeyedSubtree(
                key: anchors?.keyFor('bank_tray'),
                child: topBand,
              ),
              if (viewer != null) ...[
                SizedBox(height: roomyTablet ? 10 : 6),
                KeyedSubtree(
                  key: anchors?.keyFor('player_${controller.viewerIndex}'),
                  child: _MyTrainerStatusRow(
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
            ],
          ),
        );
      },
    );
  }
}

class _SupplyBallTray extends StatelessWidget {
  final GameSessionController controller;
  final TableAnchorRegistry? anchors;
  final double ballSize;
  final bool showBallNames;
  final void Function(BallColor) onTapBall;
  final VoidCallback onConfirm;
  final VoidCallback onClear;

  const _SupplyBallTray({
    required this.controller,
    this.anchors,
    this.ballSize = 40.0,
    this.showBallNames = false,
    required this.onTapBall,
    required this.onConfirm,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final pool = controller.game.tokenPool;
    final myTurn = controller.isMyTurn;
    final draft = controller.draftTakeColors;
    final takeTwo = controller.draftTakeTwo;
    final hasSelection = draft.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasSelection)
          Container(
            margin: const EdgeInsets.only(bottom: 5),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
                  onTap: onClear,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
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
                  onPressed: onConfirm,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppPalette.gold,
                    foregroundColor: AppPalette.inkDark,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '确认取球',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            ),
          ),
        Row(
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
                      size: ballSize,
                      count: pool.ofColor(c),
                      selected: draft.contains(c),
                      selectedBadge:
                          draft.contains(c) ? (takeTwo ? 2 : 1) : null,
                      enabled: myTurn &&
                          !controller.game.awaitingDiscard &&
                          !controller.game.awaitingEvolve,
                      onTap: () => onTapBall(c),
                    ),
                    if (showBallNames) ...[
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
            // Master ball (informational; acquired only via reserving).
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
                      size: ballSize,
                      count: pool.master,
                      enabled: true,
                    ),
                    if (showBallNames) ...[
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
        ),
      ],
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
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '跳过',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppPalette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: evolutions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final evo = evolutions[i];
                final from = cardById[evo.fromCardId];
                final to = cardById[evo.toCardId];
                final netGain = (to?.points ?? 0) - (from?.points ?? 0);
                final gainLabel = netGain >= 0 ? '净+$netGain分' : '净$netGain分';
                return FilledButton(
                  key: Key('evolve_btn_$i'),
                  onPressed: () => onEvolve(evo),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppPalette.emerald,
                    foregroundColor: AppPalette.inkDark,
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (from != null)
                        PokemonSprite(
                          dexId: from.dexId,
                          nameZh: from.nameZh,
                          accentColor: from.bonus,
                          size: 20,
                        ),
                      const SizedBox(width: 4),
                      Text(
                        '${from?.nameZh ?? ""} → ${to?.nameZh ?? ""} ($gainLabel)',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      if (to != null) ...[
                        const SizedBox(width: 4),
                        PokemonSprite(
                          dexId: to.dexId,
                          nameZh: to.nameZh,
                          accentColor: to.bonus,
                          size: 22,
                        ),
                      ],
                    ],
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

class _MyTrainerStatusRow extends StatelessWidget {
  final PlayerState player;
  final bool isMyTurn;
  final bool largeLayout;
  final bool hideReservedPill;
  final TableAnchorRegistry? anchors;
  final Widget? localVideoPreview;
  final VoidCallback onOpenReserved;
  final VoidCallback onOpenTeam;

  const _MyTrainerStatusRow({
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
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: largeLayout ? 10 : 7,
        vertical: largeLayout ? 7 : 5,
      ),
      decoration: retroPanelDecoration(
        color: AppPalette.surface,
        borderColor: isMyTurn
            ? AppPalette.gold
            : AppPalette.borderSubtle,
        borderWidth: isMyTurn ? 1.6 : 1.1,
        radius: largeLayout ? 8 : 7,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          if (localVideoPreview != null) ...[
            ClipOval(
              child: SizedBox(
                width: largeLayout ? 42 : 34,
                height: largeLayout ? 42 : 34,
                child: localVideoPreview!,
              ),
            ),
            const SizedBox(width: 6),
          ],
          // Score pill.
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: largeLayout ? 10 : 7,
              vertical: largeLayout ? 5 : 3.5,
            ),
            decoration: BoxDecoration(
              color: AppPalette.gold.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: AppPalette.gold.withValues(alpha: 0.8),
                width: 1.2,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${player.points}',
                  style: TextStyle(
                    fontSize: largeLayout ? 20 : 16,
                    fontWeight: FontWeight.w900,
                    color: AppPalette.gold,
                    height: 1.0,
                  ),
                ),
                Text(
                  '/18分',
                  style: TextStyle(
                    fontSize: largeLayout ? 10 : 8.5,
                    color: AppPalette.textSecondary,
                    height: 1.05,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: largeLayout ? 8 : 5),
          // 5 colors (token orb + permanent discount) + master token (orb keyed for centered FX landing!).
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final c in colorOrder)
                  _MyResourceCol(
                    token: PayableToken.fromBallColor(c),
                    tokens: player.tokens.ofColor(c),
                    bonus: player.bonuses[c],
                    large: largeLayout,
                    orbAnchorKey: anchors?.keyFor('my_token_${c.key}'),
                  ),
                _MyResourceCol(
                  token: PayableToken.master,
                  tokens: player.tokens.master,
                  bonus: null,
                  large: largeLayout,
                  orbAnchorKey: anchors?.keyFor('my_token_master'),
                ),
              ],
            ),
          ),
          SizedBox(width: largeLayout ? 8 : 5),
          // Reserved & Team quick drawer pills (on landscape tablet, Reserved is shown inline!).
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!hideReservedPill) ...[
                KeyedSubtree(
                  key: anchors?.keyFor('my_reserved_tray'),
                  child: _DrawerPill(
                    key: const Key('open_reserved_btn'),
                    label: '预订 ${player.reserved.length}/3',
                    highlight: player.reserved.any((c) => canAfford(player, c)),
                    large: largeLayout,
                    onTap: onOpenReserved,
                  ),
                ),
                const SizedBox(height: 3),
              ],
              _DrawerPill(
                key: const Key('open_team_btn'),
                label: '队伍 ${player.purchased.length}',
                highlight: false,
                large: largeLayout,
                tall: hideReservedPill,
                onTap: onOpenTeam,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MyResourceCol extends StatelessWidget {
  final PayableToken token;
  final int tokens;
  final int? bonus;
  final bool large;
  final Key? orbAnchorKey;

  const _MyResourceCol({
    required this.token,
    required this.tokens,
    required this.bonus,
    this.large = false,
    this.orbAnchorKey,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final sz = large ? 27.0 : 22.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Round ball token counter (directly keyed so ball-landing rings hit dead-center).
        Container(
          key: orbAnchorKey,
          width: sz,
          height: sz,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: tokens > 0 ? vis.primary : vis.primary.withValues(alpha: 0.16),
            border: Border.all(
              color: tokens > 0 ? AppPalette.cardFace : Colors.white12,
              width: tokens > 0 ? 1.2 : 0.8,
            ),
          ),
          child: Text(
            '$tokens',
            style: TextStyle(
              fontSize: large ? 12.5 : 10.5,
              fontWeight: FontWeight.w900,
              color: tokens > 0 ? vis.onColor : Colors.white38,
              height: 1,
            ),
          ),
        ),
        SizedBox(height: large ? 3 : 2),
        // Square tag = permanent card discount (or 百搭 for master).
        Container(
          width: sz,
          height: large ? 17 : 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: (bonus != null && bonus! > 0)
                ? vis.dark
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: (bonus != null && bonus! > 0)
                  ? vis.light.withValues(alpha: 0.8)
                  : Colors.white12,
              width: 0.8,
            ),
          ),
          child: Text(
            bonus == null ? '百搭' : (bonus! > 0 ? '+$bonus' : '0'),
            style: TextStyle(
              fontSize: bonus == null ? (large ? 9 : 7.5) : (large ? 10 : 8.5),
              fontWeight: FontWeight.w800,
              color: (bonus != null && bonus! > 0)
                  ? AppPalette.cardFace
                  : Colors.white30,
              height: 1,
            ),
          ),
        ),
      ],
    );
  }
}

class _DrawerPill extends StatelessWidget {
  final String label;
  final bool highlight;
  final bool large;
  final bool tall;
  final VoidCallback onTap;

  const _DrawerPill({
    super.key,
    required this.label,
    required this.highlight,
    this.large = false,
    this.tall = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: large ? 70 : 58,
        padding: EdgeInsets.symmetric(
          vertical: tall ? 11 : (large ? 5 : 3.5),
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
            fontSize: large ? 11.5 : 10,
            fontWeight: FontWeight.w800,
            color: highlight ? AppPalette.emerald : AppPalette.textPrimary,
            height: 1.05,
          ),
        ),
      ),
    );
  }
}
