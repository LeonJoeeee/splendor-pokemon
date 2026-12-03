// On-demand bottom action sheet when tapping any Pokémon card on board or in reserved hand.
import 'package:material_ui/material_ui.dart';

import '../../data/cards.dart';
import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../theme.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

Future<void> showCardActionSheet({
  required BuildContext context,
  required GameSessionController controller,
  required CardDef card,
  required bool fromReserved,
  required VoidCallback onBuy,
  VoidCallback? onReserve,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: controller,
      builder: (ctx, _) {
        final game = controller.game;
        final viewer = controller.viewerIndex != null
            ? game.players[controller.viewerIndex!]
            : null;
        final stillPresent = fromReserved
            ? (viewer?.reserved.any((c) => c.id == card.id) ?? false)
            : allPiles.any(
                (p) => game.decks[p]!.faceUp.any((c) => c?.id == card.id),
              );
        final canActNow = stillPresent &&
            controller.isMyTurn &&
            !game.awaitingDiscard &&
            !game.awaitingEvolve;

        return _CardActionSheetContent(
          card: card,
          viewer: viewer,
          fromReserved: fromReserved,
          stillPresent: stillPresent,
          canActNow: canActNow,
          masterPoolRemaining: game.tokenPool.master,
          onBuy: () {
            Navigator.of(ctx).pop();
            onBuy();
          },
          onReserve: onReserve == null
              ? null
              : () {
                  Navigator.of(ctx).pop();
                  onReserve();
                },
        );
      },
    ),
  );
}

class _CardActionSheetContent extends StatelessWidget {
  final CardDef card;
  final PlayerState? viewer;
  final bool fromReserved;
  final bool stillPresent;
  final bool canActNow;
  final int masterPoolRemaining;
  final VoidCallback onBuy;
  final VoidCallback? onReserve;

  const _CardActionSheetContent({
    required this.card,
    required this.viewer,
    required this.fromReserved,
    required this.stillPresent,
    required this.canActNow,
    required this.masterPoolRemaining,
    required this.onBuy,
    required this.onReserve,
  });

  String _stageLabel() => switch (card.kind) {
        CardKind.rare => '稀有宝可梦',
        CardKind.legendary => '传说宝可梦',
        CardKind.normal => switch (card.stage) {
            1 => '基础（1 阶）',
            2 => '一阶进化（2 阶）',
            _ => '最终进化（3 阶）',
          },
      };

  List<String> _evolutionChainNames() {
    if (card.kind != CardKind.normal) return const [];
    // Walk backwards to stage 1 species, then forwards.
    String rootSpecies = card.speciesId;
    for (var step = 0; step < 2; step++) {
      final prev = allCards.where((c) => c.evolvesToSpeciesId == rootSpecies);
      if (prev.isEmpty) break;
      rootSpecies = prev.first.speciesId;
    }
    final chain = <String>[];
    String? cur = rootSpecies;
    for (var step = 0; step < 3 && cur != null; step++) {
      final sample = allCards.firstWhere((c) => c.speciesId == cur);
      chain.add(sample.nameZh);
      cur = sample.evolvesToSpeciesId;
    }
    return chain.length > 1 ? chain : const [];
  }

  @override
  Widget build(BuildContext context) {
    final bonusVis = visualOfColor(card.bonus);
    final payment = viewer != null ? computePayment(viewer!, card) : null;
    final missing =
        viewer != null ? computeMissingTokens(viewer!, card) : TokenPool.zero;
    final canReserveNow = !fromReserved &&
        onReserve != null &&
        canActNow &&
        card.kind == CardKind.normal &&
        (viewer?.reserved.length ?? maxReserved) < maxReserved;
    final chain = _evolutionChainNames();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header: Sprite + Name + Points + Bonus.
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppPalette.cardFace,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: bonusVis.primary, width: 2.5),
                  ),
                  child: PokemonSprite(
                    dexId: card.dexId,
                    nameZh: card.nameZh,
                    accentColor: card.bonus,
                    size: 72,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            card.nameZh,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppPalette.gold.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppPalette.gold),
                            ),
                            child: Text(
                              '${card.points} 分',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                color: AppPalette.gold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_stageLabel()} · #${card.dexId.toString().padLeft(3, '0')} ${card.name}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppPalette.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Text(
                            '永久加成：',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                          BonusBadge(
                            color: card.bonus,
                            amount: card.bonusAmount,
                            fontSize: 12,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${bonusVis.nameZh}折扣 +${card.bonusAmount}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Evolution info.
            if (chain.isNotEmpty || card.canEvolve) ...[
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppPalette.cyanEvo.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppPalette.cyanEvo.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (chain.isNotEmpty)
                      Text(
                        '进化链：${chain.join('  →  ')}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppPalette.cyanEvo,
                        ),
                      ),
                    if (card.canEvolve) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Text(
                            '进化条件（回合末免费，需永久加成）：',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                          for (final c in colorOrder)
                            if (card.evolveCost![c] > 0) ...[
                              BonusBadge(
                                color: c,
                                amount: card.evolveCost![c],
                                fontSize: 10.5,
                              ),
                              const SizedBox(width: 4),
                            ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],

            // Cost & Payment breakdown.
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppPalette.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppPalette.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        '捕捉成本：',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppPalette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final t in payableOrder)
                            if (card.cost[t] > 0)
                              CostPip(token: t, amount: card.cost[t], size: 22),
                        ],
                      ),
                    ],
                  ),
                  if (viewer != null) ...[
                    const SizedBox(height: 8),
                    if (payment != null)
                      Row(
                        children: [
                          const Icon(
                            Icons.check_circle,
                            size: 16,
                            color: AppPalette.emerald,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              payment.payment.total == 0
                                  ? '加成已完全抵扣，本次免费捕捉！'
                                  : '抵扣后实付：${_formatPool(payment.payment)}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: AppPalette.emerald,
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      Row(
                        children: [
                          const Icon(
                            Icons.info_outline,
                            size: 16,
                            color: Colors.amberAccent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '暂不可捕捉 · 还差：${_formatPool(missing)}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.amberAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ],
              ),
            ),

            // Action Buttons.
            const SizedBox(height: 16),
            Row(
              children: [
                if (!fromReserved) ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: canReserveNow ? onReserve : null,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        side: BorderSide(
                          color: canReserveNow
                              ? AppPalette.legendaryAccent
                              : Colors.white24,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: Text(
                        card.kind != CardKind.normal
                            ? '不可预订'
                            : (viewer?.reserved.length ?? 0) >= maxReserved
                                ? '预订已满(3/3)'
                                : masterPoolRemaining > 0
                                    ? '预订 (+1大师球)'
                                    : '预订 (无大师球)',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: (canActNow && payment != null) ? onBuy : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppPalette.emerald,
                      foregroundColor: const Color(0xFF06281E),
                      disabledBackgroundColor: Colors.white12,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.catching_pokemon, size: 20),
                    label: Text(
                      !stillPresent
                          ? '该卡牌已离场'
                          : !canActNow
                              ? '等待你的回合'
                              : payment != null
                                  ? '捕捉 ${card.nameZh}'
                                  : '宝可梦球不足',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _formatPool(TokenPool pool) {
    final parts = <String>[];
    for (final t in payableOrder) {
      if (pool[t] > 0) parts.add('${visualOfToken(t).nameZh}×${pool[t]}');
    }
    return parts.join('、');
  }
}
