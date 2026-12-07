// 32-Bit HD Pixel Collector Pokémon cards with responsive phone + 13.3" tablet scaling:
// - Stepped octagonal pixel corners, 2-tone enamel gloss top header band, high-contrast
//   VP numerals (dark ink on Yellow & Sakura Pink!), crisp pixel Evolution Ribbon with
//   emerald ✓ met state, and authentic bonus Poké Ball icon(s).
// - Clean archival cardstock with ultra-subtle same-color radial stage halo & grounded
//   pixel shadow (zero "PNG checkerboard" grid!) showcasing sharp 443x443 official artwork.
// - 16-Bit holographic pixel foil Rare/Legendary banners with crisp light-cream cost pips
//   and unambiguous `余X` deck counters.
// - 3D stacked pixel DeckStubTile with layered card edges & restrained parchment blind-reserve tag.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';
import 'card_helpers.dart';
import 'pixel_frame.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class BoardCardTile extends StatelessWidget {
  final CardDef card;
  final bool affordable;
  final CardBuyStatus? buyStatus;
  final bool isEvolutionTarget;
  final String? evolutionBadgeText;
  final bool suppressEvoMetHighlight;
  final bool dimmed;
  final ColorVector? viewerBonuses;
  final bool showReservedBookmark;
  final bool isBlindReserved;
  final VoidCallback? onTap;

  const BoardCardTile({
    super.key,
    required this.card,
    required this.affordable,
    this.buyStatus,
    required this.isEvolutionTarget,
    this.evolutionBadgeText,
    this.suppressEvoMetHighlight = false,
    this.dimmed = false,
    this.viewerBonuses,
    this.showReservedBookmark = false,
    this.isBlindReserved = false,
    this.onTap,
  });

  CardBuyStatus get _effectiveBuyStatus {
    if (buyStatus != null) return buyStatus!;
    return affordable ? CardBuyStatus.direct : CardBuyStatus.unavailable;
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
      borderWidth = 2.1;
      glowColor = AppPalette.cyanEvo;
      actionBadgeText = evolutionBadgeText ?? '进化↑';
      actionBadgeBg = AppPalette.cyanEvo;
      actionBadgeFg = AppPalette.inkDark;
    } else if (status == CardBuyStatus.direct) {
      borderColor = AppPalette.emerald;
      borderWidth = 2.0;
      glowColor = AppPalette.emerald;
      actionBadgeText = '可捕';
      actionBadgeBg = AppPalette.emerald;
      actionBadgeFg = AppPalette.inkDark;
    } else if (status == CardBuyStatus.viaMaster) {
      borderColor = AppPalette.gold;
      borderWidth = 1.9;
      glowColor = AppPalette.gold;
      actionBadgeText = '大师';
      actionBadgeBg = AppPalette.gold;
      actionBadgeFg = AppPalette.inkDark;
    } else {
      borderColor = AppPalette.borderPixel;
      borderWidth = 1.5;
      glowColor = null;
      actionBadgeText = null;
      actionBadgeBg = null;
      actionBadgeFg = null;
    }

    final costs = sortedCardCosts(card);
    final useWhiteShadow = bonusVis.onColor == Colors.white;

    final cardWidget = GestureDetector(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, outer) {
          final tileW = outer.maxWidth.isFinite ? outer.maxWidth : 90.0;
          final tileH = outer.maxHeight.isFinite ? outer.maxHeight : 124.0;
          final isTabletCard = tileW >= 122.0 && tileH >= 146.0;
          final scale = isTabletCard
              ? (tileW / 100.0).clamp(1.16, 1.75)
              : 1.0;

          final notch = isTabletCard ? 3.5 : 2.0;
          final headerH = isTabletCard ? (18.5 * scale).clamp(24.0, 31.0) : 20.5;
          final vpFont = isTabletCard ? (13.2 * scale).clamp(16.5, 22.0) : 13.5;
          final bonusBallSz =
              isTabletCard ? (12.0 * scale).clamp(15.0, 20.0) : 12.5;
          final nameBarH =
              isTabletCard ? (14.0 * scale).clamp(18.5, 24.0) : 13.5;
          final showEvoTargetName = tileW >= 146.0;

          return PixelBevelBox(
            fill: AppPalette.cardFace,
            fillBottom: bonusVis.cardTint,
            borderColor: borderColor,
            borderWidth: isTabletCard ? borderWidth + 0.2 : borderWidth,
            notch: notch,
            shadowY: isTabletCard ? 3.2 : 2.2,
            outerGlow: glowColor,
            highlightColor: Colors.white.withValues(alpha: 0.48),
            shadeColor: Colors.black.withValues(alpha: 0.14),
            child: Column(
              children: [
                // 1. 16-Bit 2-Tone Enamel Gloss Top Colored Header Band:
                //    [VP (hidden if 0)] [Bookmark/暗订] [Evolution Ribbon] [Bonus Ball(s)]
                Container(
                  height: headerH,
                  decoration: BoxDecoration(
                    color: bonusVis.primary,
                    border: Border(
                      bottom: BorderSide(
                        color: AppPalette.borderPixel,
                        width: isTabletCard ? 1.5 : 1.1,
                      ),
                    ),
                  ),
                  child: Stack(
                    children: [
                      // Crisp 2.5px pixel gloss top strip
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        height: isTabletCard ? 2.8 : 2.0,
                        child: ColoredBox(
                          color: bonusVis.light.withValues(alpha: 0.72),
                        ),
                      ),
                      // Crisp bottom shade strip above ink divider
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: isTabletCard ? 2.0 : 1.4,
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: 0.22),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isTabletCard ? 6 : 3,
                        ),
                        child: Row(
                          children: [
                            if (card.points > 0)
                              Padding(
                                padding: EdgeInsets.only(
                                  right: isTabletCard ? 4.5 : 2,
                                ),
                                child: Text(
                                  '${card.points}',
                                  style: TextStyle(
                                    fontSize: vpFont,
                                    fontWeight: FontWeight.w900,
                                    color: bonusVis.onColor,
                                    height: 1.0,
                                    shadows: useWhiteShadow
                                        ? const [AppPalette.pixelTextShadow]
                                        : null,
                                  ),
                                ),
                              ),
                            if (showReservedBookmark)
                              Padding(
                                padding: const EdgeInsets.only(right: 3),
                                child: Icon(
                                  Icons.bookmark,
                                  size: isTabletCard ? 13 : 10,
                                  color: bonusVis.onColor,
                                ),
                              ),
                            if (isBlindReserved)
                              Padding(
                                padding: const EdgeInsets.only(right: 3),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 3.5,
                                    vertical: 0.8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppPalette.inkDark,
                                    border: Border.all(
                                      color: AppPalette.gold,
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Text(
                                    '暗订',
                                    style: TextStyle(
                                      fontSize: isTabletCard ? 8.5 : 7.0,
                                      fontWeight: FontWeight.w900,
                                      color: AppPalette.goldBright,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ),
                            Expanded(
                              child: (evoReq != null && evoTarget != null)
                                  ? Center(
                                      child: _CardEvoHeaderBadge(
                                        requiredColor: evoReq.$1,
                                        requiredCount: evoReq.$2,
                                        targetCard: evoTarget,
                                        met: evoReqMet,
                                        large: isTabletCard,
                                        showTargetName:
                                            showEvoTargetName && !isBlindReserved,
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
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
                    ],
                  ),
                ),

                // 2. Card body: subtle radial stage glow + grounded pixel shadow +
                //    crisp 443x443 official art + bottom-left pixel cost chips + nameplate.
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final bodyH = box.maxHeight;
                      final bodyW = box.maxWidth;
                      final tight = !isTabletCard && (bodyH < 72 || bodyW < 74);
                      final usableArtH = math.max(24.0, bodyH - nameBarH - 2);
                      final topClearance =
                          (!isTabletCard && actionBadgeText != null)
                              ? (tight ? 4.0 : 6.0)
                              : 0.0;
                      final availSpriteH =
                          math.max(24.0, usableArtH - topClearance);
                      final artSize = isTabletCard
                          ? math
                              .min(usableArtH * 0.78, bodyW * 0.64)
                              .clamp(52.0, 124.0)
                          : math
                              .min(
                                availSpriteH * (tight ? 0.92 : 0.96),
                                bodyW * 0.68,
                              )
                              .clamp(32.0, 66.0);
                      final costRowH = isTabletCard
                          ? ((usableArtH - 4) / (costs.length + 1.15))
                              .clamp(15.0, 24.0)
                          : (bodyH / (costs.length + 1.3))
                              .clamp(11.0, tight ? 13.0 : 14.5);

                      final spriteTop = math.min(
                        math.max(0.0, usableArtH - artSize),
                        topClearance + (availSpriteH - artSize) * 0.48,
                      );
                      final rightInset = isTabletCard ? 6.0 : 1.5;

                      return Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          // Clean, ultra-subtle same-color radial stage glow behind
                          // Pokémon artwork (zero noisy checkerboard transparency grid!).
                          Positioned(
                            right: rightInset - 2,
                            top: math.max(0.0, spriteTop - 2),
                            child: Container(
                              width: artSize * 1.02,
                              height: artSize * 1.02,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  colors: [
                                    bonusVis.primary.withValues(alpha: 0.14),
                                    bonusVis.primary.withValues(alpha: 0.03),
                                    Colors.transparent,
                                  ],
                                  stops: const [0.0, 0.58, 1.0],
                                ),
                              ),
                            ),
                          ),
                          // Crisp stepped-pixel grounded contact shadow under feet.
                          Positioned(
                            right: rightInset + artSize * 0.18,
                            top: spriteTop + artSize * 0.86,
                            child: Container(
                              width: artSize * 0.64,
                              height: (artSize * 0.09).clamp(2.5, 6.5),
                              color: Colors.black.withValues(alpha: 0.14),
                            ),
                          ),
                          // Sharp modern official Pokémon illustration.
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
                          // Bottom-left pixel-beveled cost column.
                          Positioned(
                            left: isTabletCard ? 5 : 2.5,
                            top: 2,
                            bottom: nameBarH + (isTabletCard ? 4.5 : 1.0),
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
                                          height: isTabletCard ? 3.0 : 1.6,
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
                          // Crisp 32-bit pixel corner action badge (可捕 / 大师 / 进化↑).
                          if (actionBadgeText != null)
                            Positioned(
                              top: isTabletCard ? 4 : 2,
                              right: isTabletCard ? 5 : 2,
                              child: PixelBevelBox(
                                fill: actionBadgeBg!,
                                borderColor: AppPalette.borderPixel,
                                borderWidth: isTabletCard ? 1.2 : 1.0,
                                notch: 1.5,
                                shadowY: 1.4,
                                highlightColor:
                                    Colors.white.withValues(alpha: 0.42),
                                shadeColor:
                                    Colors.black.withValues(alpha: 0.22),
                                padding: EdgeInsets.symmetric(
                                  horizontal: isTabletCard ? 5.5 : 3.5,
                                  vertical: isTabletCard ? 1.8 : 1.0,
                                ),
                                child: Text(
                                  actionBadgeText,
                                  style: TextStyle(
                                    fontSize: isTabletCard
                                        ? 10.0
                                        : (tight ? 7.5 : 8.4),
                                    fontWeight: FontWeight.w900,
                                    color: actionBadgeFg,
                                    height: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          // Bottom crisp nameplate strip (visually centered +0.5px up).
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Container(
                              height: nameBarH,
                              padding: EdgeInsets.fromLTRB(
                                isTabletCard ? 6 : 3,
                                0,
                                isTabletCard ? 6 : 3,
                                1.0,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppPalette.cardFace.withValues(alpha: 0.94),
                                border: Border(
                                  top: BorderSide(
                                    color: AppPalette.borderPixel
                                        .withValues(alpha: 0.24),
                                    width: 0.9,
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
                                      ? (9.6 * scale).clamp(12.0, 14.5)
                                      : (tight ? 8.6 : 9.4),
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
          );
        },
      ),
    );

    return dimmed ? Opacity(opacity: 0.56, child: cardWidget) : cardWidget;
  }
}

/// Compact real-card pixel evolution badge inside the card header:
/// shows `[✓][requiredCount][MiniBallIcon][→][targetSprite]` and highlights
/// emerald when discounts are met (accessible via checkmark icon on BOTH phone & tablet!).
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
        vertical: large ? 1.5 : 0.8,
      ),
      decoration: BoxDecoration(
        color: met ? const Color(0xFFDCFCE7) : const Color(0xF0FAF5E4),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: met ? const Color(0xFF15803D) : AppPalette.borderPixel,
          width: met ? 1.25 : 0.95,
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (met)
              Padding(
                padding: EdgeInsets.only(right: large ? 2 : 1),
                child: Icon(
                  Icons.check_rounded,
                  size: large ? 12 : 9.5,
                  color: const Color(0xFF15803D),
                ),
              ),
            Text(
              '$requiredCount',
              style: TextStyle(
                fontSize: large ? 12.0 : 9.5,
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
              size: large ? 19 : 14.0,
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
            ? const Color(0xFFD5F7E6)
            : Color.alphaBlend(
                vis.primary.withValues(alpha: 0.14),
                AppPalette.cardFace,
              ),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: covered
              ? const Color(0xFF15803D)
              : AppPalette.borderPixel.withValues(alpha: 0.78),
          width: large ? 1.15 : 0.95,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x45050C09),
            offset: Offset(0, 1.2),
            blurRadius: 0,
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBallIcon(token: token, size: ballSize),
          SizedBox(width: large ? 3 : 1.5),
          Text(
            '$amount',
            style: TextStyle(
              fontSize: (height * 0.68).clamp(8.8, 14.5),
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

/// 16-Bit Pixel Holographic Foil Rare (Berry Rose, 0pt, +2) and Legendary
/// (Royal Amethyst, 2pt, +2) banner card with crisp light-cream cost pips!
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
    final metalTrim = isLegendary ? const Color(0xFFCAA5FF) : accent;
    final label = isLegendary ? '传说' : '稀有';

    if (card == null) {
      return PixelBevelBox(
        fill: AppPalette.surface.withValues(alpha: 0.45),
        borderColor: accent.withValues(alpha: 0.35),
        borderWidth: 1.2,
        notch: 3.0,
        shadowY: 0,
        child: Center(
          child: Text(
            '$label 已空',
            style: const TextStyle(
              fontSize: 11,
              color: AppPalette.textSecondary,
            ),
          ),
        ),
      );
    }

    final c = card!;
    // Keep exact canonical cost order (Master Ball first, then colorOrder).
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
              ? (box.maxHeight * 0.78).clamp(52.0, 80.0)
              : (box.maxHeight * 0.78).clamp(44.0, 54.0);
          final bonusBallSz = isLarge ? 18.0 : 12.5;
          final costPipSz = isLarge ? 19.5 : 13.5;

          return PixelBevelBox(
            fill: isLegendary
                ? const Color(0xFF3E1F72)
                : const Color(0xFF69204B),
            fillBottom: isLegendary
                ? const Color(0xFF210F44)
                : const Color(0xFF3A102A),
            // Strictly reserve bright gold border + glow for `affordable == true`!
            borderColor: affordable
                ? AppPalette.goldBright
                : metalTrim.withValues(alpha: 0.72),
            borderWidth: affordable ? 2.2 : 1.5,
            notch: isLarge ? 3.5 : 2.5,
            shadowY: isLarge ? 3.2 : 2.2,
            outerGlow: affordable ? AppPalette.gold : null,
            highlightColor: (affordable ? AppPalette.goldBright : metalTrim)
                .withValues(alpha: 0.40),
            shadeColor: Colors.black.withValues(alpha: 0.42),
            cornerRivets: isLarge,
            rivetColor: affordable ? AppPalette.goldBright : metalTrim,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: PixelFoilPainter(
                      tint: metalTrim,
                      showCornerStar: isLarge,
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: isLarge ? 10 : 6.5,
                    vertical: isLarge ? 6 : 3.5,
                  ),
                  child: Row(
                    children: [
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            width: spriteSz * 0.94,
                            height: spriteSz * 0.94,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: [
                                  metalTrim.withValues(alpha: 0.24),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                          PokemonSprite(
                            dexId: c.dexId,
                            nameZh: c.nameZh,
                            accentColor: c.bonus,
                            size: spriteSz,
                          ),
                        ],
                      ),
                      SizedBox(width: isLarge ? 10 : 5.5),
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
                                              horizontal: isLarge ? 5.5 : 3.8,
                                              vertical: isLarge ? 1.5 : 0.8,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.42),
                                              border: Border.all(
                                                color: metalTrim.withValues(
                                                  alpha: 0.80,
                                                ),
                                                width: 0.9,
                                              ),
                                            ),
                                            child: Text(
                                              '$label·余$deckRemaining',
                                              style: TextStyle(
                                                fontSize: isLarge ? 11.0 : 8.2,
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
                                                color: AppPalette.goldBright,
                                                height: 1.0,
                                                shadows: const [
                                                  AppPalette.pixelTextShadow,
                                                ],
                                              ),
                                            ),
                                          ],
                                          if (affordable) ...[
                                            SizedBox(width: isLarge ? 6 : 3.5),
                                            Container(
                                              padding: EdgeInsets.symmetric(
                                                horizontal: isLarge ? 5.5 : 3.5,
                                                vertical: isLarge ? 1.5 : 0.8,
                                              ),
                                              decoration: BoxDecoration(
                                                color: AppPalette.gold,
                                                border: Border.all(
                                                  color: AppPalette.borderPixel,
                                                  width: 0.9,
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
                                shadows: const [AppPalette.pixelTextShadow],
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
                                    if (i > 0)
                                      SizedBox(width: isLarge ? 4.5 : 2.5),
                                    CostPip(
                                      token: costs[i].$1,
                                      amount: costs[i].$2,
                                      size: costPipSz,
                                      coveredByBonus: viewerBonuses != null &&
                                          costs[i].$1.asBallColor != null &&
                                          viewerBonuses![
                                                  costs[i].$1.asBallColor!] >=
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
              ],
            ),
          );
        },
      ),
    );

    return dimmed ? Opacity(opacity: 0.56, child: cardWidget) : cardWidget;
  }
}

/// 3D Stacked Pixel Deck Pile styled after physical Splendor: Pokémon card backs:
/// Tier 1 = Forest Green, Tier 2 = Sunset Orange, Tier 3 = Royal Blue.
/// Displays layered pixel card thickness underneath + restrained vintage-parchment
/// `盲订` / `订` badge when blind-reserve is legal.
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
    final hasCards = remaining > 0;
    final (Color top, Color bot) = switch (stage) {
      3 => (const Color(0xFF2B62C6), const Color(0xFF173573)),
      2 => (const Color(0xFFD97822), const Color(0xFF8C430B)),
      _ => (const Color(0xFF288B57), const Color(0xFF154E30)),
    };
    final stackDepth = hasCards ? (isWide ? 5.0 : 3.5) : 0.0;

    return GestureDetector(
      onTap: hasCards ? onTap : null,
      child: SizedBox(
        width: width,
        child: Stack(
          children: [
            if (hasCards) ...[
              // Bottom-most stacked card layer
              Positioned(
                left: 2,
                right: 2,
                bottom: 0,
                top: stackDepth,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFA7A292),
                    border: Border.all(color: AppPalette.borderPixel, width: 1.2),
                  ),
                ),
              ),
              // Middle stacked card layer
              Positioned(
                left: 1,
                right: 1,
                bottom: stackDepth * 0.5,
                top: stackDepth * 0.5,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0DAC4),
                    border: Border.all(color: AppPalette.borderPixel, width: 1.2),
                  ),
                ),
              ),
            ],
            Positioned.fill(
              bottom: stackDepth,
              child: PixelBevelBox(
                fill: hasCards ? top : const Color(0xFF1A2923),
                fillBottom: hasCards ? bot : const Color(0xFF0E1815),
                borderColor: hasCards
                    ? AppPalette.borderPixel
                    : AppPalette.borderMuted,
                borderWidth: isWide ? 1.6 : 1.3,
                notch: isWide ? 3.0 : 1.8,
                shadowY: 0,
                highlightColor: Colors.white.withValues(alpha: hasCards ? 0.28 : 0.06),
                shadeColor: Colors.black.withValues(alpha: 0.30),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (isWide) ...[
                      const PokeBallOrb(token: PayableToken.red, size: 22),
                      const SizedBox(height: 5),
                    ],
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < stage; i++) ...[
                          if (i > 0) SizedBox(width: isWide ? 3 : 1.5),
                          Container(
                            width: isWide ? 5.2 : 3.8,
                            height: isWide ? 5.2 : 3.8,
                            decoration: BoxDecoration(
                              color: AppPalette.cardFace,
                              border: Border.all(
                                color: AppPalette.borderPixel,
                                width: 0.7,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: isWide ? 5 : 3.5),
                    Text(
                      '$remaining',
                      style: TextStyle(
                        fontSize: isWide ? 17.5 : 12.5,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        height: 1.0,
                        shadows: const [AppPalette.pixelTextShadow],
                      ),
                    ),
                    SizedBox(height: isWide ? 2.5 : 1),
                    Text(
                      isWide ? '剩余' : '张',
                      style: TextStyle(
                        fontSize: isWide ? 9.5 : 7.8,
                        color: const Color(0xCCFAF5E4),
                        height: 1.0,
                      ),
                    ),
                    if (canReserve && hasCards) ...[
                      SizedBox(height: isWide ? 6 : 3.5),
                      // Restrained vintage ivory-parchment pixel badge (clear tappability
                      // without screaming louder than the main Pokémon cards!).
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: isWide ? 5.0 : 3.0,
                          vertical: 1.2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEBE2C5),
                          border: Border.all(
                            color: AppPalette.borderPixel,
                            width: 1.0,
                          ),
                        ),
                        child: Text(
                          isWide ? '盲订' : '订',
                          style: TextStyle(
                            fontSize: isWide ? 9.2 : 7.8,
                            color: AppPalette.inkDark,
                            fontWeight: FontWeight.w900,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
