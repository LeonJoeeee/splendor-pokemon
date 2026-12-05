// Retro Pokédex Evolution Tracker Strip positioned directly between the card grid
// and the bottom ball dock. Shows ONLY the viewer's owned Pokémon that can still
// evolve, highlighting remaining permanent discounts or ready-now free evolutions.
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'card_helpers.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class EvolutionTrackerStrip extends StatelessWidget {
  final List<EvolutionProgressItem> items;
  final bool expanded;
  final void Function(EvolutionProgressItem item) onTapItem;

  const EvolutionTrackerStrip({
    super.key,
    required this.items,
    this.expanded = false,
    required this.onTapItem,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Container(
        key: const Key('evo_tracker_empty'),
        height: expanded ? 48 : 24,
        padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 10),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.65),
          borderColor: AppPalette.borderSubtle,
          borderWidth: 1.1,
          radius: expanded ? 8 : 6,
          hardShadowOffset: 1.5,
        ),
        child: Row(
          children: [
            Icon(
              Icons.auto_awesome,
              size: expanded ? 16 : 13,
              color: AppPalette.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '进化追踪 · 暂无可进化宝可梦（满阶与不可进化卡不显示）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: expanded ? 12 : 10,
                  color: AppPalette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final readyCount = items.where((e) => e.readyNow).length;

    return Container(
      key: const Key('evo_tracker_strip'),
      padding: EdgeInsets.fromLTRB(
        expanded ? 9 : 7,
        expanded ? 6 : 4,
        expanded ? 9 : 7,
        expanded ? 6 : 4,
      ),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.92),
        borderColor: readyCount > 0
            ? AppPalette.cyanEvo
            : AppPalette.borderSubtle,
        borderWidth: readyCount > 0 ? 1.8 : 1.2,
        radius: expanded ? 9 : 7,
        glowColor: readyCount > 0 ? AppPalette.cyanEvo : null,
        hardShadowOffset: expanded ? 2.2 : 1.8,
      ),
      child: Row(
        children: [
          // Left vertical compact header pill.
          Container(
            width: expanded ? 44 : 34,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 2),
            decoration: BoxDecoration(
              color: readyCount > 0
                  ? AppPalette.cyanEvo.withValues(alpha: 0.22)
                  : AppPalette.surface,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: readyCount > 0
                    ? AppPalette.cyanEvo
                    : AppPalette.borderSubtle,
                width: 0.9,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '进化',
                  style: TextStyle(
                    fontSize: expanded ? 12 : 9.5,
                    fontWeight: FontWeight.w900,
                    color: readyCount > 0
                        ? AppPalette.cyanEvo
                        : AppPalette.gold,
                    height: 1.05,
                  ),
                ),
                Text(
                  '${items.length}只',
                  style: TextStyle(
                    fontSize: expanded ? 10.5 : 8.5,
                    color: AppPalette.textSecondary,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: expanded ? 8 : 6),
          // Scrollable horizontal Pokédex evolution progress chips.
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => SizedBox(width: expanded ? 8 : 6),
              itemBuilder: (_, idx) => _EvoChip(
                item: items[idx],
                expanded: expanded,
                onTap: () => onTapItem(items[idx]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EvoChip extends StatelessWidget {
  final EvolutionProgressItem item;
  final bool expanded;
  final VoidCallback onTap;

  const _EvoChip({
    required this.item,
    required this.expanded,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isReady = item.readyNow;
    final met = item.bonusesMet;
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

    return GestureDetector(
      key: Key('evo_track_${item.ownedCard.id}'),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: expanded ? 10 : 7,
          vertical: expanded ? 5 : 3,
        ),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(expanded ? 8 : 6),
          border: Border.all(
            color: borderColor,
            width: isReady ? 1.8 : 1.1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PokemonSprite(
              dexId: item.ownedCard.dexId,
              nameZh: item.ownedCard.nameZh,
              accentColor: item.ownedCard.bonus,
              size: expanded ? 36 : 26,
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: expanded ? 4 : 2),
              child: Text(
                '→',
                style: TextStyle(
                  fontSize: expanded ? 13 : 10,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.gold,
                ),
              ),
            ),
            PokemonSprite(
              dexId: item.targetSample.dexId,
              nameZh: item.targetSample.nameZh,
              accentColor: item.targetSample.bonus,
              size: expanded ? 40 : 28,
            ),
            SizedBox(width: expanded ? 8 : 5),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.targetSample.nameZh,
                      style: TextStyle(
                        fontSize: expanded ? 13 : 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppPalette.textPrimary,
                        height: 1.05,
                      ),
                    ),
                    if (item.targetSample.points > 0) ...[
                      const SizedBox(width: 4),
                      Text(
                        '${item.targetSample.points}分',
                        style: TextStyle(
                          fontSize: expanded ? 11.5 : 9,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.gold,
                          height: 1.05,
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: expanded ? 4 : 2.5),
                if (isReady)
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 6 : 4,
                      vertical: expanded ? 1.5 : 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.cyanEvo,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      item.availableOnBoard ? '可免费进化↑(场上)' : '可免费进化↑(预订)',
                      style: TextStyle(
                        fontSize: expanded ? 10.5 : 8.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.inkDark,
                        height: 1.05,
                      ),
                    ),
                  )
                else if (met)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MiniBallIcon.fromColor(
                        item.requiredColor,
                        size: expanded ? 14 : 11,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '已满(${item.currentCount}/${item.requiredCount})·待翻出',
                        style: TextStyle(
                          fontSize: expanded ? 11 : 9,
                          fontWeight: FontWeight.w800,
                          color: AppPalette.emerald,
                          height: 1.05,
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '差${item.missingCount}张',
                        style: TextStyle(
                          fontSize: expanded ? 12 : 9.5,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.gold,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(width: 3),
                      MiniBallIcon.fromColor(
                        item.requiredColor,
                        size: expanded ? 14.5 : 11.5,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${item.currentCount}/${item.requiredCount}',
                        style: TextStyle(
                          fontSize: expanded ? 11 : 8.5,
                          color: AppPalette.textSecondary,
                          height: 1.05,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
