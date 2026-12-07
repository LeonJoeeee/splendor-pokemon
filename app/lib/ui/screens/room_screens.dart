// Multiplayer room creation, LAN discovery/join, and 4-seat lobby UI screens.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/policy.dart';
import '../pokezero_loader.dart';
import '../../net/lan_transport.dart';
import '../../net/protocol.dart';
import '../../net/room_foreground_service.dart';
import '../../net/room_host.dart';
import '../../net/transport.dart';
import '../../state/multiplayer_controller.dart';
import '../theme.dart';
import '../widgets/opponent_bar.dart';
import 'game_screen.dart';

class RoomLobbyScreen extends StatefulWidget {
  final MultiplayerRoomController controller;
  final VideoBubbleBuilder? videoBuilder;
  final Widget? localVideoPreview;
  final String? inviteCopyText;

  const RoomLobbyScreen({
    super.key,
    required this.controller,
    this.videoBuilder,
    this.localVideoPreview,
    this.inviteCopyText,
  });

  @override
  State<RoomLobbyScreen> createState() => _RoomLobbyScreenState();
}

class _RoomLobbyScreenState extends State<RoomLobbyScreen> {
  MultiplayerRoomController get c => widget.controller;
  bool _pushedGame = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChanged);
    _checkAutoEnterGame();
  }

  @override
  void dispose() {
    c.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    _checkAutoEnterGame();
  }

  void _checkAutoEnterGame() {
    if (c.started && c.hasActiveGame && !_pushedGame) {
      _pushedGame = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => GameScreen(
              controller: c,
              videoBuilder: widget.videoBuilder,
              localVideoPreview: widget.localVideoPreview,
              onExit: () => Navigator.of(context).pop(),
              onRematch: c.isHost ? () => c.resetToLobby() : null,
            ),
          ),
        );
        _pushedGame = false;
        if (!mounted) return;
        // If user backed out while game is still active, leave room cleanly.
        if (c.started) {
          Navigator.of(context).pop();
        }
      });
    } else if (_pushedGame && (!c.started || !c.hasActiveGame)) {
      // Host reset to lobby for rematch: pop GameScreen on both host & guests cleanly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pushedGame && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
    }
  }

  Future<void> _pickAiDifficulty(int seatIdx) async {
    final diff = await showModalBottomSheet<AiDifficulty>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  '选择电脑补位难度',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                ),
              ),
              for (final d in AiDifficulty.values)
                ListTile(
                  leading: const Icon(Icons.smart_toy_rounded,
                      color: AppPalette.gold),
                  title: ValueListenableBuilder<bool>(
                    valueListenable: PokeZeroFlutterLoader.readyNotifier,
                    builder: (_, ready, _) {
                      final effectiveElo = (!d.usesPokeZero || ready)
                          ? d.eloEstimate
                          : AiDifficulty.master.eloEstimate;
                      return Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(d.labelZh),
                          Text(
                            'Elo ~$effectiveElo',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppPalette.gold,
                            ),
                          ),
                          if (d.usesPokeZero)
                            Text(
                              ready ? '· 神经网络已就绪' : '· 降级 ISMC',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: ready
                                    ? AppPalette.emerald
                                    : Colors.amberAccent,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  subtitle: Text(d.descZh),
                  onTap: () => Navigator.of(ctx).pop(d),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (diff != null) {
      await c.setSeatAi(seatIdx, diff);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final invite = widget.inviteCopyText ??
            (c.joinHint != null
                ? '房间号 ${c.roomCode} · 局域网地址 ${c.joinHint}'
                : '房间号 ${c.roomCode}');
        return Scaffold(
          appBar: AppBar(
            title: Text(c.isHost ? '房主大厅（本机主持）' : '等待房主开局'),
            actions: [
              if (c.hasMediaControls) ...[
                IconButton(
                  icon: Icon(
                    c.localMicMuted ? Icons.mic_off : Icons.mic,
                    color: c.localMicMuted
                        ? AppPalette.textSecondary
                        : AppPalette.emerald,
                  ),
                  onPressed: c.toggleMic,
                ),
                IconButton(
                  icon: Icon(
                    c.localCameraOn ? Icons.videocam : Icons.videocam_off,
                    color: c.localCameraOn
                        ? AppPalette.cyanEvo
                        : AppPalette.textSecondary,
                  ),
                  onPressed: c.toggleCamera,
                ),
              ],
            ],
          ),
          body: RetroFeltBackground(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.all(18),
              children: [
                // Room code banner card.
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: retroPanelDecoration(
                    color: AppPalette.surface,
                    borderColor: AppPalette.gold,
                    borderWidth: 1.6,
                    radius: 10,
                    hardShadowOffset: 2.5,
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.connectionState ==
                                      TransportConnectionState.connected
                                  ? AppPalette.emerald
                                  : AppPalette.gold,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            c.connectionState ==
                                    TransportConnectionState.connected
                                ? '房间已就绪'
                                : '连接中…',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    Text(
                      c.roomCode ?? '------',
                      style: const TextStyle(
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 6,
                        color: AppPalette.gold,
                      ),
                    ),
                    if (c.joinHint != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        '局域网地址：${c.joinHint}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppPalette.cyanEvo,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: invite));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制房间邀请信息，可直接粘贴发微信')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('复制邀请发给好友'),
                    ),
                  ],
                ),
              ),
              if (c.errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  c.errorMessage!,
                  style: const TextStyle(color: Colors.redAccent),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 18),
              const Text(
                '4 人座位表（人不够可点空位添加电脑）',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              for (final seat in c.seats)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppPalette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: seat.idx == c.mySeatIndex
                          ? AppPalette.gold
                          : AppPalette.borderSubtle,
                    ),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: AppPalette.bgMid,
                        child: Icon(
                          seat.kind == SeatKind.ai
                              ? Icons.smart_toy_rounded
                              : seat.kind == SeatKind.human
                                  ? Icons.person_rounded
                                  : Icons.add_rounded,
                          size: 18,
                          color: seat.kind == SeatKind.empty
                              ? Colors.white30
                              : seat.connected
                                  ? AppPalette.emerald
                                  : Colors.orangeAccent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              seat.kind == SeatKind.empty
                                  ? '座位 ${seat.idx + 1} · 空位'
                                  : '${seat.name}${seat.idx == 0 ? "（房主）" : ""}${seat.idx == c.mySeatIndex ? "（你）" : ""}',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: seat.kind == SeatKind.empty
                                    ? AppPalette.textSecondary
                                    : Colors.white,
                              ),
                            ),
                            if (seat.kind == SeatKind.human)
                              Text(
                                seat.connected ? '在线' : '已离线（可重连）',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: seat.connected
                                      ? AppPalette.emerald
                                      : Colors.orangeAccent,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (c.isHost && seat.idx > 0) ...[
                        if (seat.kind == SeatKind.empty)
                          OutlinedButton(
                            onPressed: () => _pickAiDifficulty(seat.idx),
                            child: const Text('加电脑'),
                          )
                        else if (seat.kind == SeatKind.ai)
                          TextButton(
                            onPressed: () => c.clearSeat(seat.idx),
                            child: const Text('移除'),
                          ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 18),
              if (c.isHost)
                FilledButton.icon(
                  key: const Key('lobby_start_btn'),
                  onPressed: c.canStart ? () => c.startGame() : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppPalette.gold,
                    foregroundColor: const Color(0xFF0F172A),
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(
                    c.canStart
                        ? '开始对局（${c.seats.where((s) => s.kind != SeatKind.empty).length} 人）'
                        : '至少需要 2 名玩家或电脑',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                )
              else
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '已入座，等待房主点击「开始对局」…',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppPalette.textSecondary),
                  ),
                ),
            ],
            ),
          ),
          ),
          ),
        );
      },
    );
  }
}

class JoinLanRoomScreen extends StatefulWidget {
  final String playerName;
  final String clientId;
  final bool hapticsEnabled;
  final Future<void> Function(String roomCodeOrInvite)? onJoinRemoteCode;

  const JoinLanRoomScreen({
    super.key,
    required this.playerName,
    required this.clientId,
    required this.hapticsEnabled,
    this.onJoinRemoteCode,
  });

  @override
  State<JoinLanRoomScreen> createState() => _JoinLanRoomScreenState();
}

class _JoinLanRoomScreenState extends State<JoinLanRoomScreen> {
  final _scanner = LanRoomScanner();
  final _addrCtrl = TextEditingController();
  final _remoteCtrl = TextEditingController();
  List<DiscoveredLanRoom> _rooms = const [];
  StreamSubscription<List<DiscoveredLanRoom>>? _sub;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sub = _scanner.rooms.listen((list) {
      if (mounted) setState(() => _rooms = list);
    });
    _scanner.start();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scanner.dispose();
    _addrCtrl.dispose();
    _remoteCtrl.dispose();
    super.dispose();
  }

  Future<void> _connectLan(String address, int port, String roomCode) async {
    setState(() {
      _connecting = true;
      _error = null;
    });
    final transport = LanGuestTransport(hostAddress: address, port: port);
    final ctrl = MultiplayerRoomController.guest(
      roomCode: roomCode,
      localClientId: widget.clientId,
      localPlayerName: widget.playerName,
      transport: transport,
      hapticsEnabled: widget.hapticsEnabled,
    );
    try {
      await ctrl.start();
      if (!mounted) {
        await ctrl.leaveAndDispose();
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RoomLobbyScreen(controller: ctrl),
        ),
      );
      await ctrl.leaveAndDispose();
    } catch (e) {
      await ctrl.leaveAndDispose();
      if (mounted) setState(() => _error = '连接失败：$e');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _connectManualLan() async {
    final text = _addrCtrl.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请输入房主局域网地址，例如 192.168.1.8:41876');
      return;
    }
    final parts = text.split(':');
    final host = parts.first.trim();
    final port =
        parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? defaultLanPort) : defaultLanPort;
    await _connectLan(host, port, 'LAN');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('加入好友房间')),
      body: RetroFeltBackground(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(18),
        children: [
          if (widget.onJoinRemoteCode != null) ...[
            const Text(
              '远程 4G/5G 语音视频房间',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('remote_code_input'),
              controller: _remoteCtrl,
              decoration: InputDecoration(
                filled: true,
                fillColor: AppPalette.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                hintText: '输入 6 位房间号，或直接粘贴微信邀请口令',
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const Key('join_remote_submit_btn'),
              onPressed: _connecting
                  ? null
                  : () async {
                      final raw = _remoteCtrl.text.trim();
                      if (raw.isEmpty) {
                        setState(() => _error = '请输入房间号或邀请口令');
                        return;
                      }
                      await widget.onJoinRemoteCode!(raw);
                    },
              style: FilledButton.styleFrom(
                backgroundColor: AppPalette.cyanEvo,
                foregroundColor: const Color(0xFF0F172A),
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
              icon: const Icon(Icons.cell_tower_rounded),
              label: const Text(
                '加入远程房间（语音/摄像头）',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
            const Divider(height: 32),
          ],
          const Text(
            '附近局域网 / 手机热点房间（自动搜索）',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          if (_rooms.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppPalette.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                '正在扫描同一 Wi-Fi / 热点下的房间…\n未自动搜到也可在下方直接输入房主 IP 加入。',
                style: TextStyle(fontSize: 12.5, color: AppPalette.textSecondary),
              ),
            )
          else
            for (final r in _rooms)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.wifi_rounded, color: AppPalette.emerald),
                  title: Text('${r.hostName} 的房间 (${r.roomCode})'),
                  subtitle: Text('${r.endpoint} · ${r.occupiedSeats}/${r.maxSeats} 人'),
                  trailing: FilledButton(
                    onPressed: _connecting
                        ? null
                        : () => _connectLan(r.address, r.port, r.roomCode),
                    child: const Text('加入'),
                  ),
                ),
              ),
          const SizedBox(height: 16),
          const Text(
            '手动输入局域网地址',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _addrCtrl,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: AppPalette.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    hintText: '如 192.168.43.1:41876',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _connecting ? null : _connectManualLan,
                child: const Text('直连'),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
        ],
        ),
      ),
      ),
      ),
    );
  }
}

/// Helper to launch a phone-hosted LAN/Hotspot room directly from HomeScreen.
Future<void> launchLanHostRoom({
  required BuildContext context,
  required String hostName,
  required String hostClientId,
  required bool hapticsEnabled,
  required HostCheckpointStore checkpointStore,
  RoomHost? restoredHost,
}) async {
  final roomCode = restoredHost?.roomCode ?? generateRoomCode();
  final host = restoredHost ??
      RoomHost(
        roomCode: roomCode,
        hostClientId: hostClientId,
        hostName: hostName,
        checkpointStore: checkpointStore,
      );
  final transport = LanHostTransport(
    roomCode: host.roomCode,
    hostNameProvider: () => host.seats.first.name,
    occupiedSeatsProvider: () => host.activeSeats.length,
  );
  final ctrl = MultiplayerRoomController.host(
    host: host,
    transport: transport,
    hapticsEnabled: hapticsEnabled,
  );
  try {
    await RoomForegroundServiceBridge.start(
      roomCode: host.roomCode,
      isHost: true,
    );
    await ctrl.start();
    if (!context.mounted) {
      await ctrl.leaveAndDispose();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RoomLobbyScreen(controller: ctrl),
      ),
    );
  } finally {
    await ctrl.leaveAndDispose();
    await RoomForegroundServiceBridge.stop();
  }
}
