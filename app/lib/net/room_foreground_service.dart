// Platform channel bridge to Android RoomForegroundService so the host phone
// stays alive while switching to WeChat to paste room invites.
import 'dart:io';

import 'package:flutter/services.dart';

class RoomForegroundServiceBridge {
  static const MethodChannel _channel =
      MethodChannel('com.leonjoe.splendor_pokemon/room_service');

  static Future<void> start({
    required String roomCode,
    required bool isHost,
    bool withMic = false,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('start', {
        'roomCode': roomCode,
        'isHost': isHost,
        'withMic': withMic,
      });
    } catch (_) {
      // Safe no-op in tests or when notification permission is declined.
    }
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}
