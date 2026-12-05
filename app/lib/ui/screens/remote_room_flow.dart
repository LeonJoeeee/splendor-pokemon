// User-friendly remote 4G/5G room setup wizard (AppID configuration + one-tap
// WeChat invite sharing + live voice/camera room launch).
import 'package:material_ui/material_ui.dart';

import '../../audio/game_audio.dart';
import '../../net/agora_transport.dart';
import '../../net/invite_codec.dart';
import '../../net/protocol.dart';
import '../../net/room_host.dart';
import '../../state/multiplayer_controller.dart';
import '../../state/storage.dart';
import '../theme.dart';
import 'room_screens.dart';

/// Prompts for a free Shengwang/Agora Testing-Mode AppID when none is configured.
Future<String?> promptAgoraAppId(
  BuildContext context, {
  required AppSettings settings,
  required AppSettingsStore settingsStore,
}) async {
  if (InviteCodec.isValidAgoraAppId(settings.agoraAppId)) {
    return settings.agoraAppId.trim();
  }

  final ctrl = TextEditingController(text: settings.agoraAppId);
  String? errorText;

  final result = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) => SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '首次配置免费 4G/5G 语音视频通道',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppPalette.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppPalette.borderSubtle),
                ),
                child: const Text(
                  '只需房主配置一次（零自建服务器，国内三网 4G/5G 免翻墙直连）：\n'
                  '1. 打开声网控制台 console.shengwang.cn 免费注册（每月送 10,000 分钟）；\n'
                  '2. 新建项目时选择「调试模式（仅 AppID）」；\n'
                  '3. 复制 32 位 AppID 粘贴在下方。\n'
                  '提示：3 位好友无需注册，直接粘贴你的微信邀请口令即可自动接入！',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                decoration: InputDecoration(
                  labelText: '声网 32 位 AppID',
                  hintText: '例如 0123456789abcdef0123456789abcdef',
                  errorText: errorText,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () async {
                  final v = ctrl.text.trim();
                  if (!InviteCodec.isValidAgoraAppId(v)) {
                    setModalState(() => errorText = '请输入有效的 32 位十六进制 AppID');
                    return;
                  }
                  await settingsStore.save(settings.copyWith(agoraAppId: v));
                  if (!ctx.mounted) return;
                  Navigator.of(ctx).pop(v);
                },
                style: FilledButton.styleFrom(
                  backgroundColor: AppPalette.cyanEvo,
                  foregroundColor: const Color(0xFF0F172A),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text(
                  '保存并进入远程开房',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  ctrl.dispose();
  return result;
}

Future<void> launchRemoteHostRoom({
  required BuildContext context,
  required AppSettings settings,
  required AppSettingsStore settingsStore,
  required HostCheckpointStore checkpointStore,
  RoomHost? restoredHost,
}) async {
  final appId = await promptAgoraAppId(
    context,
    settings: settings,
    settingsStore: settingsStore,
  );
  if (appId == null || !context.mounted) {
    restoredHost?.dispose();
    return;
  }

  final roomCode = restoredHost?.roomCode ?? generateRoomCode();
  final host = restoredHost ??
      RoomHost(
        roomCode: roomCode,
        hostClientId: settings.deviceClientId,
        hostName: settings.playerName,
        hostRtcUid: agoraHostUid,
        checkpointStore: checkpointStore,
      );
  // Ensure cross-transport restore (e.g. LAN checkpoint -> Agora remote) binds host RTC UID.
  host.setHostRtcUid(agoraHostUid);

  late final MultiplayerRoomController ctrl;
  final session = AgoraRoomSession(
    appId: appId,
    roomCode: host.roomCode,
    isHost: true,
    seatsProvider: () => ctrl.seats,
    playerSeatsProvider: () => ctrl.playerSeats,
  );
  final transport = AgoraHostTransport(
    session: session,
    heartbeatBuilder: () => host.buildHeartbeatMessage(),
  );
  final media = AgoraMediaController(session);
  ctrl = MultiplayerRoomController.host(
    host: host,
    transport: transport,
    mediaController: media,
    unicastRedaction: false,
    hapticsEnabled: settings.hapticsEnabled,
  );
  String lastSeatKey = '';
  void syncMediaOnSeatChange() {
    final key =
        '${ctrl.playerSeats.join(",")}|${ctrl.seats.map((s) => "${s.idx}:${s.rtcUid}:${s.connected}").join(";")}';
    if (key != lastSeatKey) {
      lastSeatKey = key;
      session.refreshMediaBindings();
    }
  }
  ctrl.addListener(syncMediaOnSeatChange);

  final inviteText = InviteCodec.buildWeChatInvite(
    roomCode: host.roomCode,
    hostName: settings.playerName,
    agoraAppId: appId,
  );

  try {
    await GameAudioManager.instance.setVoiceCallActive(true);
    await ctrl.start();
    if (!context.mounted) {
      await ctrl.leaveAndDispose();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RoomLobbyScreen(
          controller: ctrl,
          inviteCopyText: inviteText,
          videoBuilder: (ctx, playerIndex, enlarged) {
            final seatIdx = playerIndex < ctrl.playerSeats.length
                ? ctrl.playerSeats[playerIndex]
                : -1;
            final uid = (seatIdx >= 0 && seatIdx < ctrl.seats.length)
                ? ctrl.seats[seatIdx].rtcUid
                : null;
            return session.buildVideoWidget(
              rtcUid: uid,
              isLocal: playerIndex == ctrl.viewerIndex,
            );
          },
          localVideoPreview: ListenableBuilder(
            listenable: ctrl,
            builder: (_, _) =>
                session.buildVideoWidget(rtcUid: agoraHostUid, isLocal: true) ??
                const SizedBox.shrink(),
          ),
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建远程房间失败：$e')),
      );
    }
  } finally {
    await GameAudioManager.instance.setVoiceCallActive(false);
    await ctrl.leaveAndDispose();
  }
}

Future<void> launchRemoteGuestRoom({
  required BuildContext context,
  required AppSettings settings,
  required AppSettingsStore settingsStore,
  required String rawCodeOrInvite,
}) async {
  final parsed = InviteCodec.parse(rawCodeOrInvite);
  if (parsed == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('未识别到有效 6 位房间号，请检查后重试')),
    );
    return;
  }

  var activeAppId = parsed.agoraAppId ?? settings.agoraAppId.trim();
  if (parsed.agoraAppId != null && parsed.agoraAppId != settings.agoraAppId) {
    // Auto-save friend's shared AppID so they never have to configure manually.
    await settingsStore.save(settings.copyWith(agoraAppId: parsed.agoraAppId));
  }

  if (!InviteCodec.isValidAgoraAppId(activeAppId)) {
    if (!context.mounted) return;
    final prompted = await promptAgoraAppId(
      context,
      settings: settings,
      settingsStore: settingsStore,
    );
    if (prompted == null) return;
    activeAppId = prompted;
  }

  if (!context.mounted) return;
  final guestUid = generateAgoraGuestUid();
  late final MultiplayerRoomController ctrl;
  final session = AgoraRoomSession(
    appId: activeAppId,
    roomCode: parsed.roomCode,
    isHost: false,
    localUid: guestUid,
    seatsProvider: () => ctrl.seats,
    playerSeatsProvider: () => ctrl.playerSeats,
  );
  final transport = AgoraGuestTransport(session: session);
  final media = AgoraMediaController(session);
  ctrl = MultiplayerRoomController.guest(
    roomCode: parsed.roomCode,
    localClientId: settings.deviceClientId,
    localPlayerName: settings.playerName,
    transport: transport,
    mediaController: media,
    hapticsEnabled: settings.hapticsEnabled,
  );
  String lastSeatKey = '';
  void syncMediaOnSeatChange() {
    final key =
        '${ctrl.playerSeats.join(",")}|${ctrl.seats.map((s) => "${s.idx}:${s.rtcUid}:${s.connected}").join(";")}';
    if (key != lastSeatKey) {
      lastSeatKey = key;
      session.refreshMediaBindings();
    }
  }
  ctrl.addListener(syncMediaOnSeatChange);

  try {
    await GameAudioManager.instance.setVoiceCallActive(true);
    await ctrl.start();
    if (!context.mounted) {
      await ctrl.leaveAndDispose();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RoomLobbyScreen(
          controller: ctrl,
          inviteCopyText: InviteCodec.buildWeChatInvite(
            roomCode: parsed.roomCode,
            hostName: settings.playerName,
            agoraAppId: activeAppId,
          ),
          videoBuilder: (ctx, playerIndex, enlarged) {
            final seatIdx = playerIndex < ctrl.playerSeats.length
                ? ctrl.playerSeats[playerIndex]
                : -1;
            final uid = (seatIdx >= 0 && seatIdx < ctrl.seats.length)
                ? ctrl.seats[seatIdx].rtcUid
                : null;
            return session.buildVideoWidget(
              rtcUid: uid,
              isLocal: playerIndex == ctrl.viewerIndex,
            );
          },
          localVideoPreview: ListenableBuilder(
            listenable: ctrl,
            builder: (_, _) =>
                session.buildVideoWidget(rtcUid: guestUid, isLocal: true) ??
                const SizedBox.shrink(),
          ),
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加入远程房间失败：$e')),
      );
    }
  } finally {
    await GameAudioManager.instance.setVoiceCallActive(false);
    await ctrl.leaveAndDispose();
  }
}
