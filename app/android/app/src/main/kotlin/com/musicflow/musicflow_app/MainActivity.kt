package com.musicflow.musicflow_app

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Process as AndroidProcess
import android.provider.MediaStore
import android.system.Os
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File

/// Extends AudioServiceActivity, not FlutterActivity.
///
/// audio_service drives a MediaSession that must be attached to an activity it
/// controls; a plain FlutterActivity leaves it without an engine and the
/// session fails to start, so no metadata ever reaches a car head unit.
class MainActivity : AudioServiceActivity() {
    /// Result of a file picker still waiting for the user to choose a file.
    private var pendingPick: MethodChannel.Result? = null
    private val pendingMicResults = ArrayList<MethodChannel.Result>()
    private val pendingNotifResults = ArrayList<MethodChannel.Result>()
    private val pendingBtResults = ArrayList<MethodChannel.Result>()
    private var bluetoothChannel: MethodChannel? = null
    private var voiceChannel: MethodChannel? = null

    companion object {
        private const val PICK_BACKUP_REQUEST = 0x4D46
        private const val REQUEST_RECORD_AUDIO = 0x4D53
        private const val REQUEST_POST_NOTIF = 0x4D54
        private const val REQUEST_BT_CONNECT = 0x4D55
        @Volatile
        private var askedNotifThisSession = false
        private const val BACKUP_FOLDER = "MusicFlow"
        private const val UPDATE_APK_NAME = "MusicFlow-update.apk"
        private const val MAX_BACKUP_BYTES = 16 * 1024 * 1024
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The bundled Go engine ships as libmusicflow_engine.so so it can live
        // in nativeLibraryDir, the one place Android permits exec().
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "musicflow/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    // An engine left by an earlier install keeps serving the old
                    // code on the default port. Older builds do not report a pid
                    // in /health, so Dart asks us to reap any of our own
                    // processes running the engine library before it starts the
                    // bundled one. Returns how many were killed.
                    "killEngines" -> result.success(killEngines())
                    // App-private storage dies with the app on uninstall, so
                    // exported backups go to the public Downloads/MusicFlow
                    // folder where a file manager and the next install can
                    // still reach them.
                    "saveBackupFile" -> {
                        val name = call.argument<String>("name") ?: ""
                        val content = call.argument<String>("content")
                        result.success(
                            if (name.isNotEmpty() && content != null) {
                                saveBackupFile(name, content)
                            } else null
                        )
                    }
                    "listBackupFiles" -> result.success(listBackupFiles())
                    "readBackupFile" -> {
                        val uri = call.argument<String>("uri") ?: ""
                        result.success(readBackupFile(uri))
                    }
                    // Backup files copied in from another device or a NAS can
                    // live anywhere, so let the system picker reach them.
                    "pickBackupFile" -> pickBackupFile(result)
                    // Version of the installed package, for update checks.
                    "appVersion" -> result.success(appVersion())
                    // Hands a downloaded APK to the system installer as an
                    // update of this package: same signing key, data kept.
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(installApk(path))
                    }
                    "requestRecordAudio" -> requestRecordAudioPermission(result)
                    "getConnectedBluetoothDevices" -> {
                        val monitor = BluetoothCarMonitor.get(applicationContext)
                        result.success(monitor.connectedDevicesList())
                    }
                    "requestBluetoothPermissions" -> requestBluetoothPermission(result)
                    "requestNotificationPermission" -> requestNotificationPermission(result)
                    else -> result.notImplemented()
                }
            }

        val monitor = BluetoothCarMonitor.get(applicationContext)
        val btChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "musicflow/bluetooth")
        bluetoothChannel = btChannel
        monitor.liveChannel = btChannel
        btChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startBluetoothMonitor" -> {
                    monitor.start()
                    maybeAskNotificationPermissionOnce()
                    result.success(true)
                }
                "getConnectedBluetoothDevices" ->
                    result.success(monitor.connectedDevicesList())
                "scheduleBackgroundCarOpen" -> {
                    monitor.scheduleBackgroundCarOpen(
                        call.argument<String>("deviceName") ?: "我的车机")
                    result.success(true)
                }
                "cancelBackgroundCarOpen" -> {
                    monitor.cancelBackgroundCarOpen()
                    result.success(true)
                }
                "consumeCarLaunchRequest" -> {
                    val had = monitor.carLaunchPending
                    monitor.carLaunchPending = false
                    result.success(had)
                }
                // Whether MusicFlow may start playing on its own: false while
                // any other app is audible (short video, radio, another player).
                "canAutoPlayAudio" -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    result.success(am?.isMusicActive != true)
                }
                "requestNotificationPermission" ->
                    requestNotificationPermission(result)
                "requestBluetoothPermissions" -> requestBluetoothPermission(result)
                "hasBluetoothPermissions" -> {
                    val granted = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                        ContextCompat.checkSelfPermission(this,
                            Manifest.permission.BLUETOOTH_CONNECT) ==
                            PackageManager.PERMISSION_GRANTED
                    result.success(granted)
                }
                else -> result.notImplemented()
            }
        }
        monitor.start()
        if (intent?.getBooleanExtra("open_car_mode", false) == true) {
            monitor.carLaunchPending = true
            intent.putExtra("open_car_mode", false)
        }

        val vc = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "musicflow/voice")
        voiceChannel = vc
        VoiceEngineNative.attach(applicationContext, vc)
        vc.setMethodCallHandler { call, result ->
            when (call.method) {
                "syncVoiceSettings" -> {
                    VoiceEngineNative.updateSettings(
                        carScreen = call.argument<Boolean>("carScreen") ?: false,
                        background = call.argument<Boolean>("background") ?: false,
                        wake = call.argument<String>("wakeWord") ?: "小乐小乐",
                        tts = call.argument<Boolean>("ttsEnabled") ?: true,
                        continuous = call.argument<Boolean>("continuousChat") ?: true,
                        steering = call.argument<Boolean>("steeringKey") ?: false)
                    if (VoiceEngineNative.backgroundWake || VoiceEngineNative.carScreenWake) {
                        VoiceWakeService.start(applicationContext)
                    } else {
                        VoiceWakeService.stop(applicationContext)
                    }
                    result.success(true)
                }
                "startVoiceWakeService" -> {
                    result.success(VoiceWakeService.start(applicationContext))
                }
                "stopVoiceWakeService" -> {
                    VoiceWakeService.stop(applicationContext)
                    result.success(true)
                }
                "startStandby" -> result.success(VoiceEngineNative.startStandby())
                "startCommandListening" -> {
                    VoiceEngineNative.startCommandListening()
                    result.success(true)
                }
                "stopListening" -> {
                    VoiceEngineNative.stopListening()
                    result.success(true)
                }
                "beep" -> {
                    VoiceEngineNative.beep()
                    result.success(true)
                }
                "beepThenListen" -> {
                    VoiceEngineNative.beepThenListen()
                    result.success(true)
                }
                "speak" -> {
                    VoiceEngineNative.speak(
                        call.argument<String>("text") ?: "",
                        call.argument<String>("resumeMode") ?: "off")
                    result.success(true)
                }
                "stopSpeaking" -> {
                    VoiceEngineNative.stopSpeaking()
                    result.success(true)
                }
                "setMicEnabled" -> {
                    VoiceEngineNative.setMicEnabled(
                        call.argument<Boolean>("enabled") ?: true)
                    result.success(true)
                }
                "isSpeechAvailable" -> result.success(
                    VoiceEngineNative.isSpeechAvailable(applicationContext))
                "getOfflineAsrStatus" -> result.success(
                    VoiceEngineNative.getOfflineAsrStatus(applicationContext))
                "downloadOfflineAsrModel" -> {
                    val urls = call.argument<List<String>>("urls") ?: emptyList()
                    result.success(VoiceEngineNative.downloadOfflineModel(urls))
                }
                "cancelOfflineAsrDownload" -> {
                    VoiceEngineNative.cancelOfflineModelDownload()
                    result.success(true)
                }
                "hasRecordAudioPermission" -> result.success(
                    VoiceEngineNative.hasMicPermission())
                "requestRecordAudio" -> requestRecordAudioPermission(result)
                "openSpeechSettings" -> {
                    result.success(openVoiceInputSettings())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openVoiceInputSettings(): Boolean {
        val candidates = mutableListOf<Intent>()
        val isHuawei = Build.MANUFACTURER.equals("HUAWEI", ignoreCase = true) ||
            Build.BRAND.equals("HUAWEI", ignoreCase = true) ||
            Build.BRAND.equals("HONOR", ignoreCase = true)
        if (isHuawei) {
            // HarmonyOS often routes generic VOICE_INPUT_SETTINGS to an input
            // method's voice page; try HiVoice / Assistant settings first.
            candidates.add(Intent().setClassName(
                "com.huawei.voiceassistant",
                "com.huawei.voiceassistant.settings.HivoiceSettingsActivity"))
            candidates.add(Intent().setClassName(
                "com.huawei.voiceassistant",
                "com.huawei.voiceassistant.ui.activity.SettingActivity"))
            candidates.add(Intent().setPackage("com.huawei.voiceassistant").apply {
                action = "android.settings.VOICE_INPUT_SETTINGS"
            })
        }
        candidates.add(Intent("android.settings.VOICE_INPUT_SETTINGS"))
        candidates.add(Intent(android.provider.Settings.ACTION_SETTINGS))
        for (i in candidates) {
            try {
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (i.resolveActivity(packageManager) == null) continue
                startActivity(i)
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (event.keyCode == android.view.KeyEvent.KEYCODE_VOICE_ASSIST &&
            VoiceEngineNative.steeringKeyEnabled) {
            if (event.action == android.view.KeyEvent.ACTION_DOWN &&
                event.repeatCount == 0) {
                VoiceEngineNative.emitSimpleEvent("steeringKey")
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun maybeAskNotificationPermissionOnce() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (askedNotifThisSession) return
        if (ContextCompat.checkSelfPermission(this,
                Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED) return
        askedNotifThisSession = true
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_POST_NOTIF)
        } catch (_: Exception) {
        }
    }

    private fun requestRecordAudioPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this,
                Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingMicResults.add(result)
        if (pendingMicResults.size > 1) return
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO)
        } catch (_: Exception) {
            val copy = pendingMicResults.toList()
            pendingMicResults.clear()
            for (r in copy) r.success(false)
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(this,
                Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingNotifResults.add(result)
        if (pendingNotifResults.size > 1) return
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_POST_NOTIF)
        } catch (_: Exception) {
            val copy = pendingNotifResults.toList()
            pendingNotifResults.clear()
            for (r in copy) r.success(false)
        }
    }

    private fun requestBluetoothPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            ContextCompat.checkSelfPermission(this,
                Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingBtResults.add(result)
        if (pendingBtResults.size > 1) return
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.BLUETOOTH_CONNECT,
                    Manifest.permission.BLUETOOTH_SCAN),
                REQUEST_BT_CONNECT)
        } catch (_: Exception) {
            val copy = pendingBtResults.toList()
            pendingBtResults.clear()
            for (r in copy) r.success(false)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.any {
            it == PackageManager.PERMISSION_GRANTED
        }
        val pending: MutableList<MethodChannel.Result>? = when (requestCode) {
            REQUEST_RECORD_AUDIO -> pendingMicResults
            REQUEST_POST_NOTIF -> {
                if (pendingNotifResults.isEmpty()) null else pendingNotifResults
            }
            REQUEST_BT_CONNECT -> pendingBtResults
            else -> null
        }
        if (pending != null && pending.isNotEmpty()) {
            val copy = pending.toList()
            pending.clear()
            for (r in copy) {
                try {
                    r.success(granted)
                } catch (_: Exception) {
                }
            }
        } else if (requestCode == REQUEST_POST_NOTIF) {
            // Silent request from startBluetoothMonitor has no pending results.
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra("open_car_mode", false)) {
            BluetoothCarMonitor.get(applicationContext).notifyLiveCarLaunch()
            intent.putExtra("open_car_mode", false)
        }
    }

    override fun onDestroy() {
        val monitor = BluetoothCarMonitor.get(applicationContext)
        if (monitor.liveChannel === bluetoothChannel) {
            monitor.liveChannel = null
        }
        bluetoothChannel = null
        voiceChannel?.let { VoiceEngineNative.detachChannel(it) }
        voiceChannel = null
        for (list in listOf(pendingMicResults, pendingNotifResults, pendingBtResults)) {
            val copy = list.toList()
            list.clear()
            for (r in copy) {
                try {
                    r.success(false)
                } catch (_: Exception) {
                }
            }
        }
        super.onDestroy()
    }

    private fun appVersion(): Map<String, Any> {
        return try {
            val info = packageManager.getPackageInfo(packageName, 0)
            @Suppress("DEPRECATION")
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                info.versionCode.toLong()
            }
            mapOf("version" to (info.versionName ?: ""), "code" to code)
        } catch (_: Exception) {
            emptyMap()
        }
    }

    /// Starts a PackageInstaller session for the APK at [path].
    ///
    /// Returns "started" when the system installer UI is coming up,
    /// "permission" after sending the user to the unknown-sources settings,
    /// or an error tag.
    private fun installApk(path: String): String {
        val file = File(path)
        if (!file.isFile) return "missing"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()) {
            try {
                val intent = Intent(
                    android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
            } catch (_: Exception) {
            }
            return "permission"
        }

        // Retry once after clearing leftover sessions when the per-UID limit
        // was already reached by older builds that never launched the prompt.
        var lastError: String? = null
        for (attempt in 0 until 2) {
            val installer = packageManager.packageInstaller
            abandonOldSessions(installer)
            var sessionId = -1
            try {
                val params = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setSize(file.length())
                sessionId = installer.createSession(params)
                val id = sessionId
                installer.openSession(id).use { session ->
                    session.openWrite("base.apk", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out) }
                        session.fsync(out)
                    }
                    val intent = Intent(this, InstallResultReceiver::class.java)
                    intent.setPackage(packageName)
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                            PendingIntent.FLAG_MUTABLE else 0)
                    val pending = PendingIntent.getBroadcast(this, id, intent, flags)
                    session.commit(pending.intentSender)
                }
                return "started"
            } catch (e: Exception) {
                if (sessionId >= 0) {
                    try {
                        installer.abandonSession(sessionId)
                    } catch (_: Exception) {
                    }
                }
                lastError = e.message ?: e.javaClass.simpleName
            }
        }

        // Still blocked (or installer session refused): hand the user a copy
        // in the public Downloads folder so a file manager can install it
        // under its own UID instead of ours.
        if (copyApkToDownloads(file)) {
            return "manual:$UPDATE_APK_NAME"
        }
        return "error:${lastError ?: "install failed"}"
    }

    /// Abandons every unfinished session owned by this app. Older builds
    /// committed sessions without ever showing the confirmation UI, leaving
    /// them active until the system's per-UID session cap was hit.
    private fun abandonOldSessions(installer: PackageInstaller) {
        val sessions = try {
            installer.mySessions
        } catch (_: Exception) {
            null
        } ?: return
        for (info in sessions) {
            try {
                installer.abandonSession(info.sessionId)
            } catch (_: Exception) {
            }
        }
    }

    /// Copies [file] to public Downloads/MusicFlow/[UPDATE_APK_NAME], replacing
    /// any previous copy so repeated attempts never stack duplicates.
    private fun copyApkToDownloads(file: File): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, UPDATE_APK_NAME)
                    put(MediaStore.Downloads.MIME_TYPE,
                        "application/vnd.android.package-archive")
                    put(MediaStore.Downloads.RELATIVE_PATH,
                        "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = contentResolver
                // Remove earlier copies so MediaStore does not rename ours.
                val selection = "${MediaStore.Downloads.DISPLAY_NAME} = ? AND " +
                    "${MediaStore.Downloads.RELATIVE_PATH} LIKE ?"
                resolver.delete(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    selection,
                    arrayOf(UPDATE_APK_NAME, "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER%")
                )
                val uri = resolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return false
                try {
                    val out = resolver.openOutputStream(uri) ?: return false
                    out.use { dst ->
                        file.inputStream().use { it.copyTo(dst) }
                    }
                    values.clear()
                    values.put(MediaStore.Downloads.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                } catch (e: Exception) {
                    resolver.delete(uri, null, null)
                    throw e
                }
                true
            } else {
                if (checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE)
                    != PackageManager.PERMISSION_GRANTED) return false
                @Suppress("DEPRECATION")
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    BACKUP_FOLDER)
                if (!dir.exists() && !dir.mkdirs()) return false
                file.copyTo(File(dir, UPDATE_APK_NAME), overwrite = true)
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun killEngines(): Int {
        val myUid = AndroidProcess.myUid()
        val myPid = AndroidProcess.myPid()
        var killed = 0
        val entries = try {
            File("/proc").list() ?: return 0
        } catch (_: Exception) {
            return 0
        }
        for (name in entries) {
            val pid = name.toIntOrNull() ?: continue
            if (pid <= 0 || pid == myPid) continue
            try {
                // Only our own uid's processes: another app's engine (or the
                // system's) is not ours to stop.
                if (Os.stat("/proc/$pid").st_uid != myUid) continue
                val cmd = String(File("/proc/$pid/cmdline").readBytes(), Charsets.UTF_8)
                if (!cmd.contains("libmusicflow_engine.so")) continue
                AndroidProcess.killProcess(pid)
                killed++
            } catch (_: Exception) {
            }
        }
        return killed
    }

    /// Writes [content] to Downloads/MusicFlow/[name], returning a path the
    /// user can recognise, or null when the platform refuses the write.
    private fun saveBackupFile(name: String, content: String): String? {
        val bytes = content.toByteArray(Charsets.UTF_8)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, name)
                    put(MediaStore.Downloads.MIME_TYPE, "application/json")
                    put(MediaStore.Downloads.RELATIVE_PATH,
                        "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = contentResolver
                val uri = resolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
                try {
                    val out = resolver.openOutputStream(uri) ?: return null
                    out.use { it.write(bytes) }
                    values.clear()
                    values.put(MediaStore.Downloads.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                } catch (e: Exception) {
                    resolver.delete(uri, null, null)
                    throw e
                }
                "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER/$name"
            } else {
                if (checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE)
                    != PackageManager.PERMISSION_GRANTED) return null
                @Suppress("DEPRECATION")
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    BACKUP_FOLDER)
                if (!dir.exists() && !dir.mkdirs()) return null
                val file = File(dir, name)
                file.writeBytes(bytes)
                "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER/$name"
            }
        } catch (_: Exception) {
            null
        }
    }

    /// Backups this app wrote to the public Downloads folder, newest first.
    private fun listBackupFiles(): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val projection = arrayOf(
                    MediaStore.Downloads._ID,
                    MediaStore.Downloads.DISPLAY_NAME,
                    MediaStore.Downloads.SIZE,
                    MediaStore.Downloads.DATE_MODIFIED)
                val selection = "${MediaStore.Downloads.RELATIVE_PATH} LIKE ? AND " +
                    "${MediaStore.Downloads.DISPLAY_NAME} LIKE ?"
                val args = arrayOf(
                    "${Environment.DIRECTORY_DOWNLOADS}/$BACKUP_FOLDER%",
                    "musicflow-backup-%")
                contentResolver.query(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    projection,
                    selection,
                    args,
                    "${MediaStore.Downloads.DATE_MODIFIED} DESC")?.use { c ->
                    val idCol = c.getColumnIndexOrThrow(MediaStore.Downloads._ID)
                    val nameCol = c.getColumnIndexOrThrow(MediaStore.Downloads.DISPLAY_NAME)
                    val sizeCol = c.getColumnIndexOrThrow(MediaStore.Downloads.SIZE)
                    val dateCol = c.getColumnIndexOrThrow(MediaStore.Downloads.DATE_MODIFIED)
                    while (c.moveToNext()) {
                        val id = c.getLong(idCol)
                        val name = c.getString(nameCol) ?: continue
                        if (!name.endsWith(".json")) continue
                        val uri = ContentUris.withAppendedId(
                            MediaStore.Downloads.EXTERNAL_CONTENT_URI, id)
                        out.add(mapOf(
                            "uri" to uri.toString(),
                            "name" to name,
                            "bytes" to c.getLong(sizeCol),
                            "at" to c.getLong(dateCol) * 1000L))
                    }
                }
            } else {
                if (checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE)
                    != PackageManager.PERMISSION_GRANTED) return out
                @Suppress("DEPRECATION")
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    BACKUP_FOLDER)
                val files = dir.listFiles() ?: emptyArray()
                for (f in files) {
                    if (!f.isFile || !f.name.startsWith("musicflow-backup-") ||
                        !f.name.endsWith(".json")) continue
                    out.add(mapOf(
                        "uri" to f.absolutePath,
                        "name" to f.name,
                        "bytes" to f.length(),
                        "at" to f.lastModified()))
                }
                out.sortByDescending { it["at"] as Long }
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun readBackupFile(uriString: String): String? {
        if (uriString.isEmpty()) return null
        return try {
            if (uriString.startsWith("content://")) {
                readTextFromUri(Uri.parse(uriString))
            } else {
                val file = File(uriString)
                if (!file.isFile || file.length() > MAX_BACKUP_BYTES) return null
                file.readText(Charsets.UTF_8)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun readTextFromUri(uri: Uri): String? {
        val input = contentResolver.openInputStream(uri) ?: return null
        return input.use { stream ->
            val buf = ByteArrayOutputStream()
            val chunk = ByteArray(8192)
            var total = 0
            while (true) {
                val n = stream.read(chunk)
                if (n < 0) break
                total += n
                if (total > MAX_BACKUP_BYTES) throw IllegalStateException("备份文件过大")
                buf.write(chunk, 0, n)
            }
            buf.toString("UTF-8")
        }
    }

    private fun pickBackupFile(result: MethodChannel.Result) {
        pendingPick?.success(null)
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
                "application/json", "text/plain", "application/octet-stream"))
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK_BACKUP_REQUEST)
        } catch (e: Exception) {
            pendingPick = null
            result.error("unavailable", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_BACKUP_REQUEST) return
        val pending = pendingPick ?: return
        pendingPick = null
        if (resultCode != Activity.RESULT_OK) {
            pending.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            pending.success(null)
            return
        }
        try {
            pending.success(readTextFromUri(uri))
        } catch (e: Exception) {
            pending.error("read_failed", e.message, null)
        }
    }
}

/// Receives the installer's status broadcast.
///
/// PackageInstaller commits asynchronously: when confirmation is needed it
/// delivers STATUS_PENDING_USER_ACTION with the system install intent in
/// Intent.EXTRA_INTENT. Starting that intent is what actually brings up the
/// install confirmation screen; leaving this receiver empty previously left
/// every committed session sitting active until Android hit its per-UID cap.
class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -1)
        if (status != PackageInstaller.STATUS_PENDING_USER_ACTION) return
        val confirm: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }
        if (confirm != null) {
            try {
                confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(confirm)
            } catch (_: Exception) {
            }
        }
    }
}
