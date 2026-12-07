// Top opponent HUD bar in cohesive GBA/Retro trainer plate styling.
import 'package:material_ui/material_ui.dart';

import '../../engine/engine.dart';
import '../../state/game_session.dart';
import '../animations/table_fx_overlay.dart';
import '../theme.dart';
import 'pixel_frame.dart';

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
  final bool showUtilityColumn;
  final bool largeLayout;

  const OpponentTopBar({
    super.key,
    required this.controller,
    required this.onTapPlayer,
    required this.onOpenMenu,
    this.videoBuilder,
    this.anchors,
    this.showUtilityColumn = true,
    this.largeLayout = false,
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
      height: largeLayout ? 92 : 74,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < opponentIndices.length; i++) ...[
                  if (i > 0) SizedBox(width: largeLayout ? 7 : 5),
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
                        largeLayout: largeLayout,
                        onTap: () => onTapPlayer(opponentIndices[i]),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (showUtilityColumn) ...[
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
                        tooltip:
                            controller.localCameraOn ? '关闭摄像头' : '开启摄像头',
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
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: 32,
            child: PixelBevelBox(
              fill: active
                  ? activeColor.withValues(alpha: 0.24)
                  : AppPalette.surfaceElevated,
              fillBottom: active
                  ? activeColor.withValues(alpha: 0.14)
                  : AppPalette.surface,
              borderColor: active ? activeColor : AppPalette.borderMuted,
              borderWidth: active ? 1.5 : 1.3,
              notch: 2.0,
              shadowY: 1.5,
              child: Center(
                child: Icon(
                  icon,
                  size: 17,
                  color: active ? activeColor : AppPalette.textPrimary,
                ),
              ),
            ),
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
  final bool largeLayout;
  final VoidCallback onTap;

  const _OpponentMiniCard({
    required this.player,
    required this.playerIndex,
    required this.isActiveTurn,
    required this.media,
    required this.videoWidget,
    required this.largeLayout,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final speaking = media?.speaking ?? false;
    final disconnected = media != null && !media!.connected && !player.isAI;
    final avatarSz = largeLayout
        ? (videoWidget != null ? 38.0 : 30.0)
        : (videoWidget != null ? 28.0 : 22.0);

    // Three-tier border discipline: quiet dark-moss structural border when idle,
    // warm gold strictly for active turn (speaking indicator lives on the avatar badge!).
    return GestureDetector(
      onTap: onTap,
      child: PixelBevelBox(
        fill: isActiveTurn
            ? AppPalette.surfaceElevated
            : AppPalette.surface.withValues(alpha: 0.92),
        fillBottom: isActiveTurn ? AppPalette.surface : AppPalette.bgMid,
        borderColor: isActiveTurn ? AppPalette.gold : AppPalette.borderMuted,
        borderWidth: isActiveTurn ? 1.9 : 1.3,
        notch: largeLayout ? 3.0 : 2.0,
        shadowY: largeLayout ? 2.5 : 2.0,
        outerGlow: isActiveTurn ? AppPalette.gold : null,
        padding: EdgeInsets.symmetric(
          horizontal: largeLayout ? 8 : 5,
          vertical: largeLayout ? 6.5 : 4.5,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                // Avatar or live camera bubble (speaking emerald halo stays strictly here!).
                Container(
                  width: avatarSz,
                  height: avatarSz,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppPalette.bgDeep,
                    border: Border.all(
                      color: speaking
                          ? AppPalette.emerald
                          : isActiveTurn
                              ? AppPalette.gold
                              : AppPalette.borderMuted,
                      width: (speaking || isActiveTurn) ? 1.8 : 1.2,
                    ),
                  ),
                  child: ClipOval(
                    child: videoWidget ??
                        Center(
                          child: Icon(
                            speaking
                                ? Icons.mic
                                : player.isAI
                                    ? Icons.smart_toy_rounded
                                    : disconnected
                                        ? Icons.wifi_off_rounded
                                        : Icons.person_rounded,
                            size: largeLayout ? 17 : 13,
                            color: speaking
                                ? AppPalette.emerald
                                : disconnected
                                    ? Colors.redAccent
                                    : isActiveTurn
                                        ? AppPalette.gold
                                        : AppPalette.textSecondary,
                          ),
                        ),
                  ),
                ),
                SizedBox(width: largeLayout ? 6 : 3.5),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isActiveTurn)
                            Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: Text(
                                '▶',
                                style: TextStyle(
                                  fontSize: largeLayout ? 10 : 8.5,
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
                                fontSize: largeLayout ? 13 : 10.5,
                                fontWeight: FontWeight.w800,
                                color: isActiveTurn
                                    ? AppPalette.goldBright
                                    : AppPalette.textPrimary,
                                height: 1.1,
                                shadows: const [AppPalette.pixelTextShadow],
                              ),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: largeLayout ? 3 : 1.5),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '球${player.tokens.total} 订${player.reserved.length} 进${player.evolved.length}',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: largeLayout ? 11.2 : 9.6,
                            fontWeight: FontWeight.w700,
                            color: (player.tokens.total >= 8 ||
                                    player.reserved.isNotEmpty)
                                ? const Color(0xFFF7E7AE)
                                : const Color(0xFFD5E7DD),
                            height: 1.05,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 3),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: largeLayout ? 7 : 4.5,
                    vertical: largeLayout ? 3.5 : 2,
                  ),
                  decoration: BoxDecoration(
                    color: player.points >= winThreshold - 3
                        ? AppPalette.gold.withValues(alpha: 0.24)
                        : AppPalette.bgDeep.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(
                      color: player.points >= winThreshold - 3
                          ? AppPalette.gold
                          : AppPalette.borderMuted,
                      width: 1.0,
                    ),
                  ),
                  child: Text(
                    '${player.points}',
                    style: TextStyle(
                      fontSize: largeLayout ? 15.5 : 12.5,
                      fontWeight: FontWeight.w900,
                      color: player.points >= winThreshold - 3
                          ? AppPalette.goldBright
                          : AppPalette.cardFace,
                      height: 1,
                      shadows: const [AppPalette.pixelTextShadow],
                    ),
                  ),
                ),
              ],
            ),
            // 5-color permanent bonus gleaming pixel mini-gem row.
            Row(
              children: [
                for (var i = 0; i < colorOrder.length; i++) ...[
                  if (i > 0) SizedBox(width: largeLayout ? 3.5 : 2),
                  Expanded(
                    child: _MiniBonusDot(
                      color: colorOrder[i],
                      count: player.bonuses[colorOrder[i]],
                      height: largeLayout ? 19 : 14,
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
  final double height;

  const _MiniBonusDot({
    required this.color,
    required this.count,
    this.height = 14,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfColor(color);
    final active = count > 0;
    final isBlack = color == BallColor.black;
    final fillColor = active
        ? (isBlack ? const Color(0xFF333D4C) : vis.primary)
        : const Color(0xFF12251F);
    // Cool steel-silver trim on Obsidian Black (decoupled from Yellow/Gold!).
    final borderColor = active
        ? (isBlack ? const Color(0xFF8B9BB2) : AppPalette.borderPixel)
        : const Color(0xFF28473D);
    final topGleam = isBlack
        ? const Color(0xFFCBD5E1)
        : vis.light.withValues(alpha: 0.72);
    return Container(
      width: 17,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: borderColor,
          width: active ? 1.0 : 0.75,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (active)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: ColoredBox(
                color: topGleam,
                child: const SizedBox(height: 2.0),
              ),
            ),
          Text(
            '$count',
            style: TextStyle(
              fontSize: height >= 18 ? 11.5 : 9.5,
              fontWeight: FontWeight.w900,
              color: active ? vis.onColor : Colors.white30,
              height: 1,
              shadows: active && vis.onColor == Colors.white
                  ? const [AppPalette.pixelTextShadow]
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
