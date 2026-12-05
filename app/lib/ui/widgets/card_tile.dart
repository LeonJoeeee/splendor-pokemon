// Real-card-faithful Pokémon card tile with responsive phone + 13.3" tablet scaling:
// - Full-color bonus top header band with omitted 0-VP, real Evolution Ribbon
//   (exact permanent discount count + ball icon + target evolution sprite, plus
//   target Chinese name on wide tablet cards), and 1 or 2 authentic Pokéball icons.
// - Pastel color-tinted archival body with bottom-left vertical cost column
//   (FittedBox-protected against 4-color clipping) and generous right-side sprite.
// - First-principles visual hierarchy distinguishing Free Evolution Target (cyan),
//   Direct Affordable (emerald, no Master Ball), and Master-Assisted Affordable (gold).
import 'dart:math' as math;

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
  final bool suppressEvoMetHighlight;
  final bool dimmed;
  final ColorVector? viewerBonuses;
  final VoidCallback? onTap;

  const BoardCardTile({
    super.key,
    required this.card,
    required this.affordable,
    this.buyStatus,
    required this.isEvolutionTarget,
    this.suppressEvoMetHighlight = false,
    this.dimmed = false,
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
    final evoReqMet = !suppressEvoMetHighlight &&
        card.canEvolve &&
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

    final cardWidget = GestureDetector(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, outer) {
          final tileW = outer.maxWidth.isFinite ? outer.maxWidth : 90.0;
          final tileH = outer.maxHeight.isFinite ? outer.maxHeight : 124.0;
          final isTabletCard = tileW >= 122.0 && tileH >= 150.0;
          final scale = isTabletCard
              ? (tileW / 100.0).clamp(1.18, 1.78)
              : 1.0;

          final radius = isTabletCard ? 10.0 : 7.0;
          final headerH = isTabletCard ? (18.0 * scale).clamp(24.0, 31.0) : 20.0;
          final vpFont = isTabletCard ? (12.8 * scale).clamp(16.0, 22.0) : 13.5;
          final bonusBallSz =
              isTabletCard ? (12.0 * scale).clamp(15.0, 20.0) : 12.5;
          final nameBarH =
              isTabletCard ? (13.5 * scale).clamp(18.0, 24.0) : 13.0;
          final showEvoTargetName = tileW >= 146.0;

          return AnimatedContainer(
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
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: borderColor,
                width: isTabletCard ? borderWidth + 0.3 : borderWidth,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0x99060E0B),
                  offset: Offset(0, isTabletCard ? 3.2 : 2.2),
                  blurRadius: 0,
                ),
                if (glowColor != null)
                  BoxShadow(
                    color: glowColor.withValues(alpha: 0.42),
                    blurRadius: isTabletCard ? 10 : 7,
                    spreadRadius: 0.4,
                  ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(math.max(2.0, radius - 1.8)),
              child: Column(
                children: [
                  // 1. Authentic physical top colored header band:
                  //    [VP numeral (hidden if 0)]  [Evolution Ribbon]  [Bonus Ball(s)]
                  Container(
                    height: headerH,
                    padding: EdgeInsets.symmetric(
                      horizontal: isTabletCard ? 6 : 3,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [bonusVis.light, bonusVis.primary],
                      ),
                      border: const Border(
                        bottom:
                            BorderSide(color: Color(0xAA19221F), width: 1.0),
                      ),
                    ),
                    child: Row(
                      children: [
                        // Top-left VP numeral (omitted when 0 just like real physical cards!).
                        if (card.points > 0)
                          Padding(
                            padding:
                                EdgeInsets.only(right: isTabletCard ? 5 : 2),
                            child: Text(
                              '${card.points}',
                              style: TextStyle(
                                fontSize: vpFont,
                                fontWeight: FontWeight.w900,
                                color: bonusVis.onColor,
                                height: 1.0,
                                shadows: bonusVis.onColor == Colors.white
                                    ? const [
                                        Shadow(
                                          color: AppPalette.inkDark,
                                          offset: Offset(1, 1),
                                        ),
                                        Shadow(
                                          color: AppPalette.inkDark,
                                          offset: Offset(-0.7, -0.7),
                                        ),
                                      ]
                                    : const [
                                        Shadow(
                                          color: Color(0xAAFFFBE6),
                                          offset: Offset(0.7, 0.7),
                                        ),
                                      ],
                              ),
                            ),
                          ),
                        // Top-center Evolution Ribbon.
                        Expanded(
                          child: (evoReq != null && evoTarget != null)
                              ? Center(
                                  child: _CardEvoHeaderBadge(
                                    requiredColor: evoReq.$1,
                                    requiredCount: evoReq.$2,
                                    targetCard: evoTarget,
                                    met: evoReqMet,
                                    large: isTabletCard,
                                    showTargetName: showEvoTargetName,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        // Top-right authentic bonus ball icon(s).
                        for (var i = 0; i < card.bonusAmount; i++) ...[
                          if (i > 0) SizedBox(width: isTabletCard ? 2 : 1),
                          MiniBallIcon.fromColor(
                            card.bonus,
                            size: bonusBallSz,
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
                        final tight = !isTabletCard && (bodyH < 72 || bodyW < 74);
                        final usableArtH = math.max(24.0, bodyH - nameBarH - 4);
                        final topClearance =
                            (!isTabletCard && actionBadgeText != null)
                                ? (tight ? 12.0 : 14.0)
                                : 0.0;
                        final availSpriteH =
                            math.max(22.0, usableArtH - topClearance);
                        final artSize = isTabletCard
                            ? math
                                .min(usableArtH * 0.72, bodyW * 0.58)
                                .clamp(44.0, 116.0)
                            : math
                                .min(
                                  availSpriteH * (tight ? 0.80 : 0.86),
                                  bodyW * 0.56,
                                )
                                .clamp(24.0, 52.0);
                        final costRowH = isTabletCard
                            ? ((usableArtH - 4) / (costs.length + 1.15))
                                .clamp(15.0, 24.0)
                            : (bodyH / (costs.length + 1.3))
                                .clamp(11.0, tight ? 13.0 : 14.5);

                        final spriteTop = math.min(
                          math.max(0.0, usableArtH - artSize),
                          topClearance + (availSpriteH - artSize) * 0.50,
                        );
                        final rightInset = isTabletCard ? 8.0 : 4.0;

                        return Stack(
                          clipBehavior: Clip.hardEdge,
                          children: [
                            // Subtle retro circular emblem behind Pokémon artwork.
                            Positioned(
                              right: rightInset + (isTabletCard ? 2 : 1),
                              top: math.max(0.0, spriteTop - 2),
                              child: Container(
                                width: artSize * 0.92,
                                height: artSize * 0.92,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: bonusVis.primary.withValues(alpha: 0.09),
                                ),
                              ),
                            ),

                            // Pokémon sprite positioned cleanly below badges & right of costs.
                            Positioned(
                              right: rightInset,
                              top: spriteTop,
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
                              left: isTabletCard ? 5 : 2.5,
                              top: 2,
                              bottom: nameBarH + (isTabletCard ? 3.5 : 0.5),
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
                                        if (i > 0)
                                          SizedBox(
                                            height: isTabletCard ? 3.0 : 1.5,
                                          ),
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
                                top: isTabletCard ? 4 : 2,
                                right: isTabletCard ? 5 : 2,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: isTabletCard ? 6 : 3.5,
                                    vertical: isTabletCard ? 2 : 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: actionBadgeBg,
                                    borderRadius: BorderRadius.circular(
                                      isTabletCard ? 5 : 3.5,
                                    ),
                                    border: Border.all(
                                      color: AppPalette.inkDark,
                                      width: isTabletCard ? 1.1 : 0.9,
                                    ),
                                  ),
                                  child: Text(
                                    actionBadgeText,
                                    style: TextStyle(
                                      fontSize: isTabletCard
                                          ? 10.5
                                          : (tight ? 7.5 : 8.5),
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
                                height: nameBarH,
                                padding: EdgeInsets.symmetric(
                                  horizontal: isTabletCard ? 6 : 3,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: AppPalette.cardFace
                                      .withValues(alpha: 0.90),
                                  border: Border(
                                    top: BorderSide(
                                      color: bonusVis.primary
                                          .withValues(alpha: 0.28),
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
                                    fontSize: isTabletCard
                                        ? (9.5 * scale).clamp(12.0, 14.5)
                                        : (tight ? 8.5 : 9.2),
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
          );
        },
      ),
    );

    return dimmed ? Opacity(opacity: 0.56, child: cardWidget) : cardWidget;
  }
}

/// Compact real-card evolution badge inside the card header:
/// shows `[requiredCount][MiniBallIcon][targetSprite]` (plus target Chinese name
/// on spacious tablet cards) and glows cyan when met.
class _CardEvoHeaderBadge extends StatelessWidget {
  final BallColor requiredColor;
  final int requiredCount;
  final CardDef targetCard;
  final bool met;
  final bool large;
  final bool showTargetName;

  const _CardEvoHeaderBadge({
    required this.requiredColor,
    required this.requiredCount,
    required this.targetCard,
    required this.met,
    this.large = false,
    this.showTargetName = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: Key('evo_badge_${targetCard.speciesId}'),
      padding: EdgeInsets.symmetric(
        horizontal: large ? 5 : 2.5,
        vertical: large ? 1.5 : 0.5,
      ),
      decoration: BoxDecoration(
        color: met ? const Color(0xFFDCFCE7) : const Color(0xECFAF5E4),
        borderRadius: BorderRadius.circular(large ? 5 : 4),
        border: Border.all(
          color: met ? const Color(0xFF16A34A) : AppPalette.inkDark,
          width: met ? 1.3 : 0.85,
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (met && large)
              const Padding(
                padding: EdgeInsets.only(right: 2),
                child: Icon(
                  Icons.check_rounded,
                  size: 12,
                  color: Color(0xFF15803D),
                ),
              ),
            Text(
              '$requiredCount',
              style: TextStyle(
                fontSize: large ? 12.5 : 9.5,
                fontWeight: FontWeight.w900,
                color: met ? const Color(0xFF15803D) : AppPalette.inkDark,
                height: 1.0,
              ),
            ),
            SizedBox(width: large ? 2 : 1),
            MiniBallIcon.fromColor(requiredColor, size: large ? 13 : 9.5),
            if (large) ...[
              const SizedBox(width: 2),
              Text(
                '→',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  color: met ? const Color(0xFF15803D) : AppPalette.inkMuted,
                  height: 1.0,
                ),
              ),
            ],
            SizedBox(width: large ? 2 : 1.5),
            PokemonSprite(
              dexId: targetCard.dexId,
              nameZh: targetCard.nameZh,
              accentColor: targetCard.bonus,
              size: large ? 18 : 13,
            ),
            if (showTargetName) ...[
              const SizedBox(width: 2.5),
              Text(
                targetCard.nameZh,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  color: met ? const Color(0xFF14532D) : AppPalette.inkDark,
                  height: 1.0,
                ),
              ),
            ],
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
    final large = height >= 18.0;
    final ballSize = (height * 0.72).clamp(8.5, 16.0);
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: large ? 4.5 : 2.5),
      decoration: BoxDecoration(
        color: covered
            ? const Color(0xFFD2F5E5)
            : Color.alphaBlend(
                vis.primary.withValues(alpha: 0.16),
                AppPalette.cardFace,
              ),
        borderRadius: BorderRadius.circular(large ? 5 : 3.5),
        border: Border.all(
          color: covered
              ? const Color(0xFF1F9D72)
              : vis.primary.withValues(alpha: 0.85),
          width: large ? 1.2 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBallIcon(token: token, size: ballSize),
          SizedBox(width: large ? 3 : 1.5),
          Text(
            '$amount',
            style: TextStyle(
              fontSize: (height * 0.68).clamp(8.5, 14.5),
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
  final bool dimmed;
  final ColorVector? viewerBonuses;
  final VoidCallback? onTap;

  const SpecialCardTile({
    super.key,
    required this.card,
    required this.deckRemaining,
    required this.isLegendary,
    required this.affordable,
    this.dimmed = false,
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
          style: const TextStyle(fontSize: 11, color: AppPalette.textSecondary),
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

    final cardWidget = GestureDetector(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, box) {
          final isLarge = box.maxHeight >= 86 && box.maxWidth >= 230;
          final spriteSz = isLarge
              ? (box.maxHeight * 0.72).clamp(48.0, 74.0)
              : 40.0;
          final bonusBallSz = isLarge ? 18.0 : 12.5;
          final costPipSz = isLarge ? 19.5 : 13.5;

          return Container(
            padding: EdgeInsets.symmetric(
              horizontal: isLarge ? 10 : 6,
              vertical: isLarge ? 6 : 3.5,
            ),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isLegendary
                    ? const [Color(0xFF3A1E66), Color(0xFF21113E)]
                    : const [Color(0xFF5C1E42), Color(0xFF391229)],
              ),
              borderRadius: BorderRadius.circular(isLarge ? 10 : 7),
              border: Border.all(
                color: affordable
                    ? AppPalette.gold
                    : accent.withValues(alpha: 0.8),
                width: affordable ? 2.4 : 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0x99060E0B),
                  offset: Offset(0, isLarge ? 3.0 : 2.2),
                  blurRadius: 0,
                ),
                if (affordable)
                  BoxShadow(
                    color: AppPalette.gold.withValues(alpha: 0.45),
                    blurRadius: isLarge ? 10 : 7,
                  ),
              ],
            ),
            child: Row(
              children: [
                PokemonSprite(
                  dexId: c.dexId,
                  nameZh: c.nameZh,
                  accentColor: c.bonus,
                  size: spriteSz,
                ),
                SizedBox(width: isLarge ? 10 : 5),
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
                                      padding: EdgeInsets.symmetric(
                                        horizontal: isLarge ? 6 : 4,
                                        vertical: isLarge ? 1.5 : 0.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.28),
                                        borderRadius: BorderRadius.circular(
                                          isLarge ? 5 : 3.5,
                                        ),
                                        border: Border.all(
                                          color: accent.withValues(alpha: 0.7),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Text(
                                        '$label·$deckRemaining',
                                        style: TextStyle(
                                          fontSize: isLarge ? 11.5 : 8.5,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white
                                              .withValues(alpha: 0.95),
                                          height: 1.05,
                                        ),
                                      ),
                                    ),
                                    if (c.points > 0) ...[
                                      SizedBox(width: isLarge ? 6 : 4),
                                      Text(
                                        '${c.points}分',
                                        style: TextStyle(
                                          fontSize: isLarge ? 14 : 10.5,
                                          fontWeight: FontWeight.w900,
                                          color: AppPalette.gold,
                                          height: 1.0,
                                        ),
                                      ),
                                    ],
                                    if (affordable) ...[
                                      SizedBox(width: isLarge ? 6 : 3),
                                      Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: isLarge ? 5 : 3,
                                          vertical: isLarge ? 1.5 : 0.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppPalette.gold,
                                          borderRadius: BorderRadius.circular(
                                            isLarge ? 4.5 : 3,
                                          ),
                                        ),
                                        child: Text(
                                          '可捕',
                                          style: TextStyle(
                                            fontSize: isLarge ? 10 : 7.5,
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
                            if (i > 0) SizedBox(width: isLarge ? 3 : 1.5),
                            MiniBallIcon.fromColor(
                              c.bonus,
                              size: bonusBallSz,
                              withHalo: true,
                            ),
                          ],
                        ],
                      ),
                      SizedBox(height: isLarge ? 4 : 1.5),
                      Text(
                        c.nameZh,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isLarge ? 16 : 11,
                          fontWeight: FontWeight.w800,
                          color: AppPalette.cardFace,
                          height: 1.1,
                        ),
                      ),
                      SizedBox(height: isLarge ? 5 : 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < costs.length; i++) ...[
                              if (i > 0) SizedBox(width: isLarge ? 5 : 2.5),
                              CostPip(
                                token: costs[i].$1,
                                amount: costs[i].$2,
                                size: costPipSz,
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
          );
        },
      ),
    );

    return dimmed ? Opacity(opacity: 0.56, child: cardWidget) : cardWidget;
  }
}

/// Slim left-edge deck pill styled after physical Splendor: Pokémon card backs:
/// Tier 1 = Forest Green (●), Tier 2 = Sunset Orange (●●), Tier 3 = Royal Blue (●●●).
class DeckStubTile extends StatelessWidget {
  final int stage;
  final int remaining;
  final bool canReserve;
  final double width;
  final VoidCallback? onTap;

  const DeckStubTile({
    super.key,
    required this.stage,
    required this.remaining,
    required this.canReserve,
    this.width = 28,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isWide = width >= 44;
    final tierColors = switch (stage) {
      3 => const [Color(0xFF2E63C8), Color(0xFF1A3A7E)],
      2 => const [Color(0xFFD97724), Color(0xFF91480E)],
      _ => const [Color(0xFF2B8A57), Color(0xFF175233)],
    };
    return GestureDetector(
      onTap: remaining > 0 ? onTap : null,
      child: Container(
        width: width,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: remaining > 0
                ? tierColors
                : const [Color(0xFF1A2923), Color(0xFF0E1815)],
          ),
          borderRadius: BorderRadius.circular(isWide ? 9 : 6),
          border: Border.all(
            color: canReserve && remaining > 0
                ? AppPalette.cardFace.withValues(alpha: 0.72)
                : AppPalette.borderSubtle,
            width: isWide ? 1.5 : 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0x99060E0B),
              offset: Offset(0, isWide ? 3 : 2),
              blurRadius: 0,
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (isWide) ...[
              const PokeBallOrb(token: PayableToken.red, size: 22),
              const SizedBox(height: 6),
            ],
            Text(
              '●' * stage,
              style: TextStyle(
                fontSize: isWide ? 9.5 : 5.8,
                color: AppPalette.cardFace,
                letterSpacing: isWide ? 1.2 : 0.3,
                height: 1.1,
              ),
            ),
            SizedBox(height: isWide ? 6 : 4),
            Text(
              '$remaining',
              style: TextStyle(
                fontSize: isWide ? 18 : 12.5,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.0,
              ),
            ),
            SizedBox(height: isWide ? 3 : 1),
            Text(
              isWide ? '剩余' : '张',
              style: TextStyle(
                fontSize: isWide ? 10 : 8,
                color: const Color(0xCCFAF5E4),
                height: 1.0,
              ),
            ),
            if (canReserve && remaining > 0) ...[
              SizedBox(height: isWide ? 6 : 3),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isWide ? 4 : 2.5,
                  vertical: 1,
                ),
                decoration: BoxDecoration(
                  color: Colors.black38,
                  borderRadius: BorderRadius.circular(3.5),
                ),
                child: Text(
                  isWide ? '盲订' : '订',
                  style: TextStyle(
                    fontSize: isWide ? 9.5 : 8,
                    color: AppPalette.gold,
                    fontWeight: FontWeight.w900,
                    height: 1.0,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
