// Bottom drawers for Reserved cards, Trainer Team, Opponent Inspector, and Quick Rules.
import 'package:material_ui/material_ui.dart';

import '../../engine/engine.dart';
import '../theme.dart';
import 'card_helpers.dart';
import 'card_tile.dart';
import 'pokeball_widget.dart';
import 'pokemon_sprite.dart';

Future<void> showReservedSheet({
  required BuildContext context,
  required PlayerState player,
  required bool canActNow,
  Set<String> evolutionTargetIds = const {},
  Map<String, String> evolutionBadgeLabels = const {},
  required void Function(CardDef card) onTapCard,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.bookmark_rounded,
                    color: AppPalette.legendaryAccent),
                const SizedBox(width: 8),
                Text(
                  '我的预订区（${player.reserved.length}/$maxReserved）',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (player.reserved.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  '暂无预订卡牌。\n点击展示区普通卡或左侧牌库堆即可预订，并获赠 1 颗大师球。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppPalette.textSecondary),
                ),
              )
            else
              SizedBox(
                height: 158,
                child: Row(
                  children: [
                    for (var i = 0; i < player.reserved.length; i++) ...[
                      if (i > 0) const SizedBox(width: 10),
                      Expanded(
                        child: BoardCardTile(
                          card: player.reserved[i],
                          affordable: canActNow &&
                              canAfford(player, player.reserved[i]),
                          buyStatus: canActNow
                              ? evaluateCardBuyStatus(player, player.reserved[i])
                              : CardBuyStatus.unavailable,
                          isEvolutionTarget:
                              evolutionBadgeLabels.containsKey(player.reserved[i].id) ||
                                  evolutionTargetIds.contains(player.reserved[i].id),
                          evolutionBadgeText:
                              evolutionBadgeLabels[player.reserved[i].id],
                          viewerBonuses: player.bonuses,
                          onTap: () {
                            Navigator.of(ctx).pop();
                            onTapCard(player.reserved[i]);
                          },
                        ),
                      ),
                    ],
                    for (var i = player.reserved.length; i < 3; i++) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: AppPalette.borderSubtle),
                          ),
                          alignment: Alignment.center,
                          child: const Text(
                            '空位',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white30,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showPlayerInspectorSheet({
  required BuildContext context,
  required PlayerState player,
  required bool isSelf,
  Widget? enlargedVideo,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.88,
      builder: (_, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
        children: [
          Row(
            children: [
              Text(
                isSelf ? '我的宝可梦队伍' : '${player.name} 的训练家面板',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppPalette.gold.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: AppPalette.gold.withValues(alpha: 0.65),
                  ),
                ),
                child: Text(
                  '${player.points} 分 · 已进化 ${player.evolved.length}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.gold,
                  ),
                ),
              ),
            ],
          ),
          if (enlargedVideo != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: enlargedVideo,
              ),
            ),
          ],
          const SizedBox(height: 12),
          // Hand tokens + bonuses summary.
          Container(
            padding: const EdgeInsets.all(10),
            decoration: retroPanelDecoration(
              color: AppPalette.surface,
              radius: 8,
              hardShadowOffset: 1.5,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (final t in payableOrder)
                  Column(
                    children: [
                      PokeBallOrb(token: t, size: 32, count: player.tokens[t]),
                      const SizedBox(height: 4),
                      Text(
                        t.asBallColor != null
                            ? '加成+${player.bonuses[t.asBallColor!]}'
                            : '大师球',
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppPalette.textSecondary,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          if (!isSelf && player.reserved.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              '预订中（${player.reserved.length}/3）',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in player.reserved)
                  if (player.blindReservedIds.contains(c.id))
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: retroPanelDecoration(
                        color: AppPalette.bgMid,
                        radius: 7,
                        hardShadowOffset: 1,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock_outline_rounded,
                            size: 14,
                            color: AppPalette.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '第 ${c.stage} 阶暗牌',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Chip(
                      avatar: PokemonSprite(
                        dexId: c.dexId,
                        nameZh: c.nameZh,
                        accentColor: c.bonus,
                        size: 24,
                      ),
                      label: Text('${c.nameZh} (${c.points}分)'),
                    ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Text(
            '已收服宝可梦（${player.purchased.length}）',
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          if (player.purchased.isEmpty)
            const Text(
              '尚未收服任何宝可梦。',
              style: TextStyle(color: AppPalette.textSecondary),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in player.purchased)
                  _OwnedPokemonChip(player: player, card: c),
              ],
            ),
          if (player.evolved.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              '已进化归档（面朝下 ${player.evolved.length} 张 · 平局优先比较）',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppPalette.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final c in player.evolved)
                  Chip(
                    label: Text(
                      c.nameZh,
                      style: const TextStyle(fontSize: 11),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

class _OwnedPokemonChip extends StatelessWidget {
  final PlayerState player;
  final CardDef card;

  const _OwnedPokemonChip({required this.player, required this.card});

  @override
  Widget build(BuildContext context) {
    final evoReq = primaryEvolveRequirement(card);
    final evoTarget = speciesRepresentative(card.evolvesToSpeciesId);
    final met = card.canEvolve && player.bonuses.meets(card.evolveCost!);
    final cur = evoReq != null ? player.bonuses[evoReq.$1] : 0;
    final req = evoReq?.$2 ?? 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: retroPanelDecoration(
        color: AppPalette.surfaceElevated,
        borderColor: met ? AppPalette.cyanEvo : AppPalette.borderSubtle,
        borderWidth: met ? 1.5 : 1.1,
        radius: 7,
        hardShadowOffset: 1.5,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PokemonSprite(
            dexId: card.dexId,
            nameZh: card.nameZh,
            accentColor: card.bonus,
            size: 28,
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${card.nameZh}${card.points > 0 ? " ${card.points}分" : ""}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 5),
                  BonusBadge(
                    color: card.bonus,
                    amount: card.bonusAmount,
                    fontSize: 9,
                  ),
                ],
              ),
              if (evoReq != null && evoTarget != null) ...[
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '→ ${evoTarget.nameZh}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: met ? AppPalette.cyanEvo : AppPalette.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    MiniBallIcon.fromColor(evoReq.$1, size: 11),
                    const SizedBox(width: 2.5),
                    Text(
                      met ? '已满($cur/$req)↑' : '$cur/$req(差${req - cur})',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: met ? AppPalette.cyanEvo : AppPalette.gold,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showQuickRulesSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.45,
      maxChildSize: 0.9,
      builder: (_, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: const [
          Text(
            '《璀璨宝石：宝可梦》速查规则',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
          ),
          SizedBox(height: 12),
          _RuleBlock(
            title: '1. 胜利条件（18 分）',
            body: '首位达到 18 分触发最终轮，所有玩家补齐相同回合数后分高者胜。平局依次比较「已进化次数」→「拥有宝可梦总数」。',
          ),
          _RuleBlock(
            title: '2. 每回合四选一主动作',
            body: '• 取 3 颗不同色普通宝可梦球（不可直接拿大师球）；\n'
                '• 取 2 颗同色普通球（仅当该色库存 >= 4）；\n'
                '• 预订 1 张普通卡（上限 3 张，稀有/传说不可预订），同时获得 1 颗大师球；\n'
                '• 捕捉 1 张展示区或预订区的宝可梦卡（永久加成自动抵扣对应颜色，大师球可百搭补足缺口）。',
          ),
          _RuleBlock(
            title: '3. 手球上限（10 颗）',
            body: '主动作结束后若手中宝可梦球超过 10 颗，需自由选择弃回至 10 颗。',
          ),
          _RuleBlock(
            title: '4. 回合末免费进化（核心特色）',
            body: '每回合结束可免费进化至多 1 次！当你已拥有某只低阶宝可梦、永久加成满足其进化条件、且下一阶在展示区或你的预订区时，可不花任何球免费替换升级（低阶卡面朝下归档，不再计分但计入平局进化数）。',
          ),
          _RuleBlock(
            title: '5. 稀有与传说卡线',
            body: '成本必含 1 颗大师球代币（不可被加成抵扣），不可预订也不可进化，捕捉后直接提供 +2 永久加成（稀有 0 分 / 传说 2 分）。',
          ),
        ],
      ),
    ),
  );
}

class _RuleBlock extends StatelessWidget {
  final String title;
  final String body;
  const _RuleBlock({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: AppPalette.gold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            body,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: AppPalette.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
