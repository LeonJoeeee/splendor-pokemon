package com.leonjoe.splendor_pokemon

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Keeps an active multiplayer room and live voice session alive when the host
 * or players briefly switch apps (e.g. pasting room code in WeChat).
 * Uses DATA_SYNC when microphone permission is absent (LAN-only or denied mic)
 * so Android 14+ never throws a SecurityException.
 */
class RoomForegroundService : Service() {
    companion object {
        const val CHANNEL_ID = "spkm_room_active"
        const val NOTIFICATION_ID = 41876
        const val EXTRA_ROOM_CODE = "roomCode"
        const val EXTRA_IS_HOST = "isHost"
        const val EXTRA_WITH_MIC = "withMic"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val roomCode = intent?.getStringExtra(EXTRA_ROOM_CODE) ?: "进行中"
        val isHost = intent?.getBooleanExtra(EXTRA_IS_HOST, false) ?: false
        val withMic = intent?.getBooleanExtra(EXTRA_WITH_MIC, false) ?: false

        createNotificationChannel()
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            this.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        val title = if (isHost) "正在主持房间 $roomCode" else "已连接房间 $roomCode"
        val body = "宝可梦桌游房间保活中，切回应用继续对战"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val notification = builder
            .setContentTitle(title)
            .setContentText(body)
            .setSmallIcon(applicationInfo.icon)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val hasMicPerm = checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED
                val fgsType = if (withMic && hasMicPerm) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                } else {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                }
                startForeground(NOTIFICATION_ID, notification, fgsType)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // Gracefully stop rather than crashing if OEM background restrictions reject FGS.
            stopSelf()
        }

        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf(startId)
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "联机房间保活",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "在切换至微信分享房间号期间保持房主连接与语音通话稳定"
            }
            val nm = getSystemService(NotificationManager::class.java)
            nm?.createNotificationChannel(channel)
        }
    }
}
