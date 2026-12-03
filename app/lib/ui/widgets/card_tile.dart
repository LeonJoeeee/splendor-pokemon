// Crisp, tactile Pokémon card tile for the 3x4 main board and compact Rare/Legendary bar.
import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class BoardCardTile extends StatelessWidget {
  final CardDef card;
  final bool affordable;
  final bool isEvolutionTarget;
  final VoidCallback? onTap;

  const BoardCardTile({
    super.key,
    required this.card,
    required this.affordable,
    required this.isEvolutionTarget,
    this.onTap,
  });

  List<(PayableToken, int)> _sortedCosts() {
    final items = <(PayableToken, int)>[];
    for (final c in colorOrder) {
      final n = card.cost.ofColor(c);
      if (n > 0) items.add((PayableToken.fromBallColor(c), n));
    }
    items.sort((a, b) => b.$2.compareTo(a.$2));
    if (card.cost.master > 0) {
      items.add((PayableToken.master, card.cost.master));
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final bonusVis = visualOfColor(card.bonus);
    final borderColor = isEvolutionTarget
        ? AppPalette.cyanEvo
        : affordable
            ? AppPalette.gold
            : Colors.black.withValues(alpha: 0.28);
    final borderWidth = (isEvolutionTarget || affordable) ? 2.0 : 1.0;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              AppPalette.cardFace,
              Color.alphaBlend(
                bonusVis.light.withValues(alpha: 0.14),
                AppPalette.cardFaceTint,
              ),
            ],
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor, width: borderWidth),
          boxShadow: [
            if (isEvolutionTarget)
              BoxShadow(
                color: AppPalette.cyanEvo.withValues(alpha: 0.45),
                blurRadius: 8,
              )
            else if (affordable)
              BoxShadow(
                color: AppPalette.gold.withValues(alpha: 0.35),
                blurRadius: 6,
              )
            else
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.3),
                blurRadius: 3,
                offset: const Offset(0, 1.5),
              ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Column(
            children: [
              // Colored top bar + points + permanent bonus.
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: bonusVis.primary.withValues(alpha: 0.15),
                  border: Border(
                    top: BorderSide(color: bonusVis.primary, width: 3),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      card.points > 0 ? '${card.points}' : '0',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                        color: card.points > 0
                            ? const Color(0xFF0F172A)
                            : const Color(0xFF94A3B8),
                        height: 1.0,
                      ),
                    ),
                    BonusBadge(
                      color: card.bonus,
                      amount: card.bonusAmount,
                      fontSize: 9,
                    ),
                  ],
                ),
              ),
              // Central Pokémon artwork + name (+ floating evolution indicator).
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final artSize = (box.maxHeight * 0.72).clamp(24.0, 56.0);
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned(
                          top: 1,
                          child: PokemonSprite(
                            dexId: card.dexId,
                            nameZh: card.nameZh,
                            accentColor: card.bonus,
                            size: artSize,
                          ),
                        ),
                        if (isEvolutionTarget)
                          Positioned(
                            top: 2,
                            right: 2,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: AppPalette.cyanEvo,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                '⤴',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF0F172A),
                                  height: 1,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          bottom: 1,
                          left: 2,
                          right: 2,
                          child: Text(
                            card.nameZh,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1E293B),
                              height: 1.05,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              // Crisp bottom cost pips.
              Padding(
                padding: const EdgeInsets.fromLTRB(3, 1, 3, 3),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 2,
                  runSpacing: 2,
                  children: [
                    for (final item in _sortedCosts())
                      CostPip(token: item.$1, amount: item.$2, size: 14.5),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact horizontal showcase tile for Rare (0pt, +2) and Legendary (2pt, +2) cards.
class SpecialCardTile extends StatelessWidget {
  final CardDef? card;
  final int deckRemaining;
  final bool isLegendary;
  final bool affordable;
  final VoidCallback? onTap;

  const SpecialCardTile({
    super.key,
    required this.card,
    required this.deckRemaining,
    required this.isLegendary,
    required this.affordable,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent =
        isLegendary ? AppPalette.legendaryAccent : AppPalette.rareAccent;
    final label = isLegendary ? '传说' : '稀有';

    if (card == null) {
      return Container(
        decoration: BoxDecoration(
          color: AppPalette.surface.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withValues(alpha: 0.25)),
        ),
        alignment: Alignment.center,
        child: Text(
          '$label 已空',
          style: const TextStyle(fontSize: 10, color: AppPalette.textSecondary),
        ),
      );
    }

    final c = card!;
    final costs = <(PayableToken, int)>[
      if (c.cost.master > 0) (PayableToken.master, c.cost.master),
      for (final col in colorOrder)
        if (c.cost.ofColor(col) > 0)
          (PayableToken.fromBallColor(col), c.cost.ofColor(col)),
    ];

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isLegendary
                ? const [Color(0xFF311D52), Color(0xFF1F1638)]
                : const [Color(0xFF1A3254), Color(0xFF15223B)],
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: affordable ? AppPalette.gold : accent.withValues(alpha: 0.7),
            width: affordable ? 2.0 : 1.2,
          ),
          boxShadow: [
            if (affordable)
              BoxShadow(
                color: AppPalette.gold.withValues(alpha: 0.35),
                blurRadius: 8,
              ),
          ],
        ),
        child: Row(
          children: [
            PokemonSprite(
              dexId: c.dexId,
              nameZh: c.nameZh,
              accentColor: c.bonus,
              size: 40,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 0.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '$label·$deckRemaining',
                          style: TextStyle(
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                            color: accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      if (c.points > 0)
                        Text(
                          '${c.points}分',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            color: AppPalette.gold,
                          ),
                        ),
                      const Spacer(),
                      BonusBadge(
                        color: c.bonus,
                        amount: c.bonusAmount,
                        fontSize: 8.5,
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    c.nameZh,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    children: [
                      for (final item in costs)
                        CostPip(token: item.$1, amount: item.$2, size: 13.5),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Slim left-edge deck pill showing remaining cards; tap to blind-reserve top card.
class DeckStubTile extends StatelessWidget {
  final int stage;
  final int remaining;
  final bool canReserve;
  final VoidCallback? onTap;

  const DeckStubTile({
    super.key,
    required this.stage,
    required this.remaining,
    required this.canReserve,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tierColors = switch (stage) {
      3 => const [Color(0xFF7C3AED), Color(0xFF4C1D95)],
      2 => const [Color(0xFF0284C7), Color(0xFF0C4A6E)],
      _ => const [Color(0xFF059669), Color(0xFF064E3B)],
    };
    return GestureDetector(
      onTap: remaining > 0 ? onTap : null,
      child: Container(
        width: 28,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: remaining > 0
                ? tierColors
                : const [Color(0xFF1E293B), Color(0xFF0F172A)],
          ),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: canReserve && remaining > 0
                ? Colors.white38
                : Colors.white12,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '★' * stage,
              style: const TextStyle(
                fontSize: 8,
                color: AppPalette.gold,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              '$remaining',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: Colors.white,
              ),
            ),
            const Text(
              '张',
              style: TextStyle(fontSize: 8, color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }
}
