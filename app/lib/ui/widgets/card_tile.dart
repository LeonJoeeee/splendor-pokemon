// Real-card-faithful Pokémon card tile with GBA/Retro tabletop polish:
// - Full-color bonus top header band with omitted 0-VP, real Evolution Ribbon
//   (exact permanent discount count + ball icon + target evolution sprite),
//   and 1 or 2 authentic Pokéball bonus icons.
// - Pastel color-tinted archival body with bottom-left vertical cost column
//   and generous right-side Pokémon artwork + crisp nameplate.
// - First-principles visual hierarchy distinguishing Free Evolution Target (cyan),
//   Direct Affordable (emerald, no Master Ball), and Master-Assisted Affordable (gold).
import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';
import 'card_helpers.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class BoardCardTile extends StatelessWidget {
  final CardDef card;
  final bool affordable;
  final CardBuyStatus? buyStatus;
  final bool isEvolutionTarget;
  final ColorVector? viewerBonuses;
  final VoidCallback? onTap;

  const BoardCardTile({
    super.key,
    required this.card,
    required this.affordable,
    this.buyStatus,
    required this.isEvolutionTarget,
    this.viewerBonuses,
    this.onTap,
  });

  CardBuyStatus get _effectiveBuyStatus {
    if (buyStatus != null) return buyStatus!;
    return affordable ? CardBuyStatus.direct : CardBuyStatus.unavailable;
  }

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
    final status = _effectiveBuyStatus;
    final evoReq = primaryEvolveRequirement(card);
    final evoTarget = speciesRepresentative(card.evolvesToSpeciesId);
    final evoReqMet = card.canEvolve &&
        viewerBonuses != null &&
        viewerBonuses!.meets(card.evolveCost!);

    final Color borderColor;
    final double borderWidth;
    final Color? glowColor;
    final String? actionBadgeText;
    final Color? actionBadgeBg;
    final Color? actionBadgeFg;

    if (isEvolutionTarget) {
      borderColor = AppPalette.cyanEvo;
      borderWidth = 2.4;
      glowColor = AppPalette.cyanEvo;
      actionBadgeText = '进化↑';
      actionBadgeBg = AppPalette.cyanEvo;
      actionBadgeFg = AppPalette.inkDark;
    } else if (status == CardBuyStatus.direct) {
      borderColor = AppPalette.emerald;
      borderWidth = 2.2;
      glowColor = AppPalette.emerald;
      actionBadgeText = '可捕';
      actionBadgeBg = AppPalette.emerald;
      actionBadgeFg = AppPalette.inkDark;
    } else if (status == CardBuyStatus.viaMaster) {
      borderColor = AppPalette.gold;
      borderWidth = 2.0;
      glowColor = AppPalette.gold;
      actionBadgeText = '大师';
      actionBadgeBg = AppPalette.gold;
      actionBadgeFg = AppPalette.inkDark;
    } else {
      borderColor = const Color(0xFF1F302A);
      borderWidth = 1.3;
      glowColor = null;
      actionBadgeText = null;
      actionBadgeBg = null;
      actionBadgeFg = null;
    }

    final costs = _sortedCosts();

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
              bonusVis.cardTint,
            ],
          ),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: borderColor, width: borderWidth),
          boxShadow: [
            const BoxShadow(
              color: Color(0x99060E0B),
              offset: Offset(0, 2.2),
              blurRadius: 0,
            ),
            if (glowColor != null)
              BoxShadow(
                color: glowColor.withValues(alpha: 0.42),
                blurRadius: 7,
                spreadRadius: 0.4,
              ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(5.2),
          child: Column(
            children: [
              // 1. Authentic physical top colored header band:
              //    [VP numeral (hidden if 0)]  [Evolution Ribbon]  [Bonus Ball(s)]
              Container(
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [bonusVis.light, bonusVis.primary],
                  ),
                  border: const Border(
                    bottom: BorderSide(color: Color(0xAA19221F), width: 1.0),
                  ),
                ),
                child: Row(
                  children: [
                    // Top-left VP numeral (omitted when 0 just like real physical cards!).
                    if (card.points > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: Text(
                          '${card.points}',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                            height: 1.0,
                            shadows: const [
                              Shadow(
                                color: AppPalette.inkDark,
                                offset: Offset(1, 1),
                              ),
                              Shadow(
                                color: AppPalette.inkDark,
                                offset: Offset(-0.7, -0.7),
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Top-center Evolution Ribbon (exact count + ball + target mini sprite).
                    Expanded(
                      child: (evoReq != null && evoTarget != null)
                          ? Center(
                              child: _CardEvoHeaderBadge(
                                requiredColor: evoReq.$1,
                                requiredCount: evoReq.$2,
                                targetCard: evoTarget,
                                met: evoReqMet,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    // Top-right authentic bonus ball icon(s).
                    for (var i = 0; i < card.bonusAmount; i++) ...[
                      if (i > 0) const SizedBox(width: 1),
                      MiniBallIcon.fromColor(
                        card.bonus,
                        size: 12.5,
                        withHalo: true,
                      ),
                    ],
                  ],
                ),
              ),

              // 2. Card body: Bottom-left vertical cost column + right artwork + nameplate + buy tag.
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final bodyH = box.maxHeight;
                    final bodyW = box.maxWidth;
                    final tight = bodyH < 72 || bodyW < 74;
                    final artSize = (bodyH * (tight ? 0.56 : 0.62))
                        .clamp(24.0, (bodyW * 0.62).clamp(26.0, 56.0));
                    final costRowH = (bodyH / (costs.length + 1.3))
                        .clamp(11.0, tight ? 13.0 : 14.5);

                    return Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        // Subtle retro circular emblem behind Pokémon artwork.
                        Positioned(
                          right: 3,
                          top: (bodyH - artSize) * 0.34,
                          child: Container(
                            width: artSize * 0.94,
                            height: artSize * 0.94,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: bonusVis.primary.withValues(alpha: 0.09),
                            ),
                          ),
                        ),

                        // Pokémon sprite positioned cleanly right-of-center so costs never overlap.
                        Positioned(
                          right: 2,
                          top: ((bodyH - 14) - artSize) * 0.44,
                          child: PokemonSprite(
                            dexId: card.dexId,
                            nameZh: card.nameZh,
                            accentColor: card.bonus,
                            size: artSize,
                          ),
                        ),

                        // Bottom-left vertical cost column (authentic physical card placement!).
                        // Bounded by top/bottom + FittedBox(scaleDown) so 4-color cards NEVER
                        // clip a required cost chip even on compact 72dp rows.
                        Positioned(
                          left: 2.5,
                          top: 2,
                          bottom: 13.5,
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.bottomLeft,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (var i = 0; i < costs.length; i++) ...[
                                    if (i > 0) const SizedBox(height: 1.5),
                                    _VerticalCostChip(
                                      token: costs[i].$1,
                                      amount: costs[i].$2,
                                      height: costRowH,
                                      covered: viewerBonuses != null &&
                                          costs[i].$1.asBallColor != null &&
                                          viewerBonuses![
                                                  costs[i].$1.asBallColor!] >=
                                              costs[i].$2,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),

                        // First-principles instant status corner tag (可捕 / 大师 / 进化↑).
                        if (actionBadgeText != null)
                          Positioned(
                            top: 2,
                            right: 2,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3.5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: actionBadgeBg,
                                borderRadius: BorderRadius.circular(3.5),
                                border: Border.all(
                                  color: AppPalette.inkDark,
                                  width: 0.9,
                                ),
                              ),
                              child: Text(
                                actionBadgeText,
                                style: TextStyle(
                                  fontSize: tight ? 7.5 : 8.5,
                                  fontWeight: FontWeight.w900,
                                  color: actionBadgeFg,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ),

                        // Bottom crisp nameplate strip.
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            height: 13,
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppPalette.cardFace.withValues(alpha: 0.88),
                              border: Border(
                                top: BorderSide(
                                  color: bonusVis.primary.withValues(alpha: 0.28),
                                  width: 0.7,
                                ),
                              ),
                            ),
                            child: Text(
                              card.nameZh,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: tight ? 8.5 : 9.2,
                                fontWeight: FontWeight.w800,
                                color: AppPalette.inkDark,
                                height: 1.05,
                              ),
                            ),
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
      ),
    );
  }
}

/// Compact real-card evolution badge inside the card header:
/// shows `[requiredCount][MiniBallIcon][targetSprite]` and glows cyan when met.
class _CardEvoHeaderBadge extends StatelessWidget {
  final BallColor requiredColor;
  final int requiredCount;
  final CardDef targetCard;
  final bool met;

  const _CardEvoHeaderBadge({
    required this.requiredColor,
    required this.requiredCount,
    required this.targetCard,
    required this.met,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: Key('evo_badge_${targetCard.speciesId}'),
      padding: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 0.5),
      decoration: BoxDecoration(
        color: met
            ? const Color(0xFF0A495C)
            : const Color(0xE8FAF5E4),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: met ? AppPalette.cyanEvo : AppPalette.inkDark,
          width: met ? 1.1 : 0.8,
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$requiredCount',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w900,
                color: met ? AppPalette.cyanEvo : AppPalette.inkDark,
                height: 1.0,
              ),
            ),
            const SizedBox(width: 1),
            MiniBallIcon.fromColor(requiredColor, size: 9.5),
            const SizedBox(width: 1.5),
            PokemonSprite(
              dexId: targetCard.dexId,
              nameZh: targetCard.nameZh,
              accentColor: targetCard.bonus,
              size: 13,
            ),
          ],
        ),
      ),
    );
  }
}

class _VerticalCostChip extends StatelessWidget {
  final PayableToken token;
  final int amount;
  final double height;
  final bool covered;

  const _VerticalCostChip({
    required this.token,
    required this.amount,
    required this.height,
    required this.covered,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final ballSize = (height * 0.72).clamp(8.5, 11.0);
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 2.5),
      decoration: BoxDecoration(
        color: covered
            ? const Color(0xFFD2F5E5)
            : Color.alphaBlend(
                vis.primary.withValues(alpha: 0.16),
                AppPalette.cardFace,
              ),
        borderRadius: BorderRadius.circular(3.5),
        border: Border.all(
          color: covered
              ? const Color(0xFF1F9D72)
              : vis.primary.withValues(alpha: 0.85),
          width: 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBallIcon(token: token, size: ballSize),
          const SizedBox(width: 1.5),
          Text(
            '$amount',
            style: TextStyle(
              fontSize: (height * 0.72).clamp(8.5, 10.8),
              fontWeight: FontWeight.w900,
              color: covered ? const Color(0xFF0E684A) : AppPalette.inkDark,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Authentic physical Rare (Magenta, 0pt, +2) and Legendary (Royal Violet, 2pt, +2) banner card.
class SpecialCardTile extends StatelessWidget {
  final CardDef? card;
  final int deckRemaining;
  final bool isLegendary;
  final bool affordable;
  final ColorVector? viewerBonuses;
  final VoidCallback? onTap;

  const SpecialCardTile({
    super.key,
    required this.card,
    required this.deckRemaining,
    required this.isLegendary,
    required this.affordable,
    this.viewerBonuses,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent =
        isLegendary ? AppPalette.legendaryAccent : AppPalette.rareAccent;
    final label = isLegendary ? '传说' : '稀有';

    if (card == null) {
      return Container(
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.45),
          borderColor: accent.withValues(alpha: 0.35),
          borderWidth: 1.2,
          radius: 7,
          hardShadowOffset: 0,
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
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isLegendary
                ? const [Color(0xFF3A1E66), Color(0xFF21113E)]
                : const [Color(0xFF5C1E42), Color(0xFF391229)],
          ),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: affordable ? AppPalette.gold : accent.withValues(alpha: 0.8),
            width: affordable ? 2.2 : 1.3,
          ),
          boxShadow: [
            const BoxShadow(
              color: Color(0x99060E0B),
              offset: Offset(0, 2.2),
              blurRadius: 0,
            ),
            if (affordable)
              BoxShadow(
                color: AppPalette.gold.withValues(alpha: 0.45),
                blurRadius: 7,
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
            const SizedBox(width: 5),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 0.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.28),
                                    borderRadius: BorderRadius.circular(3.5),
                                    border: Border.all(
                                      color: accent.withValues(alpha: 0.7),
                                      width: 0.7,
                                    ),
                                  ),
                                  child: Text(
                                    '$label·$deckRemaining',
                                    style: TextStyle(
                                      fontSize: 8.5,
                                      fontWeight: FontWeight.w800,
                                      color:
                                          Colors.white.withValues(alpha: 0.95),
                                      height: 1.05,
                                    ),
                                  ),
                                ),
                                if (c.points > 0) ...[
                                  const SizedBox(width: 4),
                                  Text(
                                    '${c.points}分',
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w900,
                                      color: AppPalette.gold,
                                      height: 1.0,
                                    ),
                                  ),
                                ],
                                if (affordable) ...[
                                  const SizedBox(width: 3),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                      vertical: 0.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppPalette.gold,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                    child: const Text(
                                      '可捕',
                                      style: TextStyle(
                                        fontSize: 7.5,
                                        fontWeight: FontWeight.w900,
                                        color: AppPalette.inkDark,
                                        height: 1.0,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      // Physical Rare & Legendary cards display 2 authentic bonus balls side-by-side.
                      for (var i = 0; i < c.bonusAmount; i++) ...[
                        if (i > 0) const SizedBox(width: 1.5),
                        MiniBallIcon.fromColor(
                          c.bonus,
                          size: 12.5,
                          withHalo: true,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1.5),
                  Text(
                    c.nameZh,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AppPalette.cardFace,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < costs.length; i++) ...[
                          if (i > 0) const SizedBox(width: 2.5),
                          CostPip(
                            token: costs[i].$1,
                            amount: costs[i].$2,
                            size: 13.5,
                            coveredByBonus: viewerBonuses != null &&
                                costs[i].$1.asBallColor != null &&
                                viewerBonuses![costs[i].$1.asBallColor!] >=
                                    costs[i].$2,
                          ),
                        ],
                      ],
                    ),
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

/// Slim left-edge deck pill styled after physical Splendor: Pokémon card backs:
/// Tier 1 = Forest Green (●), Tier 2 = Sunset Orange (●●), Tier 3 = Royal Blue (●●●).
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
      3 => const [Color(0xFF2E63C8), Color(0xFF1A3A7E)],
      2 => const [Color(0xFFD97724), Color(0xFF91480E)],
      _ => const [Color(0xFF2B8A57), Color(0xFF175233)],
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
                : const [Color(0xFF1A2923), Color(0xFF0E1815)],
          ),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: canReserve && remaining > 0
                ? AppPalette.cardFace.withValues(alpha: 0.65)
                : AppPalette.borderSubtle,
            width: 1.2,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x99060E0B),
              offset: Offset(0, 2),
              blurRadius: 0,
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '●' * stage,
              style: const TextStyle(
                fontSize: 6.5,
                color: AppPalette.cardFace,
                letterSpacing: 0.5,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '$remaining',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.0,
              ),
            ),
            const SizedBox(height: 1),
            const Text(
              '张',
              style: TextStyle(
                fontSize: 8,
                color: Color(0xCCFAF5E4),
                height: 1.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
