package com.leonjoe.splendor_pokemon

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val roomChannelName = "com.leonjoe.splendor_pokemon/room_service"
    private val bgmChannelName = "com.leonjoe.splendor_pokemon/custom_bgm"
    private val reqPickAudio = 41891
    private val allowedTracks = setOf(
        "lobby",
        "table",
        "tableEarly",
        "tableMid",
        "finalRound",
        "sfx_buyCard",
        "sfx_evolve",
    )
    private val maxAudioBytes = 30L * 1024L * 1024L // 30 MB safety cap

    private fun isOwnedTrackFile(fileName: String, trackKey: String): Boolean {
        val exactPattern = Regex("^${Regex.escape(trackKey)}(?:_[0-9]+)?\\.")
        return exactPattern.containsMatchIn(fileName)
    }

    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingTrackKey: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, roomChannelName)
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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, bgmChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickAudio" -> {
                        val trackKey = call.argument<String>("trackKey") ?: ""
                        if (trackKey !in allowedTracks) {
                            result.error("INVALID_TRACK", "Unsupported track key", null)
                            return@setMethodCallHandler
                        }
                        if (pendingPickResult != null) {
                            result.error("BUSY", "Audio picker already open", null)
                            return@setMethodCallHandler
                        }
                        pendingPickResult = result
                        pendingTrackKey = trackKey
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "audio/*"
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf(
                                    "audio/mpeg",
                                    "audio/ogg",
                                    "audio/wav",
                                    "audio/x-wav",
                                    "audio/mp4",
                                    "audio/flac",
                                    "audio/*",
                                ),
                            )
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqPickAudio)
                        } catch (e: Exception) {
                            pendingPickResult = null
                            pendingTrackKey = null
                            result.error("PICKER_ERROR", e.message, null)
                        }
                    }
                    "clearAudio" -> {
                        val trackKey = call.argument<String>("trackKey") ?: ""
                        if (trackKey in allowedTracks) {
                            val dir = File(filesDir, "custom_bgm")
                            dir.listFiles()?.forEach { f ->
                                if (isOwnedTrackFile(f.name, trackKey)) {
                                    f.delete()
                                }
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Handled for zero-dependency Android SAF picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != reqPickAudio) return
        val callback = pendingPickResult ?: return
        val trackKey = pendingTrackKey ?: return

        val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            pendingPickResult = null
            pendingTrackKey = null
            callback.success(null)
            return
        }

        // Keep pendingPickResult busy until copy completes so overlapping imports
        // cannot race on the same track directory.
        Thread {
            var tmpFile: File? = null
            try {
                val displayName = resolveDisplayName(uri) ?: "$trackKey.mp3"
                val ext = displayName.substringAfterLast('.', "mp3")
                    .lowercase()
                    .filter { it.isLetterOrDigit() }
                    .ifEmpty { "mp3" }
                    .take(6)
                val dir = File(filesDir, "custom_bgm").apply { mkdirs() }
                // Unique timestamped destination prevents audioplayers from reusing
                // a cached prepared source when replacing a currently playing track.
                val stamp = System.currentTimeMillis()
                tmpFile = File(dir, "${trackKey}_${stamp}.$ext.tmp")
                val outFile = File(dir, "${trackKey}_${stamp}.$ext")

                var total = 0L
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(tmpFile).use { output ->
                        val buf = ByteArray(16 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n
                            if (total > maxAudioBytes) {
                                throw IllegalArgumentException("音频文件超过 30MB 上限")
                            }
                            output.write(buf, 0, n)
                        }
                        output.fd.sync()
                    }
                } ?: throw IllegalStateException("无法读取所选音频文件")

                if (!tmpFile.renameTo(outFile)) {
                    tmpFile.copyTo(outFile, overwrite = true)
                    tmpFile.delete()
                }
                // Old custom files for this track are pruned by Dart AFTER persisting
                // the new path so an interrupted import never wipes the previous track.

                runOnUiThread {
                    pendingPickResult = null
                    pendingTrackKey = null
                    if (!isFinishing && !isDestroyed) {
                        callback.success(mapOf("path" to outFile.absolutePath, "name" to displayName))
                    }
                }
            } catch (e: Exception) {
                tmpFile?.delete()
                runOnUiThread {
                    pendingPickResult = null
                    pendingTrackKey = null
                    if (!isFinishing && !isDestroyed) {
                        callback.error("IMPORT_FAILED", e.message ?: "导入失败", null)
                    }
                }
            }
        }.start()
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
        } catch (_: Exception) {
            null
        }
    }
}
