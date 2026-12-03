// One-tap WeChat invite codec so friends joining a remote room do not need to
// register or manually paste an Agora AppID separately.
import 'dart:convert';

class ParsedRoomInvite {
  final String roomCode;
  final String? agoraAppId;

  const ParsedRoomInvite({required this.roomCode, this.agoraAppId});
}

class InviteCodec {
  static final RegExp _appIdPattern = RegExp(r'^[0-9a-fA-F]{32}$');
  static final RegExp _roomCodePattern = RegExp(r'^\d{6}$');
  static final RegExp _tokenPattern =
      RegExp(r'SPKM:(\d{6})(?::([A-Za-z0-9\-_=]+))?');

  static bool isValidAgoraAppId(String value) =>
      _appIdPattern.hasMatch(value.trim());

  static bool isValidRoomCode(String value) =>
      _roomCodePattern.hasMatch(value.trim());

  /// Generates a friendly Chinese WeChat share message embedding the room code
  /// (and encoded AppID if configured) so invited friends can join with one paste.
  static String buildWeChatInvite({
    required String roomCode,
    required String hostName,
    String? agoraAppId,
  }) {
    final cleanAppId = agoraAppId?.trim() ?? '';
    if (isValidAgoraAppId(cleanAppId)) {
      final encoded = base64Url.encode(utf8.encode(cleanAppId)).replaceAll('=', '');
      return '【璀璨宝石：宝可梦】$hostName 邀你 4 人开房语音对战！\n'
          '复制整段口令打开 App → 加入房间即可直连：\n'
          'SPKM:$roomCode:$encoded';
    }
    return '【璀璨宝石：宝可梦】$hostName 邀你来开房！房间号：$roomCode（SPKM:$roomCode）';
  }

  /// Parses either a plain 6-digit room code or a full pasted WeChat invite string.
  static ParsedRoomInvite? parse(String rawInput) {
    final text = rawInput.trim();
    if (text.isEmpty) return null;

    final match = _tokenPattern.firstMatch(text);
    if (match != null) {
      final code = match.group(1)!;
      final b64 = match.group(2);
      String? appId;
      if (b64 != null && b64.isNotEmpty) {
        try {
          final normalized = base64Url.normalize(b64);
          final decoded = utf8.decode(base64Url.decode(normalized)).trim();
          if (isValidAgoraAppId(decoded)) appId = decoded;
        } catch (_) {}
      }
      return ParsedRoomInvite(roomCode: code, agoraAppId: appId);
    }

    final digits = RegExp(r'\b(\d{6})\b').firstMatch(text);
    if (digits != null) {
      return ParsedRoomInvite(roomCode: digits.group(1)!);
    }

    return null;
  }
}
