// Horizontally Scrollable Adaptive Pokédex Evolution Matrix!
// Shows up to 6 evolvable Pokémon simultaneously in a 1-to-2-row grid (2x3 on
// standard/tall screens, 1x3 on compact heights), and smoothly scrolls
// horizontally when more evolvable Pokémon are owned — eliminating extra modal
// expansion sheets while preserving natural reading order for top priorities:
// - Tier 0 (cyan): Ready right now (discounts met + target on board/reserved).
// - Tier 1 (gold): Target already on board/reserved, missing only 1-2 discounts.
// - Tier 2 (emerald): Discounts met, waiting for target to flip from deck.
// - Tier 3 (neutral): Still collecting discounts or distant targets.
// - Displays NET VP gain (`effectiveTargetPoints - fromCard.points`, e.g. `+2分`).
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'card_helpers.dart';
import 'pixel_frame.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

class EvolutionTrackerStrip extends StatefulWidget {
  final List<EvolutionProgressItem> items;
  final bool expanded;
  final int maxRows;
  final void Function(EvolutionProgressItem item) onTapItem;

  const EvolutionTrackerStrip({
    super.key,
    required this.items,
    this.expanded = false,
    this.maxRows = 2,
    required this.onTapItem,
  });

  @override
  State<EvolutionTrackerStrip> createState() => _EvolutionTrackerStripState();
}

class _EvolutionTrackerStripState extends State<EvolutionTrackerStrip> {
  final ScrollController _scrollCtrl = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_syncScrollHints);
    _scheduleScrollHintSync();
  }

  @override
  void didUpdateWidget(covariant EvolutionTrackerStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length ||
        oldWidget.maxRows != widget.maxRows ||
        oldWidget.expanded != widget.expanded) {
      _scheduleScrollHintSync();
    }
  }

  @override
  void dispose() {
    _scrollCtrl
      ..removeListener(_syncScrollHints)
      ..dispose();
    super.dispose();
  }

  void _scheduleScrollHintSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncScrollHints();
    });
  }

  void _syncScrollHints() {
    if (!mounted) return;
    if (!_scrollCtrl.hasClients || !_scrollCtrl.position.hasContentDimensions) {
      if (_canScrollLeft || _canScrollRight) {
        setState(() {
          _canScrollLeft = false;
          _canScrollRight = false;
        });
      }
      return;
    }
    final pos = _scrollCtrl.position;
    final left = pos.pixels > 2.0;
    final right = pos.pixels < (pos.maxScrollExtent - 2.0);
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _scrollStep({required bool forward, required double stepWidth}) {
    if (!_scrollCtrl.hasClients || !_scrollCtrl.position.hasContentDimensions) {
      return;
    }
    final pos = _scrollCtrl.position;
    final target = forward
        ? (pos.pixels + stepWidth).clamp(0.0, pos.maxScrollExtent)
        : 0.0;
    _scrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final expanded = widget.expanded;

    if (items.isEmpty) {
      return Container(
        key: const Key('evo_tracker_empty'),
        height: expanded ? 32 : 22,
        padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 8),
        decoration: retroPanelDecoration(
          color: AppPalette.surface.withValues(alpha: 0.65),
          borderColor: AppPalette.borderSubtle,
          borderWidth: 1.0,
          radius: expanded ? 5 : 4,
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
    final almostReadyCount = items.where((e) => e.isAlmostReady).length;
    final safeMaxRows = math.max(1, math.min(2, widget.maxRows));
    final effectiveRows =
        (safeMaxRows == 2 && items.length >= 4) ? 2 : 1;
    final visibleCols = effectiveRows == 2
        ? (items.length == 4 ? 2 : 3)
        : (items.length <= 2 ? 2 : 3);
    final visibleCapacity = visibleCols * effectiveRows;
    final isScrollable = items.length > visibleCapacity;
    final overflowCount = math.max(0, items.length - visibleCapacity);
    final columns = packEvolutionColumns(
      items,
      rows: effectiveRows,
      visibleCols: visibleCols,
    );

    final cellH = expanded ? 50.0 : 38.0;
    final rowGap = expanded ? 5.0 : 4.0;
    final gapW = expanded ? 6.0 : 4.0;
    final gridH = cellH * effectiveRows + rowGap * (effectiveRows - 1);

    final hasScrollMetrics =
        _scrollCtrl.hasClients && _scrollCtrl.position.hasContentDimensions;
    final showRightCue =
        isScrollable && (hasScrollMetrics ? _canScrollRight : true);
    final showLeftCue =
        isScrollable && (hasScrollMetrics ? _canScrollLeft : false);

    // Three-tier border discipline: quiet dark-moss container border when passive;
    // subtle cyan trim ONLY when a free evolution is ready now (letting the inner
    // readyNow cell remain the unmistakable primary focal point!).
    final panelBorderColor = readyCount > 0
        ? AppPalette.cyanEvo.withValues(alpha: 0.85)
        : AppPalette.borderMuted;

    return PixelBevelBox(
      key: const Key('evo_tracker_strip'),
      fill: const Color(0xFF0E2324),
      fillBottom: const Color(0xFF0A191A),
      borderColor: panelBorderColor,
      borderWidth: readyCount > 0 ? 1.6 : 1.3,
      notch: expanded ? 3.0 : 2.2,
      shadowY: expanded ? 2.2 : 1.5,
      padding: EdgeInsets.fromLTRB(
        expanded ? 9 : 6,
        expanded ? 6 : 4,
        expanded ? 9 : 6,
        expanded ? 7 : 5,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Compact matrix header with priority summary & horizontal-swipe cue.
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
                const SizedBox(width: 5),
                Flexible(
                  child: Container(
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: expanded ? 10 : 8.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.inkDark,
                        height: 1.05,
                      ),
                    ),
                  ),
                ),
              ] else if (almostReadyCount > 0) ...[
                const SizedBox(width: 5),
                Flexible(
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 6 : 4.5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.gold.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: AppPalette.gold.withValues(alpha: 0.78),
                        width: 0.9,
                      ),
                    ),
                    child: Text(
                      '$almostReadyCount只差1-2球',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: expanded ? 10 : 8.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.gold,
                        height: 1.05,
                      ),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (isScrollable)
                GestureDetector(
                  key: const Key('evo_tracker_scroll_hint'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _scrollStep(
                    forward: showRightCue,
                    stepWidth: expanded ? 156.0 : 124.0,
                  ),
                  child: Container(
                    constraints: BoxConstraints(minHeight: expanded ? 22 : 18),
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 7 : 5,
                      vertical: expanded ? 2 : 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: AppPalette.surface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: AppPalette.gold.withValues(alpha: 0.72),
                        width: 0.95,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!showRightCue && showLeftCue)
                          Icon(
                            Icons.chevron_left_rounded,
                            size: expanded ? 13 : 11,
                            color: AppPalette.gold,
                          ),
                        Text(
                          showRightCue
                              ? '右滑 +$overflowCount只'
                              : '回左侧',
                          style: TextStyle(
                            fontSize: expanded ? 10 : 8.5,
                            fontWeight: FontWeight.w800,
                            color: AppPalette.gold,
                            height: 1.05,
                          ),
                        ),
                        if (showRightCue)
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

          // Adaptive 1-to-2-row matrix: exact fit when <= capacity, horizontal
          // scroll with subtle next-column peek when overflow items exist.
          LayoutBuilder(
            builder: (context, gridBox) {
              final maxW = gridBox.maxWidth;
              if (!isScrollable) {
                final cellW = (maxW - gapW * (visibleCols - 1)) / visibleCols;
                final compactSingleSprite = cellW < 132.0;
                return Row(
                  children: [
                    for (var c = 0; c < visibleCols; c++) ...[
                      if (c > 0) SizedBox(width: gapW),
                      Expanded(
                        child: _buildColumnStack(
                          col: c < columns.length ? columns[c] : const [null],
                          effectiveRows: effectiveRows,
                          cellH: cellH,
                          rowGap: rowGap,
                          cellW: cellW,
                          expanded: expanded,
                          denseThreeCol: visibleCols == 3,
                          compactSingleSprite: compactSingleSprite,
                        ),
                      ),
                    ],
                  ],
                );
              }

              final peekW = expanded ? 22.0 : 14.0;
              final cellW = math.max(
                88.0,
                (maxW - peekW - gapW * visibleCols) / visibleCols,
              );
              final compactSingleSprite = cellW < 132.0;
              final fadeColor = AppPalette.bgMid;

              return SizedBox(
                height: gridH,
                child: Stack(
                  children: [
                    NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        _syncScrollHints();
                        return false;
                      },
                      child: ListView.separated(
                        key: const Key('evo_tracker_scroll'),
                        controller: _scrollCtrl,
                        scrollDirection: Axis.horizontal,
                        physics: const ClampingScrollPhysics(),
                        itemCount: columns.length,
                        separatorBuilder: (_, _) => SizedBox(width: gapW),
                        itemBuilder: (_, colIdx) => SizedBox(
                          width: cellW,
                          child: _buildColumnStack(
                            col: columns[colIdx],
                            effectiveRows: effectiveRows,
                            cellH: cellH,
                            rowGap: rowGap,
                            cellW: cellW,
                            expanded: expanded,
                            denseThreeCol: visibleCols == 3,
                            compactSingleSprite: compactSingleSprite,
                          ),
                        ),
                      ),
                    ),
                    if (showLeftCue)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: expanded ? 14 : 10,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: [
                                  fadeColor.withValues(alpha: 0.90),
                                  fadeColor.withValues(alpha: 0.0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (showRightCue)
                      Positioned(
                        right: 0,
                        top: 0,
                        bottom: 0,
                        width: expanded ? 16 : 11,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerRight,
                                end: Alignment.centerLeft,
                                colors: [
                                  fadeColor.withValues(alpha: 0.92),
                                  fadeColor.withValues(alpha: 0.0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildColumnStack({
    required List<EvolutionProgressItem?> col,
    required int effectiveRows,
    required double cellH,
    required double rowGap,
    required double cellW,
    required bool expanded,
    required bool denseThreeCol,
    required bool compactSingleSprite,
  }) {
    if (effectiveRows == 1) {
      final item = col.isNotEmpty ? col[0] : null;
      return item != null
          ? _EvoMatrixCell(
              item: item,
              cellH: cellH,
              cellW: cellW,
              expanded: expanded,
              denseThreeCol: denseThreeCol,
              compactSingleSprite: compactSingleSprite,
              onTap: () => widget.onTapItem(item),
            )
          : SizedBox(height: cellH);
    }

    final topItem = col.isNotEmpty ? col[0] : null;
    final bottomItem = col.length > 1 ? col[1] : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (topItem != null)
          _EvoMatrixCell(
            item: topItem,
            cellH: cellH,
            cellW: cellW,
            expanded: expanded,
            denseThreeCol: denseThreeCol,
            compactSingleSprite: compactSingleSprite,
            onTap: () => widget.onTapItem(topItem),
          )
        else
          SizedBox(height: cellH),
        SizedBox(height: rowGap),
        if (bottomItem != null)
          _EvoMatrixCell(
            item: bottomItem,
            cellH: cellH,
            cellW: cellW,
            expanded: expanded,
            denseThreeCol: denseThreeCol,
            compactSingleSprite: compactSingleSprite,
            onTap: () => widget.onTapItem(bottomItem),
          )
        else
          SizedBox(height: cellH),
      ],
    );
  }
}

class _EvoMatrixCell extends StatelessWidget {
  final EvolutionProgressItem item;
  final double cellH;
  final double cellW;
  final bool expanded;
  final bool denseThreeCol;
  final bool compactSingleSprite;
  final VoidCallback onTap;

  const _EvoMatrixCell({
    required this.item,
    required this.cellH,
    required this.cellW,
    required this.expanded,
    required this.denseThreeCol,
    this.compactSingleSprite = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isReady = item.readyNow;
    final isAlmost = item.isAlmostReady;
    final met = item.bonusesMet;
    final hasTarget = item.hasAvailableTarget;
    final locShort = item.availableOnBoard ? '场上' : '预订';
    final netGain = item.netVpGain;

    final borderColor = isReady
        ? AppPalette.cyanEvo
        : isAlmost
            ? AppPalette.gold.withValues(alpha: 0.85)
            : met
                ? AppPalette.emerald.withValues(alpha: 0.65)
                : AppPalette.borderSubtle;
    final borderW = isReady ? 1.7 : (isAlmost ? 1.35 : 1.0);
    final bgColor = isReady
        ? const Color(0xFF103E4C)
        : isAlmost
            ? const Color(0xFF2B2A16)
            : met
                ? const Color(0xFF14362C)
                : AppPalette.surface;

    final fromSz = expanded
        ? (denseThreeCol ? 24.0 : 30.0)
        : (denseThreeCol ? 19.0 : 23.0);
    final toSz = expanded
        ? (denseThreeCol ? 28.0 : 34.0)
        : (denseThreeCol ? 22.0 : 26.0);
    final singleSpriteSz = cellW < 110.0 ? 26.0 : 29.0;

    return GestureDetector(
      key: Key('evo_track_${item.ownedCard.id}'),
      onTap: onTap,
      child: SizedBox(
        height: cellH,
        child: PixelBevelBox(
          fill: bgColor,
          borderColor: borderColor,
          borderWidth: borderW,
          notch: 2.0,
          shadowY: 1.4,
          padding: EdgeInsets.symmetric(
            horizontal: expanded ? (denseThreeCol ? 6 : 8) : (denseThreeCol ? 4 : 6),
            vertical: expanded ? 4 : 2.5,
          ),
          child: Row(
          children: [
            if (compactSingleSprite)
              PokemonSprite(
                dexId: item.targetSample.dexId,
                nameZh: item.targetSample.nameZh,
                accentColor: item.targetSample.bonus,
                size: singleSpriteSz,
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
                              '进化↑ $locShort',
                              style: TextStyle(
                                fontSize: expanded ? 10 : 8.5,
                                fontWeight: FontWeight.w900,
                                color: AppPalette.inkDark,
                                height: 1.05,
                              ),
                            ),
                          )
                        : isAlmost
                            ? Row(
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
                                  const SizedBox(width: 3),
                                  Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: expanded ? 4 : 3,
                                      vertical: 0.6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppPalette.gold
                                          .withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(3),
                                      border: Border.all(
                                        color: AppPalette.gold
                                            .withValues(alpha: 0.72),
                                        width: 0.75,
                                      ),
                                    ),
                                    child: Text(
                                      locShort,
                                      style: TextStyle(
                                        fontSize: expanded ? 9.5 : 8,
                                        fontWeight: FontWeight.w900,
                                        color: AppPalette.gold,
                                        height: 1.05,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : met
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.check_rounded,
                                        size: expanded ? 12.0 : 9.5,
                                        color: AppPalette.emerald,
                                      ),
                                      const SizedBox(width: 2),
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
                                      if (hasTarget) ...[
                                        const SizedBox(width: 2.5),
                                        Text(
                                          locShort,
                                          style: TextStyle(
                                            fontSize: expanded ? 9.5 : 8,
                                            fontWeight: FontWeight.w800,
                                            color: const Color(0xFFC9DED3),
                                            height: 1.05,
                                          ),
                                        ),
                                      ] else if (!compactSingleSprite) ...[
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
      ),
    );
  }
}
