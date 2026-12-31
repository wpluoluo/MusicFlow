package com.musicflow.musicflow_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Foreground service (foregroundServiceType="microphone") that keeps process
 * and microphone wake-word standby alive on lock screen / in background.
 *
 * - Declared exported="false", START_NOT_STICKY.
 * - Started from Dart while the app is in foreground so Android 12+ background
 *   FGS and Android 14+ microphone FGS start rules are respected.
 * - Persistent notification taps straight into car mode, or mutes/unmutes mic.
 * - Uses the shared VoiceEngineNative singleton SpeechRecognizer (never a
 *   second recognizer instance).
 */
class VoiceWakeService : Service() {

    companion object {
        const val CHANNEL_ID = "musicflow_voice_wake"
        const val NOTIF_ID = 0x4D60
        const val ACTION_START = "com.musicflow.musicflow_app.action.START_VOICE_WAKE"
        const val ACTION_STOP = "com.musicflow.musicflow_app.action.STOP_VOICE_WAKE"
        const val ACTION_TOGGLE_MIC = "com.musicflow.musicflow_app.action.TOGGLE_VOICE_MIC"

        @Volatile
        var activeInstance: VoiceWakeService? = null
            private set

        fun start(context: Context): Boolean {
            if (ContextCompat.checkSelfPermission(context,
                    android.Manifest.permission.RECORD_AUDIO) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED) {
                return false
            }
            return try {
                val intent = Intent(context, VoiceWakeService::class.java)
                    .setAction(ACTION_START)
                ContextCompat.startForegroundService(context, intent)
                true
            } catch (_: Exception) {
                false
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, VoiceWakeService::class.java))
            } catch (_: Exception) {
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        ensureChannel()
        try {
            startForegroundInternal(buildNotification())
        } catch (_: Exception) {
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_MIC -> {
                VoiceEngineNative.setMicEnabled(!VoiceEngineNative.micEnabled)
                refreshNotification()
                return START_NOT_STICKY
            }
            else -> {
                try {
                    startForegroundInternal(buildNotification())
                } catch (_: Exception) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                if (VoiceEngineNative.backgroundWake && VoiceEngineNative.micEnabled) {
                    VoiceEngineNative.startStandby()
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        try {
            VoiceEngineNative.stopSpeaking()
        } catch (_: Exception) {}
        try {
            VoiceEngineNative.stopListening()
        } catch (_: Exception) {}
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {}
        super.onDestroy()
    }

    private fun startForegroundInternal(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIF_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "语音助手唤醒", NotificationManager.IMPORTANCE_LOW)
                    .apply {
                        description = "锁屏或后台语音唤醒待机提醒"
                        setShowBadge(false)
                    })
        }
    }

    fun refreshNotification() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.notify(NOTIF_ID, buildNotification())
        } catch (_: Exception) {
        }
    }

    private fun buildNotification(): Notification {
        val carIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra("open_car_mode", true)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val carPi = PendingIntent.getActivity(this, 0x4D61, carIntent, flags)

        val toggleIntent = Intent(this, VoiceWakeService::class.java)
            .setAction(ACTION_TOGGLE_MIC)
        val togglePi = PendingIntent.getService(this, 0x4D62, toggleIntent, flags)

        val micOn = VoiceEngineNative.micEnabled
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("MusicFlow 语音助手")
            .setContentText(
                when {
                    !micOn -> "麦克风已关闭 · 点按进入车载模式"
                    VoiceEngineNative.backgroundWake -> "语音唤醒待机中 · 点按进入车载模式"
                    else -> "语音助手服务运行中 · 点按进入车载模式"
                })
            .setContentIntent(carPi)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .addAction(0, "进入车载", carPi)
            .addAction(0, if (micOn) "关麦" else "开麦", togglePi)
            .build()
    }
}
