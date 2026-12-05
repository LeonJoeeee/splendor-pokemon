// Top opponent HUD bar in cohesive GBA/Retro trainer plate styling.
import 'package:material_ui/material_ui.dart';

import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../animations/table_fx_overlay.dart';
import '../theme.dart';

typedef VideoBubbleBuilder = Widget? Function(
  BuildContext context,
  int playerIndex,
  bool enlarged,
);

class OpponentTopBar extends StatelessWidget {
  final GameSessionController controller;
  final void Function(int playerIndex) onTapPlayer;
  final VoidCallback onOpenMenu;
  final VideoBubbleBuilder? videoBuilder;
  final TableAnchorRegistry? anchors;

  const OpponentTopBar({
    super.key,
    required this.controller,
    required this.onTapPlayer,
    required this.onOpenMenu,
    this.videoBuilder,
    this.anchors,
  });

  @override
  Widget build(BuildContext context) {
    final game = controller.game;
    final viewer = controller.viewerIndex;
    final opponentIndices = <int>[
      for (var i = 0; i < game.players.length; i++)
        if (i != viewer) i,
    ];

    return SizedBox(
      height: 74,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < opponentIndices.length; i++) ...[
                  if (i > 0) const SizedBox(width: 5),
                  Expanded(
                    child: KeyedSubtree(
                      key: anchors?.keyFor('player_${opponentIndices[i]}'),
                      child: _OpponentMiniCard(
                        player: game.players[opponentIndices[i]],
                        playerIndex: opponentIndices[i],
                        isActiveTurn: !game.isGameOver &&
                            game.currentPlayerIndex == opponentIndices[i],
                        media: controller.seatMedia[opponentIndices[i]],
                        videoWidget: videoBuilder?.call(
                          context,
                          opponentIndices[i],
                          false,
                        ),
                        onTap: () => onTapPlayer(opponentIndices[i]),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 5),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (controller.hasMediaControls)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _MiniIconBtn(
                      icon: controller.localMicMuted
                          ? Icons.mic_off
                          : Icons.mic,
                      active: !controller.localMicMuted,
                      activeColor: AppPalette.emerald,
                      tooltip: controller.localMicMuted ? '开启麦克风' : '静音',
                      onTap: controller.toggleMic,
                    ),
                    const SizedBox(width: 4),
                    _MiniIconBtn(
                      icon: controller.localCameraOn
                          ? Icons.videocam
                          : Icons.videocam_off,
                      active: controller.localCameraOn,
                      activeColor: AppPalette.cyanEvo,
                      tooltip: controller.localCameraOn ? '关闭摄像头' : '开启摄像头',
                      onTap: controller.toggleCamera,
                    ),
                  ],
                ),
              if (controller.hasMediaControls) const SizedBox(height: 4),
              _MiniIconBtn(
                icon: Icons.menu_rounded,
                active: false,
                activeColor: AppPalette.gold,
                tooltip: '菜单与规则',
                onTap: onOpenMenu,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniIconBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final String tooltip;
  final VoidCallback onTap;

  const _MiniIconBtn({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: 32,
          height: 32,
          decoration: retroPanelDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.22)
                : AppPalette.surface,
            borderColor: active ? activeColor : AppPalette.borderSubtle,
            borderWidth: active ? 1.5 : 1.2,
            radius: 7,
            hardShadowOffset: 1.5,
          ),
          child: Icon(
            icon,
            size: 17,
            color: active ? activeColor : AppPalette.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _OpponentMiniCard extends StatelessWidget {
  final PlayerState player;
  final int playerIndex;
  final bool isActiveTurn;
  final SeatMediaStatus? media;
  final Widget? videoWidget;
  final VoidCallback onTap;

  const _OpponentMiniCard({
    required this.player,
    required this.playerIndex,
    required this.isActiveTurn,
    required this.media,
    required this.videoWidget,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final speaking = media?.speaking ?? false;
    final disconnected = media != null && !media!.connected && !player.isAI;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4.5),
        decoration: retroPanelDecoration(
          color: isActiveTurn
              ? AppPalette.surfaceElevated
              : AppPalette.surface.withValues(alpha: 0.90),
          borderColor: speaking
              ? AppPalette.emerald
              : isActiveTurn
                  ? AppPalette.gold
                  : AppPalette.borderSubtle,
          borderWidth: (speaking || isActiveTurn) ? 2.0 : 1.2,
          radius: 7,
          glowColor: speaking
              ? AppPalette.emerald
              : isActiveTurn
                  ? AppPalette.gold
                  : null,
          hardShadowOffset: 2.0,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                // Avatar or live camera bubble.
                Container(
                  width: videoWidget != null ? 28 : 22,
                  height: videoWidget != null ? 28 : 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppPalette.bgDeep,
                    border: Border.all(
                      color: speaking
                          ? AppPalette.emerald
                          : isActiveTurn
                              ? AppPalette.gold
                              : AppPalette.borderSubtle,
                      width: (speaking || isActiveTurn) ? 1.8 : 1.2,
                    ),
                  ),
                  child: ClipOval(
                    child: videoWidget ??
                        Center(
                          child: Icon(
                            player.isAI
                                ? Icons.smart_toy_rounded
                                : disconnected
                                    ? Icons.wifi_off_rounded
                                    : Icons.person_rounded,
                            size: 13,
                            color: disconnected
                                ? Colors.redAccent
                                : isActiveTurn
                                    ? AppPalette.gold
                                    : AppPalette.textSecondary,
                          ),
                        ),
                  ),
                ),
                const SizedBox(width: 3.5),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isActiveTurn)
                            const Padding(
                              padding: EdgeInsets.only(right: 2),
                              child: Text(
                                '▶',
                                style: TextStyle(
                                  fontSize: 8.5,
                                  color: AppPalette.gold,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          Expanded(
                            child: Text(
                              player.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: isActiveTurn
                                    ? AppPalette.gold
                                    : AppPalette.textPrimary,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 1.5),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '球${player.tokens.total} 订${player.reserved.length} 进${player.evolved.length}',
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 8.5,
                            color: AppPalette.textSecondary,
                            height: 1.05,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 2),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4.5, vertical: 2),
                  decoration: BoxDecoration(
                    color: player.points >= winThreshold - 3
                        ? AppPalette.gold.withValues(alpha: 0.24)
                        : AppPalette.bgDeep.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: player.points >= winThreshold - 3
                          ? AppPalette.gold
                          : AppPalette.borderSubtle,
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    '${player.points}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w900,
                      color: player.points >= winThreshold - 3
                          ? AppPalette.gold
                          : AppPalette.cardFace,
                      height: 1,
                    ),
                  ),
                ),
              ],
            ),
            // 5-color permanent bonus mini-row.
            Row(
              children: [
                for (var i = 0; i < colorOrder.length; i++) ...[
                  if (i > 0) const SizedBox(width: 2),
                  Expanded(
                    child: _MiniBonusDot(
                      color: colorOrder[i],
                      count: player.bonuses[colorOrder[i]],
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniBonusDot extends StatelessWidget {
  final BallColor color;
  final int count;

  const _MiniBonusDot({required this.color, required this.count});

  @override
  Widget build(BuildContext context) {
    final vis = visualOfColor(color);
    final active = count > 0;
    return Container(
      width: 17,
      height: 14,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? vis.primary : vis.primary.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(3.5),
        border: Border.all(
          color: active ? AppPalette.borderPixel : Colors.white12,
          width: 0.7,
        ),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w800,
          color: active ? vis.onColor : Colors.white38,
          height: 1,
        ),
      ),
    );
  }
}
