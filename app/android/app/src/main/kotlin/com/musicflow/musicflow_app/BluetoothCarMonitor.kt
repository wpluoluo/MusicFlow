package com.musicflow.musicflow_app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothA2dp
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap

/**
 * Process-level Bluetooth A2DP monitor attached to applicationContext so that
 * rotating or recreating MainActivity never drops car connection tracking.
 *
 * Detection sources (deduplicated by normalized device id, backed by a single
 * AudioManager device-table diff so HFP/A2DP double events never double-fire):
 * - AudioManager.registerAudioDeviceCallback (TYPE_BLUETOOTH_A2DP filter)
 * - BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED + ACL connect/disconnect
 *
 * Disconnects are confirmed after 1.5s so profile re-negotiation blips do not
 * emit a spurious car-disconnect event.
 */
class BluetoothCarMonitor private constructor(private val appContext: Context) {

    companion object {
        private const val EXTRA_PROFILE_STATE = "android.bluetooth.profile.extra.STATE"
        private const val NOTIF_CHANNEL_ID = "musicflow_car"
        private const val NOTIF_ID = 0x4D50
        private const val DISCONNECT_CONFIRM_MS = 1600L
        private const val CONNECT_DEBOUNCE_MS = 2000L
        private const val BACKGROUND_OPEN_DELAY_MS = 10000L

        @Volatile
        private var instance: BluetoothCarMonitor? = null

        fun get(context: Context): BluetoothCarMonitor {
            val cur = instance
            if (cur != null) return cur
            return synchronized(this) {
                instance ?: BluetoothCarMonitor(context.applicationContext)
                    .also { instance = it }
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var liveChannel: MethodChannel? = null

    @Volatile
    private var started = false

    /** Cold-start launch request consumed once via `consumeCarLaunchRequest`. */
    @Volatile
    var carLaunchPending: Boolean = false

    private val audioManager by lazy {
        appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    }

    /** Currently connected A2DP ids -> last known display name. */
    private val connectedA2dp = ConcurrentHashMap<String, String>()
    private val pendingDisconnects = ConcurrentHashMap<String, Runnable>()
    private val lastConnectEmitAt = ConcurrentHashMap<String, Long>()
    private val syncRunnableLock = Any()
    private var pendingSyncRunnable: Runnable? = null
    private var backgroundOpenRunnable: Runnable? = null

    private var deviceCallback: AudioDeviceCallback? = null
    private var receiver: BroadcastReceiver? = null

    @Synchronized
    fun start() {
        if (started) return
        started = true

        // Seed initial connected set WITHOUT emitting "connected" prompts:
        // opening the app while already connected to car audio should not
        // spontaneously pop the 10s countdown over whatever the user opened.
        val initial = currentA2dpDevices()
        connectedA2dp.clear()
        connectedA2dp.putAll(initial)

        val cb = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) {
                scheduleSync()
            }

            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) {
                scheduleSync()
            }
        }
        try {
            audioManager.registerAudioDeviceCallback(cb, mainHandler)
            deviceCallback = cb
        } catch (_: Exception) {
        }

        val filter = IntentFilter().apply {
            addAction(BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED)
            addAction(BluetoothDevice.ACTION_ACL_CONNECTED)
            addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED)
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                if (action == BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED) {
                    val state = intent.getIntExtra(EXTRA_PROFILE_STATE, -1)
                    if (state == 0 || state == 3) {
                        // Disconnected / disconnecting: let AudioManager table
                        // settle briefly before diffing.
                        scheduleSync(450L)
                        return
                    }
                }
                // A2DP route can take a moment to appear after ACL/HFP connects.
                scheduleSync(650L)
                scheduleSync(1800L)
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                appContext.registerReceiver(r, filter)
            }
            receiver = r
        } catch (_: Exception) {
        }
    }


    private fun scheduleSync(delayMs: Long = 300L) {
        synchronized(syncRunnableLock) {
            pendingSyncRunnable?.let { mainHandler.removeCallbacks(it) }
            val next = Runnable { syncFromAudioManager() }
            pendingSyncRunnable = next
            mainHandler.postDelayed(next, delayMs)
        }
    }

    private fun currentA2dpDevices(): MutableMap<String, String> {
        val out = LinkedHashMap<String, String>()
        try {
            val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            for (d in devices) {
                if (d.type != AudioDeviceInfo.TYPE_BLUETOOTH_A2DP) continue
                val id = deviceIdOf(d) ?: continue
                val name = (d.productName?.toString() ?: "").trim()
                out[id] = if (name.isNotEmpty()) name else "蓝牙音频设备"
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun deviceIdOf(d: AudioDeviceInfo): String? {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val addr = d.address
                if (!addr.isNullOrBlank()) return addr
            }
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
        return "a2dp:${d.id}"
    }

    private fun syncFromAudioManager() {
        if (!started) return
        val current = currentA2dpDevices()

        // Newly appeared A2DP devices: emit connected once per debounce window.
        for ((id, name) in current) {
            val oldRemove = pendingDisconnects.remove(id)
            if (oldRemove != null) {
                mainHandler.removeCallbacks(oldRemove)
                continue
            }
            if (connectedA2dp.containsKey(id)) continue
            connectedA2dp[id] = name
            val now = System.currentTimeMillis()
            val last = lastConnectEmitAt[id] ?: 0L
            if (now - last < CONNECT_DEBOUNCE_MS) continue
            lastConnectEmitAt[id] = now
            sendEvent("connected", id, name)
        }

        // Missing A2DP devices: schedule a confirm pass before emitting removed.
        for ((id, name) in connectedA2dp) {
            if (current.containsKey(id)) continue
            if (pendingDisconnects.containsKey(id)) continue
            val task = Runnable {
                pendingDisconnects.remove(id)
                val stillThere = currentA2dpDevices().containsKey(id)
                if (stillThere) {
                    // Brief blip recovered; suppress both disconnect and the
                    // intermediate reconnect so no prompt was ever needed.
                    connectedA2dp[id] = currentA2dpDevices()[id] ?: name
                } else if (connectedA2dp.remove(id) != null) {
                    sendEvent("disconnected", id, name)
                }
            }
            pendingDisconnects[id] = task
            mainHandler.postDelayed(task, DISCONNECT_CONFIRM_MS)
        }
    }

    fun connectedDevicesList(): List<Map<String, Any>> {
        val map = currentA2dpDevices()
        return map.entries.map { (id, name) -> mapOf("id" to id, "name" to name) }
    }

    private fun sendEvent(type: String, id: String, name: String) {
        val ch = liveChannel ?: return
        mainHandler.post {
            try {
                ch.invokeMethod("onBluetoothEvent", mapOf(
                    "type" to type,
                    "id" to id,
                    "name" to name))
            } catch (_: Exception) {
            }
        }
    }

    fun notifyLiveCarLaunch() {
        val ch = liveChannel
        if (ch != null) {
            mainHandler.post {
                try {
                    ch.invokeMethod("openCarModeRequested", null)
                } catch (_: Exception) {
                    carLaunchPending = true
                }
            }
        } else {
            carLaunchPending = true
        }
    }

    // ---- Background 10s open / fallback notification ----

    fun scheduleBackgroundCarOpen(deviceName: String) {
        cancelBackgroundCarOpen()
        val task = Runnable {
            backgroundOpenRunnable = null
            val opened = tryLaunchActivity(deviceName)
            if (!opened) {
                showCarNotification(deviceName)
            }
        }
        backgroundOpenRunnable = task
        mainHandler.postDelayed(task, BACKGROUND_OPEN_DELAY_MS)
    }

    fun cancelBackgroundCarOpen() {
        backgroundOpenRunnable?.let { mainHandler.removeCallbacks(it) }
        backgroundOpenRunnable = null
        try {
            (appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancel(NOTIF_ID)
        } catch (_: Exception) {
        }
    }

    private fun canStartActivityFromBackground(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return true
        return try {
            Settings.canDrawOverlays(appContext)
        } catch (_: Exception) {
            false
        }
    }

    private fun tryLaunchActivity(deviceName: String): Boolean {
        if (!canStartActivityFromBackground()) return false
        return try {
            val intent = Intent(appContext, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra("open_car_mode", true)
                putExtra("car_device_name", deviceName)
            }
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureNotificationChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                NOTIF_CHANNEL_ID,
                "车载模式提醒",
                NotificationManager.IMPORTANCE_HIGH)
            ch.description = "连接已记住的车机时提醒进入车载模式"
            nm.createNotificationChannel(ch)
        }
    }

    fun showCarNotification(deviceName: String) {
        try {
            val nm = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            ensureNotificationChannel(nm)

            val tapIntent = Intent(appContext, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra("open_car_mode", true)
            }
            val tapFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val tapPi = PendingIntent.getActivity(appContext, 0x4D51, tapIntent, tapFlags)

            val permIntent = try {
                Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:${appContext.packageName}"))
            } catch (_: Exception) {
                Intent(Settings.ACTION_SETTINGS)
            }.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            val permPi = PendingIntent.getActivity(appContext, 0x4D52, permIntent, tapFlags)

            val notification = NotificationCompat.Builder(appContext, NOTIF_CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("已连接车机「$deviceName」")
                .setContentText("点击进入 MusicFlow 车载模式（点权限可开启后台自动拉起）")
                .setStyle(NotificationCompat.BigTextStyle().bigText(
                    "点击进入 MusicFlow 车载模式；若希望 10 秒后自动拉起应用，请点下方「开启权限」允许后台弹出界面。"))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .setContentIntent(tapPi)
                .addAction(0, "开启权限", permPi)
                .build()

            try {
                nm.notify(NOTIF_ID, notification)
            } catch (_: SecurityException) {
                // POST_NOTIFICATIONS denied by user; nothing else we can force.
            }
        } catch (_: Exception) {
        }
    }

    fun hasRecordAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(appContext, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
}
