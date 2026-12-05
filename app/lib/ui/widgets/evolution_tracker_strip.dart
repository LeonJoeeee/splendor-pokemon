// First-Principles No-Scroll Pokédex Evolution Matrix!
// Replaces the cramped 1-row horizontal scroll rail with an adaptive 1-to-2-row
// grid showing up to 6 evolvable Pokémon simultaneously at a single glance:
// - Displays NET VP gain (`toCard.points - fromCard.points`, e.g. `+2分`) rather
//   than misleading gross card VP since evolution replaces the pre-evolution card.
// - Ready-now evolutions always sort first and glow bright cyan.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'card_helpers.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class EvolutionTrackerStrip extends StatelessWidget {
  final List<EvolutionProgressItem> items;
  final bool expanded;
  final int maxRows;
  final void Function(EvolutionProgressItem item) onTapItem;
  final VoidCallback? onTapMore;

  const EvolutionTrackerStrip({
    super.key,
    required this.items,
    this.expanded = false,
    this.maxRows = 2,
    required this.onTapItem,
    this.onTapMore,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Container(
        key: const Key('evo_tracker_empty'),
        height: expanded ? 32 : 22,
        padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 8),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.65),
          borderColor: AppPalette.borderSubtle,
          borderWidth: 1.0,
          radius: expanded ? 8 : 6,
          hardShadowOffset: 1.2,
        ),
        child: Row(
          children: [
            Icon(
              Icons.auto_awesome,
              size: expanded ? 14 : 12,
              color: AppPalette.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '进化追踪 · 暂无可进化宝可梦（满阶与不可进化卡不显示）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: expanded ? 11.5 : 9.5,
                  color: AppPalette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final readyCount = items.where((e) => e.readyNow).length;
    final cols = expanded
        ? (items.length <= 2 ? 2 : (items.length == 4 ? 2 : 3))
        : (items.length <= 2 ? 2 : 3);
    final effectiveRows = math.max(1, math.min(maxRows, (items.length + cols - 1) ~/ cols));
    final maxVisible = cols * effectiveRows;
    final visible = items.take(maxVisible).toList(growable: false);
    final hiddenCount = math.max(0, items.length - visible.length);

    return Container(
      key: const Key('evo_tracker_strip'),
      padding: EdgeInsets.fromLTRB(
        expanded ? 9 : 6,
        expanded ? 6 : 4,
        expanded ? 9 : 6,
        expanded ? 7 : 5,
      ),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.92),
        borderColor: readyCount > 0 ? AppPalette.cyanEvo : AppPalette.borderSubtle,
        borderWidth: readyCount > 0 ? 1.8 : 1.2,
        radius: expanded ? 9 : 7,
        glowColor: readyCount > 0 ? AppPalette.cyanEvo : null,
        hardShadowOffset: expanded ? 2.0 : 1.5,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Compact matrix header (only 17dp tall on tablet, 14dp on phone).
          Row(
            children: [
              Icon(
                Icons.auto_awesome,
                size: expanded ? 14 : 11.5,
                color: readyCount > 0 ? AppPalette.cyanEvo : AppPalette.gold,
              ),
              const SizedBox(width: 4),
              Text(
                '进化追踪 (${items.length}只)',
                style: TextStyle(
                  fontSize: expanded ? 12 : 10,
                  fontWeight: FontWeight.w900,
                  color: readyCount > 0
                      ? AppPalette.cyanEvo
                      : AppPalette.textPrimary,
                  height: 1.05,
                ),
              ),
              if (readyCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: expanded ? 6 : 4.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AppPalette.cyanEvo,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '$readyCount只可免费进化',
                    style: TextStyle(
                      fontSize: expanded ? 10 : 8.5,
                      fontWeight: FontWeight.w900,
                      color: AppPalette.inkDark,
                      height: 1.05,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (hiddenCount > 0)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTapMore,
                  child: Container(
                    constraints: BoxConstraints(minHeight: expanded ? 28 : 22),
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 8 : 6,
                      vertical: expanded ? 3 : 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.surface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: AppPalette.gold.withValues(alpha: 0.78),
                        width: 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '+$hiddenCount只',
                          style: TextStyle(
                            fontSize: expanded ? 10.5 : 8.5,
                            fontWeight: FontWeight.w800,
                            color: AppPalette.gold,
                            height: 1.05,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: expanded ? 13 : 11,
                          color: AppPalette.gold,
                        ),
                      ],
                    ),
                  ),
                )
              else if (expanded)
                const Text(
                  '回合末免费进化 · 显示净增分',
                  style: TextStyle(
                    fontSize: 10,
                    color: AppPalette.textSecondary,
                    height: 1.05,
                  ),
                ),
            ],
          ),
          SizedBox(height: expanded ? 6 : 4),

          // Adaptive 1-row or 2-row grid — ZERO horizontal scrolling!
          // Uses LayoutBuilder so narrow phone cells (< 130dp) swap dual sprites
          // for a clean target sprite + mini pre-evo badge, eliminating name truncation.
          LayoutBuilder(
            builder: (context, gridBox) {
              final gapW = expanded ? 6.0 : 4.0;
              final cellW = (gridBox.maxWidth - gapW * (cols - 1)) / cols;
              final compactSingleSprite = cellW < 132.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var r = 0; r < effectiveRows; r++) ...[
                    if (r > 0) SizedBox(height: expanded ? 5 : 4),
                    Row(
                      children: [
                        for (var c = 0; c < cols; c++) ...[
                          if (c > 0) SizedBox(width: gapW),
                          Expanded(
                            child: (r * cols + c) < visible.length
                                ? _EvoMatrixCell(
                                    item: visible[r * cols + c],
                                    expanded: expanded,
                                    denseThreeCol: cols == 3,
                                    compactSingleSprite: compactSingleSprite,
                                    onTap: () => onTapItem(visible[r * cols + c]),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _EvoMatrixCell extends StatelessWidget {
  final EvolutionProgressItem item;
  final bool expanded;
  final bool denseThreeCol;
  final bool compactSingleSprite;
  final VoidCallback onTap;

  const _EvoMatrixCell({
    required this.item,
    required this.expanded,
    required this.denseThreeCol,
    this.compactSingleSprite = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isReady = item.readyNow;
    final met = item.bonusesMet;
    final netGain = item.netVpGain;
    final borderColor = isReady
        ? AppPalette.cyanEvo
        : met
            ? AppPalette.emerald
            : AppPalette.borderSubtle;
    final bgColor = isReady
        ? const Color(0xFF103E4C)
        : met
            ? const Color(0xFF143C32)
            : AppPalette.surface;

    final fromSz = expanded ? (denseThreeCol ? 24.0 : 30.0) : (denseThreeCol ? 19.0 : 23.0);
    final toSz = expanded ? (denseThreeCol ? 28.0 : 34.0) : (denseThreeCol ? 22.0 : 26.0);
    final cellH = expanded ? 50.0 : 38.0;

    return GestureDetector(
      key: Key('evo_track_${item.ownedCard.id}'),
      onTap: onTap,
      child: Container(
        height: cellH,
        padding: EdgeInsets.symmetric(
          horizontal: expanded ? (denseThreeCol ? 6 : 8) : (denseThreeCol ? 4 : 6),
          vertical: expanded ? 4 : 2.5,
        ),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(expanded ? 7 : 6),
          border: Border.all(
            color: borderColor,
            width: isReady ? 1.7 : 1.0,
          ),
        ),
        child: Row(
          children: [
            if (compactSingleSprite)
              PokemonSprite(
                dexId: item.targetSample.dexId,
                nameZh: item.targetSample.nameZh,
                accentColor: item.targetSample.bonus,
                size: 27,
              )
            else ...[
              PokemonSprite(
                dexId: item.ownedCard.dexId,
                nameZh: item.ownedCard.nameZh,
                accentColor: item.ownedCard.bonus,
                size: fromSz,
              ),
              Text(
                '→',
                style: TextStyle(
                  fontSize: expanded ? 10 : 8.5,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.gold,
                ),
              ),
              PokemonSprite(
                dexId: item.targetSample.dexId,
                nameZh: item.targetSample.nameZh,
                accentColor: item.targetSample.bonus,
                size: toSz,
              ),
            ],
            SizedBox(width: expanded ? 5 : 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.targetSample.nameZh,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: expanded
                                ? (denseThreeCol ? 11.5 : 13)
                                : (denseThreeCol ? 9.5 : 10.5),
                            fontWeight: FontWeight.w800,
                            color: AppPalette.textPrimary,
                            height: 1.05,
                          ),
                        ),
                      ),
                      if (netGain > 0) ...[
                        const SizedBox(width: 2),
                        Text(
                          '+$netGain分',
                          style: TextStyle(
                            fontSize: expanded
                                ? (denseThreeCol ? 10 : 11.5)
                                : (denseThreeCol ? 8.5 : 9.5),
                            fontWeight: FontWeight.w900,
                            color: AppPalette.gold,
                            height: 1.05,
                          ),
                        ),
                      ],
                    ],
                  ),
                  SizedBox(height: expanded ? 3 : 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: isReady
                        ? Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: expanded ? 5 : 3.5,
                              vertical: 0.8,
                            ),
                            decoration: BoxDecoration(
                              color: AppPalette.cyanEvo,
                              borderRadius: BorderRadius.circular(3.5),
                            ),
                            child: Text(
                              item.availableOnBoard ? '进化↑ 场上' : '进化↑ 预订',
                              style: TextStyle(
                                fontSize: expanded ? 10 : 8.5,
                                fontWeight: FontWeight.w900,
                                color: AppPalette.inkDark,
                                height: 1.05,
                              ),
                            ),
                          )
                        : met
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  MiniBallIcon.fromColor(
                                    item.requiredColor,
                                    size: expanded ? 12.5 : 10,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    expanded && !denseThreeCol
                                        ? '已满(${item.currentCount}/${item.requiredCount})·待翻出'
                                        : '已满·待翻出',
                                    style: TextStyle(
                                      fontSize: expanded ? 10.5 : 8.5,
                                      fontWeight: FontWeight.w800,
                                      color: AppPalette.emerald,
                                      height: 1.05,
                                    ),
                                  ),
                                ],
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '差${item.missingCount}',
                                    style: TextStyle(
                                      fontSize: expanded ? 11 : 9,
                                      fontWeight: FontWeight.w900,
                                      color: AppPalette.gold,
                                      height: 1.05,
                                    ),
                                  ),
                                  const SizedBox(width: 2.5),
                                  MiniBallIcon.fromColor(
                                    item.requiredColor,
                                    size: expanded ? 12.5 : 10.5,
                                  ),
                                  if (!compactSingleSprite) ...[
                                    const SizedBox(width: 2.5),
                                    Text(
                                      '${item.currentCount}/${item.requiredCount}',
                                      style: TextStyle(
                                        fontSize: expanded ? 10 : 8.5,
                                        fontWeight: FontWeight.w700,
                                        color: const Color(0xFFC9DED3),
                                        height: 1.05,
                                      ),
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
