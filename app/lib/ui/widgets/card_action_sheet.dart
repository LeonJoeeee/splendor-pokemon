// On-demand retro Pokédex card detail & action sheet when tapping any Pokémon card.
import 'package:material_ui/material_ui.dart';

import '../../data/cards.dart';
import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../theme.dart';
import 'card_helpers.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

/// Confirmation dialog shown when the player attempts to reserve (扣牌) a card
/// while 0 Master Balls remain in the public supply pool.
/// Per official Splendor / Splendor: Pokémon rules, reserving is still legal,
/// but grants no Master Ball — this prevents accidental mis-clicks.
Future<bool> confirmReserveWithoutMasterBall(
  BuildContext context, {
  required String cardLabel,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      backgroundColor: AppPalette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppPalette.gold, width: 1.6),
      ),
      title: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: AppPalette.gold, size: 22),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '当前已无剩余大师球',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
      content: Text(
        '公共球池的大师球已用完。\n按官方规则你依然可以扣留「$cardLabel」（防止对手抢走），但本次不会获得大师球。\n\n确定依然要扣牌吗？',
        style: const TextStyle(
          fontSize: 13,
          height: 1.5,
          color: AppPalette.textSecondary,
        ),
      ),
      actions: [
        TextButton(
          key: const Key('cancel_no_master_reserve_btn'),
          onPressed: () => Navigator.of(dialogCtx).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('confirm_no_master_reserve_btn'),
          onPressed: () => Navigator.of(dialogCtx).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: AppPalette.gold,
            foregroundColor: AppPalette.inkDark,
          ),
          child: const Text(
            '确定依然扣牌',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
      ],
    ),
  );
  return res ?? false;
}

Future<void> showCardActionSheet({
  required BuildContext context,
  required GameSessionController controller,
  required CardDef card,
  required bool fromReserved,
  required VoidCallback onBuy,
  VoidCallback? onReserve,
  void Function(EvolveAction evo)? onEvolve,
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

        EvolutionOptionDisplay? matchingEvo;
        if (stillPresent &&
            controller.isMyTurn &&
            game.awaitingEvolve &&
            viewer != null) {
          for (final opt in buildEvolutionOptionDisplays(game, viewer)) {
            if (opt.toCard.id == card.id) {
              matchingEvo = opt;
              break;
            }
          }
        }

        return _CardActionSheetContent(
          card: card,
          viewer: viewer,
          fromReserved: fromReserved,
          stillPresent: stillPresent,
          canActNow: canActNow,
          awaitingDiscard: controller.isMyTurn && game.awaitingDiscard,
          awaitingEvolve: controller.isMyTurn && game.awaitingEvolve,
          matchingEvolution: matchingEvo,
          masterPoolRemaining: game.tokenPool.master,
          onBuy: () {
            Navigator.of(ctx).pop();
            onBuy();
          },
          onReserve: onReserve == null
              ? null
              : () async {
                  if (game.tokenPool.master <= 0) {
                    final confirmed = await confirmReserveWithoutMasterBall(
                      ctx,
                      cardLabel: card.nameZh,
                    );
                    if (!confirmed || !ctx.mounted) return;
                  }
                  if (!ctx.mounted) return;
                  Navigator.of(ctx).pop();
                  onReserve();
                },
          onEvolve: (matchingEvo == null || onEvolve == null)
              ? null
              : () {
                  Navigator.of(ctx).pop();
                  onEvolve(matchingEvo!.action);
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
  final bool awaitingDiscard;
  final bool awaitingEvolve;
  final EvolutionOptionDisplay? matchingEvolution;
  final int masterPoolRemaining;
  final VoidCallback onBuy;
  final VoidCallback? onReserve;
  final VoidCallback? onEvolve;

  const _CardActionSheetContent({
    required this.card,
    required this.viewer,
    required this.fromReserved,
    required this.stillPresent,
    required this.canActNow,
    required this.awaitingDiscard,
    required this.awaitingEvolve,
    required this.matchingEvolution,
    required this.masterPoolRemaining,
    required this.onBuy,
    required this.onReserve,
    required this.onEvolve,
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

  List<CardDef> _evolutionChainCards() {
    if (card.kind != CardKind.normal) return const [];
    String rootSpecies = card.speciesId;
    for (var step = 0; step < 2; step++) {
      final prev = allCards.where((c) => c.evolvesToSpeciesId == rootSpecies);
      if (prev.isEmpty) break;
      rootSpecies = prev.first.speciesId;
    }
    final chain = <CardDef>[];
    String? cur = rootSpecies;
    for (var step = 0; step < 3 && cur != null; step++) {
      final sample = speciesRepresentative(cur);
      if (sample == null) break;
      chain.add(sample);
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
    final chain = _evolutionChainCards();
    final evoReq = primaryEvolveRequirement(card);
    final evoTarget = speciesRepresentative(card.evolvesToSpeciesId);
    final evoCurrent =
        (viewer != null && evoReq != null) ? viewer!.bonuses[evoReq.$1] : 0;
    final evoMet = viewer != null &&
        card.canEvolve &&
        viewer!.bonuses.meets(card.evolveCost!);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header: Archival Card Sprite + Name + Points + Bonus.
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [AppPalette.cardFace, bonusVis.cardTint],
                    ),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: bonusVis.primary, width: 2.4),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x99060E0B),
                        offset: Offset(0, 2.5),
                        blurRadius: 0,
                      ),
                    ],
                  ),
                  child: PokemonSprite(
                    dexId: card.dexId,
                    nameZh: card.nameZh,
                    accentColor: card.bonus,
                    size: 70,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              card.nameZh,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                              ),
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
                              borderRadius: BorderRadius.circular(6),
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
                            '${bonusVis.ballTypeZh}折扣 +${card.bonusAmount}',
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

            // Evolution chain & exact permanent discount requirement.
            if (chain.isNotEmpty || (evoReq != null && evoTarget != null)) ...[
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: retroPanelDecoration(
                  color: const Color(0xFF0E2D36),
                  borderColor: evoMet
                      ? AppPalette.cyanEvo
                      : AppPalette.cyanEvo.withValues(alpha: 0.45),
                  radius: 8,
                  hardShadowOffset: 1.5,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (chain.isNotEmpty)
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          const Text(
                            '进化链：',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                          for (var i = 0; i < chain.length; i++) ...[
                            if (i > 0)
                              const Text(
                                '→',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: AppPalette.gold,
                                ),
                              ),
                            PokemonSprite(
                              dexId: chain[i].dexId,
                              nameZh: chain[i].nameZh,
                              accentColor: chain[i].bonus,
                              size: 20,
                            ),
                            Text(
                              chain[i].nameZh,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: chain[i].speciesId == card.speciesId
                                    ? FontWeight.w900
                                    : FontWeight.w600,
                                color: chain[i].speciesId == card.speciesId
                                    ? AppPalette.gold
                                    : AppPalette.cyanEvo,
                              ),
                            ),
                          ],
                        ],
                      ),
                    if (evoReq != null && evoTarget != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Text(
                            '免费进化至 ${evoTarget.nameZh} 需永久折扣：',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                          BonusBadge(
                            color: evoReq.$1,
                            amount: evoReq.$2,
                            fontSize: 10.5,
                          ),
                          if (viewer != null)
                            Text(
                              evoMet
                                  ? '已满足($evoCurrent/${evoReq.$2})↑'
                                  : '当前 $evoCurrent/${evoReq.$2}（还差 ${evoReq.$2 - evoCurrent} 张）',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: evoMet
                                    ? AppPalette.emerald
                                    : AppPalette.gold,
                              ),
                            ),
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
              decoration: retroPanelDecoration(
                color: AppPalette.surface,
                radius: 8,
                hardShadowOffset: 1.5,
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
                        runSpacing: 4,
                        children: [
                          for (final t in payableOrder)
                            if (card.cost[t] > 0)
                              CostPip(
                                token: t,
                                amount: card.cost[t],
                                size: 22,
                                coveredByBonus: viewer != null &&
                                    t.asBallColor != null &&
                                    viewer!.bonuses[t.asBallColor!] >=
                                        card.cost[t],
                              ),
                        ],
                      ),
                    ],
                  ),
                  if (viewer != null) ...[
                    const SizedBox(height: 8),
                    if (payment != null)
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle,
                            size: 16,
                            color: payment.payment.master == 0
                                ? AppPalette.emerald
                                : AppPalette.gold,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              payment.payment.total == 0
                                  ? '加成已完全抵扣，本次免费捕捉！'
                                  : payment.payment.master > 0
                                      ? '需用大师球补缺 · 实付：${_formatPool(payment.payment)}'
                                      : '直接可捕 · 抵扣后实付：${_formatPool(payment.payment)}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: payment.payment.master == 0
                                    ? AppPalette.emerald
                                    : AppPalette.gold,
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
                            color: AppPalette.gold,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '暂不可捕捉 · 还差：${_formatPool(missing)}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: AppPalette.gold,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ],
              ),
            ),

            // Action Buttons (supports direct one-tap Free Evolution during awaitingEvolve!).
            const SizedBox(height: 16),
            if (matchingEvolution != null && onEvolve != null) ...[
              Builder(
                builder: (_) {
                  final opt = matchingEvolution!;
                  final netGain = opt.netVpGain;
                  final gainText = netGain > 0 ? ' (净+$netGain分)' : '';
                  final disambigText = opt.duplicateTag != null
                      ? ' [${opt.duplicateTag} · ${opt.locationLabel}]'
                      : '';
                  return FilledButton.icon(
                    key: const Key('sheet_free_evolve_btn'),
                    onPressed: onEvolve,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppPalette.cyanEvo,
                      foregroundColor: AppPalette.inkDark,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: const Icon(Icons.auto_awesome, size: 20),
                    label: Text(
                      '${opt.fromCard.nameZh} → 免费进化 ${card.nameZh}$disambigText$gainText',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  );
                },
              ),
            ] else
              Row(
                children: [
                  if (!fromReserved) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: canReserveNow ? onReserve : null,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          side: BorderSide(
                            color: canReserveNow
                                ? AppPalette.legendaryAccent
                                : Colors.white24,
                            width: 1.5,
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
                        backgroundColor:
                            payment != null && payment.payment.master > 0
                                ? AppPalette.gold
                                : AppPalette.emerald,
                        foregroundColor: AppPalette.inkDark,
                        disabledBackgroundColor: Colors.white12,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      icon: const Icon(Icons.catching_pokemon, size: 20),
                      label: Text(
                        !stillPresent
                            ? '该卡牌已离场'
                            : awaitingEvolve
                                ? '请先完成或跳过免费进化'
                                : awaitingDiscard
                                    ? '请先弃回多余手球'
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
