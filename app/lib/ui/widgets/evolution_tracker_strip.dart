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
  final void Function(EvolutionProgressItem item) onTapItem;

  const EvolutionTrackerStrip({
    super.key,
    required this.items,
    required this.onTapItem,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Container(
        key: const Key('evo_tracker_empty'),
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.65),
          borderColor: AppPalette.borderSubtle,
          borderWidth: 1.1,
          radius: 6,
          hardShadowOffset: 1.5,
        ),
        child: const Row(
          children: [
            Icon(Icons.auto_awesome, size: 13, color: AppPalette.textSecondary),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                '进化追踪 · 暂无可进化宝可梦（满阶与不可进化卡不显示）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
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
      padding: const EdgeInsets.fromLTRB(7, 4, 7, 4),
      decoration: retroPanelDecoration(
        color: AppPalette.bgMid.withValues(alpha: 0.92),
        borderColor: readyCount > 0
            ? AppPalette.cyanEvo
            : AppPalette.borderSubtle,
        borderWidth: readyCount > 0 ? 1.6 : 1.2,
        radius: 7,
        glowColor: readyCount > 0 ? AppPalette.cyanEvo : null,
        hardShadowOffset: 1.8,
      ),
      child: Row(
        children: [
          // Left vertical compact header pill.
          Container(
            width: 34,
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
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    color: readyCount > 0
                        ? AppPalette.cyanEvo
                        : AppPalette.gold,
                    height: 1.05,
                  ),
                ),
                Text(
                  '${items.length}只',
                  style: const TextStyle(
                    fontSize: 8.5,
                    color: AppPalette.textSecondary,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          // Scrollable horizontal Pokédex evolution progress chips.
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, idx) => _EvoChip(
                item: items[idx],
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
  final VoidCallback onTap;

  const _EvoChip({required this.item, required this.onTap});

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
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: borderColor,
            width: isReady ? 1.6 : 1.1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PokemonSprite(
              dexId: item.ownedCard.dexId,
              nameZh: item.ownedCard.nameZh,
              accentColor: item.ownedCard.bonus,
              size: 26,
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '→',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.gold,
                ),
              ),
            ),
            PokemonSprite(
              dexId: item.targetSample.dexId,
              nameZh: item.targetSample.nameZh,
              accentColor: item.targetSample.bonus,
              size: 28,
            ),
            const SizedBox(width: 5),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.targetSample.nameZh,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppPalette.textPrimary,
                        height: 1.05,
                      ),
                    ),
                    if (item.targetSample.points > 0) ...[
                      const SizedBox(width: 3),
                      Text(
                        '${item.targetSample.points}分',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.gold,
                          height: 1.05,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2.5),
                if (isReady)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.cyanEvo,
                      borderRadius: BorderRadius.circular(3.5),
                    ),
                    child: Text(
                      item.availableOnBoard ? '可免费进化↑(场上)' : '可免费进化↑(预订)',
                      style: const TextStyle(
                        fontSize: 8.5,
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
                      MiniBallIcon.fromColor(item.requiredColor, size: 11),
                      const SizedBox(width: 3),
                      Text(
                        '已满(${item.currentCount}/${item.requiredCount})·待翻出',
                        style: const TextStyle(
                          fontSize: 9,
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
                        style: const TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.gold,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(width: 2.5),
                      MiniBallIcon.fromColor(item.requiredColor, size: 11.5),
                      const SizedBox(width: 2.5),
                      Text(
                        '${item.currentCount}/${item.requiredCount}',
                        style: const TextStyle(
                          fontSize: 8.5,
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
