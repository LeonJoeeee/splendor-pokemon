// Thumb-friendly GBA/Retro bottom dock: authentic 6-Pokéball supply picker,
// contextual discard / free-evolution bars, and persistent trainer HUD strip.
import 'dart:async';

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

  const BottomTrainerDock({
    super.key,
    required this.controller,
    required this.onOpenReserved,
    required this.onOpenTeam,
    this.localVideoPreview,
    this.anchors,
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

    Widget topBand;
    if (myTurn && game.awaitingDiscard && viewer != null) {
      topBand = _DiscardStrip(
        player: viewer,
        draft: controller.draftDiscard,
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
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: const Color(0xF5122620),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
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
          topBand,
          if (viewer != null) ...[
            const SizedBox(height: 6),
            KeyedSubtree(
              key: anchors?.keyFor('player_${controller.viewerIndex}'),
              child: _MyTrainerStatusRow(
                player: viewer,
                isMyTurn: myTurn,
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
  }
}

class _SupplyBallTray extends StatelessWidget {
  final GameSessionController controller;
  final TableAnchorRegistry? anchors;
  final void Function(BallColor) onTapBall;
  final VoidCallback onConfirm;
  final VoidCallback onClear;

  const _SupplyBallTray({
    required this.controller,
    this.anchors,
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
          key: anchors?.keyFor('bank_tray'),
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final c in colorOrder)
              KeyedSubtree(
                key: anchors?.keyFor('bank_${c.key}'),
                child: PokeBallOrb(
                  key: Key('supply_${c.key}'),
                  token: PayableToken.fromBallColor(c),
                  size: 40,
                  count: pool.ofColor(c),
                  selected: draft.contains(c),
                  selectedBadge: draft.contains(c) ? (takeTwo ? 2 : 1) : null,
                  enabled: myTurn &&
                      !controller.game.awaitingDiscard &&
                      !controller.game.awaitingEvolve,
                  onTap: () => onTapBall(c),
                ),
              ),
            // Master ball (informational; acquired only via reserving).
            KeyedSubtree(
              key: anchors?.keyFor('bank_master'),
              child: Tooltip(
                message: '大师球仅可通过预订普通卡获得',
                child: PokeBallOrb(
                  key: const Key('supply_master'),
                  token: PayableToken.master,
                  size: 40,
                  count: pool.master,
                  enabled: true,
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
  final void Function(PayableToken, int) onAdjust;
  final VoidCallback onConfirm;

  const _DiscardStrip({
    required this.player,
    required this.draft,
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
                      size: 36,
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
  final Widget? localVideoPreview;
  final VoidCallback onOpenReserved;
  final VoidCallback onOpenTeam;

  const _MyTrainerStatusRow({
    required this.player,
    required this.isMyTurn,
    required this.localVideoPreview,
    required this.onOpenReserved,
    required this.onOpenTeam,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: retroPanelDecoration(
        color: AppPalette.surface,
        borderColor: isMyTurn
            ? AppPalette.gold
            : AppPalette.borderSubtle,
        borderWidth: isMyTurn ? 1.6 : 1.1,
        radius: 7,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        children: [
          if (localVideoPreview != null) ...[
            ClipOval(
              child: SizedBox(width: 34, height: 34, child: localVideoPreview!),
            ),
            const SizedBox(width: 6),
          ],
          // Score pill.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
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
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: AppPalette.gold,
                    height: 1.0,
                  ),
                ),
                const Text(
                  '/18分',
                  style: TextStyle(
                    fontSize: 8.5,
                    color: AppPalette.textSecondary,
                    height: 1.05,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 5),
          // 5 colors (token orb + permanent discount) + master token.
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final c in colorOrder)
                  _MyResourceCol(
                    token: PayableToken.fromBallColor(c),
                    tokens: player.tokens.ofColor(c),
                    bonus: player.bonuses[c],
                  ),
                _MyResourceCol(
                  token: PayableToken.master,
                  tokens: player.tokens.master,
                  bonus: null,
                ),
              ],
            ),
          ),
          const SizedBox(width: 5),
          // Reserved & Team quick drawer pills.
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DrawerPill(
                key: const Key('open_reserved_btn'),
                label: '预订 ${player.reserved.length}/3',
                highlight: player.reserved.any((c) => canAfford(player, c)),
                onTap: onOpenReserved,
              ),
              const SizedBox(height: 3),
              _DrawerPill(
                key: const Key('open_team_btn'),
                label: '队伍 ${player.purchased.length}',
                highlight: false,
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

  const _MyResourceCol({
    required this.token,
    required this.tokens,
    required this.bonus,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Round ball token counter.
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: tokens > 0 ? vis.primary : vis.primary.withValues(alpha: 0.16),
            border: Border.all(
              color: tokens > 0 ? AppPalette.cardFace : Colors.white12,
              width: tokens > 0 ? 1.1 : 0.8,
            ),
          ),
          child: Text(
            '$tokens',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              color: tokens > 0 ? vis.onColor : Colors.white38,
              height: 1,
            ),
          ),
        ),
        const SizedBox(height: 2),
        // Square tag = permanent card discount (or 百搭 for master).
        Container(
          width: 22,
          height: 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: (bonus != null && bonus! > 0)
                ? vis.dark
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(3.5),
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
              fontSize: bonus == null ? 7.5 : 8.5,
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
  final VoidCallback onTap;

  const _DrawerPill({
    super.key,
    required this.label,
    required this.highlight,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 58,
        padding: const EdgeInsets.symmetric(vertical: 3.5),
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
            fontSize: 10,
            fontWeight: FontWeight.w800,
            color: highlight ? AppPalette.emerald : AppPalette.textPrimary,
            height: 1.05,
          ),
        ),
      ),
    );
  }
}
