package com.leonjoe.splendor_pokemon

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.leonjoe.splendor_pokemon/room_service"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val roomCode = call.argument<String>("roomCode") ?: ""
                        val isHost = call.argument<Boolean>("isHost") ?: false
                        val withMic = call.argument<Boolean>("withMic") ?: false
                        val intent = Intent(this, RoomForegroundService::class.java).apply {
                            putExtra(RoomForegroundService.EXTRA_ROOM_CODE, roomCode)
                            putExtra(RoomForegroundService.EXTRA_IS_HOST, isHost)
                            putExtra(RoomForegroundService.EXTRA_WITH_MIC, withMic)
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("SERVICE_ERROR", e.message, null)
                        }
                    }
                    "stop" -> {
                        stopService(Intent(this, RoomForegroundService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
