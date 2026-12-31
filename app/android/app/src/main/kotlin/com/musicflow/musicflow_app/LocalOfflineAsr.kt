package com.musicflow.musicflow_app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.SystemClock
import android.util.Log
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineRecognizer
import com.k2fsa.sherpa.onnx.OnlineRecognizerConfig
import com.k2fsa.sherpa.onnx.OnlineStream
import com.k2fsa.sherpa.onnx.OnlineZipformer2CtcModelConfig
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * Pure on-device streaming speech recognition (sherpa-onnx + local Chinese CTC model).
 *
 * - No cloud ASR, no audio upload: audio frames stay inside AudioRecord -> ONNX.
 * - Network is used ONLY once to download the official model archive into app-private
 *   storage, with SHA-256 verification of both the archive and extracted files.
 * - System SpeechRecognizer remains preferred whenever it exists; this engine is
 *   the fallback for devices (such as HarmonyOS phones without RecognitionService).
 */
object LocalOfflineAsr {
    private const val TAG = "MusicFlowLocalAsr"
    private const val MODEL_DIR_NAME =
        "sherpa-onnx-streaming-zipformer-small-ctc-zh-int8-2025-04-01"
    private const val MODEL_FILE_NAME = "model.int8.onnx"
    private const val TOKENS_FILE_NAME = "tokens.txt"
    private const val ARCHIVE_FILE_NAME = "$MODEL_DIR_NAME.tar.bz2"
    private const val DEFAULT_DOWNLOAD_URL =
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$ARCHIVE_FILE_NAME"

    private const val ARCHIVE_BYTES = 21264113L
    private const val ARCHIVE_SHA256 =
        "b3b309f7ce4a737195fcc6963ea19b0653a7d3401580af5ae0d3e284cbb71f0b"
    private const val MODEL_BYTES = 26342340L
    private const val MODEL_SHA256 =
        "68c9c943840f7d9cf3e8a4970ba50f404feb5277f611fa82b7e72267786fa84a"
    private const val TOKENS_BYTES = 13366L
    private const val TOKENS_SHA256 =
        "6fed8c6c248516f38e7faa19404b57413e8ce259f1cbc1fa4aebc86eac32fdfd"

    private val SUPPORTED_ABIS = setOf("arm64-v8a", "armeabi-v7a")

    private val nativeLoadLock = Any()
    @Volatile private var nativeLibChecked = false
    @Volatile private var nativeLibOk = false

    private val downloadLock = Any()
    @Volatile var downloading: Boolean = false
        private set
    @Volatile var progress: Double = 0.0
        private set
    @Volatile private var cancelRequested = false
    @Volatile private var activeConnection: HttpURLConnection? = null

    @Volatile private var eventSink: ((Map<String, Any?>) -> Unit)? = null

    private val recognizerLock = Any()
    private var sharedRecognizer: OnlineRecognizer? = null

    private class CancelledException : Exception()

    fun setEventSink(sink: ((Map<String, Any?>) -> Unit)?) {
        eventSink = sink
    }

    private fun emit(map: Map<String, Any?>) {
        try {
            eventSink?.invoke(map)
        } catch (_: Throwable) {
        }
    }

    fun nativeLibAvailable(): Boolean {
        if (nativeLibChecked) return nativeLibOk
        synchronized(nativeLoadLock) {
            if (nativeLibChecked) return nativeLibOk
            nativeLibOk = try {
                System.loadLibrary("sherpa-onnx-jni")
                true
            } catch (t: Throwable) {
                Log.w(TAG, "sherpa native library unavailable", t)
                false
            }
            nativeLibChecked = true
            return nativeLibOk
        }
    }

    fun isSupportedOnDevice(): Boolean {
        val abiMatch = try {
            Build.SUPPORTED_ABIS?.any { SUPPORTED_ABIS.contains(it) } == true
        } catch (_: Throwable) {
            false
        }
        if (!abiMatch) return false
        return nativeLibAvailable()
    }

    private fun baseDir(ctx: Context) = File(ctx.filesDir, "offline-asr")
    private fun modelDir(ctx: Context) = File(baseDir(ctx), MODEL_DIR_NAME)
    private fun stampFileIn(dir: File) = File(dir, ".verified")

    fun isModelReady(ctx: Context): Boolean {
        return try {
            val dir = modelDir(ctx)
            val stamp = stampFileIn(dir)
            if (!stamp.isFile) return false
            if (stamp.readText(Charsets.UTF_8).trim() != MODEL_SHA256) return false
            val model = File(dir, MODEL_FILE_NAME)
            val tokens = File(dir, TOKENS_FILE_NAME)
            model.isFile && model.length() == MODEL_BYTES &&
                tokens.isFile && tokens.length() == TOKENS_BYTES
        } catch (_: Throwable) {
            false
        }
    }

    fun statusMap(ctx: Context): Map<String, Any?> = mapOf(
        "supported" to isSupportedOnDevice(),
        "modelReady" to isModelReady(ctx),
        "downloading" to downloading,
        "progress" to progress
    )

    // ---- Model download & verified atomic install ----

    fun startDownload(context: Context, urls: List<String>): Boolean {
        val ctx = context.applicationContext
        synchronized(downloadLock) {
            if (downloading) return true
            if (!isSupportedOnDevice()) {
                emit(mapOf(
                    "type" to "offlineModelError",
                    "message" to "当前设备不支持端侧本地语音模型"))
                return false
            }
            if (isModelReady(ctx)) {
                progress = 1.0
                emit(mapOf("type" to "offlineModelReady", "modelReady" to true))
                return true
            }
            downloading = true
            progress = 0.0
            cancelRequested = false
        }
        val thread = Thread({ runDownload(ctx, urls) }, "mf-offline-asr-download")
        thread.isDaemon = true
        thread.start()
        return true
    }

    fun cancelDownload() {
        cancelRequested = true
        try {
            activeConnection?.disconnect()
        } catch (_: Throwable) {
        }
    }

    private fun runDownload(ctx: Context, urls: List<String>) {
        val dir = baseDir(ctx)
        try {
            dir.mkdirs()
            val partFile = File(dir, "$ARCHIVE_FILE_NAME.part")
            val candidates = (urls.filter {
                it.startsWith("https://") || it.startsWith("http://")
            } + DEFAULT_DOWNLOAD_URL).distinct()

            emit(mapOf(
                "type" to "offlineModelProgress",
                "progress" to 0.0,
                "stage" to "download"))

            var archiveReady = false
            for (u in candidates) {
                if (cancelRequested) throw CancelledException()
                try {
                    downloadOneArchive(u, partFile)
                    archiveReady = true
                    break
                } catch (c: CancelledException) {
                    throw c
                } catch (t: Throwable) {
                    Log.w(TAG, "model download candidate failed", t)
                    try { partFile.delete() } catch (_: Throwable) {}
                }
            }
            if (!archiveReady) throw IOException("all model download candidates failed")

            extractAndInstall(ctx, partFile)
            try { partFile.delete() } catch (_: Throwable) {}

            synchronized(downloadLock) {
                downloading = false
                progress = 1.0
                cancelRequested = false
            }
            emit(mapOf(
                "type" to "offlineModelProgress",
                "progress" to 1.0,
                "stage" to "done"))
            emit(mapOf("type" to "offlineModelReady", "modelReady" to true))
        } catch (_: CancelledException) {
            cleanupPartialFiles(ctx)
            val wasCancelled = synchronized(downloadLock) {
                downloading = false
                progress = 0.0
                cancelRequested = false
                true
            }
            if (wasCancelled) emit(mapOf("type" to "offlineModelCancelled"))
        } catch (t: Throwable) {
            Log.w(TAG, "offline model download failed", t)
            cleanupPartialFiles(ctx)
            synchronized(downloadLock) {
                downloading = false
                progress = 0.0
                cancelRequested = false
            }
            emit(mapOf(
                "type" to "offlineModelError",
                "message" to "本地语音模型下载失败，请检查网络连接后重试"))
        }
    }

    private fun cleanupPartialFiles(ctx: Context) {
        try {
            File(baseDir(ctx), "$ARCHIVE_FILE_NAME.part").delete()
        } catch (_: Throwable) {
        }
    }

    private fun downloadOneArchive(urlStr: String, partFile: File) {
        var currentUrl = urlStr
        var conn: HttpURLConnection? = null
        try {
            for (hop in 0..6) {
                if (cancelRequested) throw CancelledException()
                val c = URL(currentUrl).openConnection() as HttpURLConnection
                conn = c
                activeConnection = c
                c.instanceFollowRedirects = false
                c.connectTimeout = 10000
                c.readTimeout = 20000
                c.requestMethod = "GET"
                c.setRequestProperty("User-Agent", "MusicFlow-OfflineModel/1.0")
                val code = c.responseCode
                if (code in intArrayOf(301, 302, 303, 307, 308)) {
                    val loc = c.getHeaderField("Location")
                    c.disconnect()
                    if (loc.isNullOrBlank()) throw IOException("redirect without location")
                    currentUrl = URL(URL(currentUrl), loc).toString()
                    continue
                }
                if (code != 200) throw IOException("HTTP $code")

                BufferedInputStream(c.inputStream, 64 * 1024).use { input ->
                    FileOutputStream(partFile, false).use { out ->
                        val buf = ByteArray(64 * 1024)
                        var total = 0L
                        var lastEmitMs = 0L
                        while (true) {
                            if (cancelRequested) throw CancelledException()
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            total += n
                            if (total > ARCHIVE_BYTES + 1024 * 1024) {
                                throw IOException("archive larger than expected")
                            }
                            val now = SystemClock.elapsedRealtime()
                            if (now - lastEmitMs >= 250L) {
                                lastEmitMs = now
                                val p = (total.toDouble() / ARCHIVE_BYTES.toDouble())
                                    .coerceIn(0.0, 0.995)
                                synchronized(downloadLock) { progress = p }
                                emit(mapOf(
                                    "type" to "offlineModelProgress",
                                    "progress" to p,
                                    "stage" to "download"))
                            }
                        }
                        out.flush()
                        out.fd.sync()
                    }
                }
                c.disconnect()
                activeConnection = null

                if (partFile.length() != ARCHIVE_BYTES) {
                    throw IOException("archive size mismatch: ${partFile.length()}")
                }
                if (sha256File(partFile) != ARCHIVE_SHA256) {
                    throw IOException("archive sha256 mismatch")
                }
                return
            }
            throw IOException("too many redirects")
        } finally {
            activeConnection = null
            try { conn?.disconnect() } catch (_: Throwable) {}
        }
    }

    @Suppress("DEPRECATION")
    private fun extractAndInstall(ctx: Context, archive: File) {
        if (cancelRequested) throw CancelledException()
        emit(mapOf(
            "type" to "offlineModelProgress",
            "progress" to 0.995,
            "stage" to "extract"))

        val base = baseDir(ctx)
        val staging = File(base, "staging-model")
        val oldBackup = File(base, "old-model")
        staging.deleteRecursively()
        oldBackup.deleteRecursively()
        if (!staging.mkdirs() && !staging.isDirectory) {
            throw IOException("cannot create staging dir")
        }

        try {
            TarArchiveInputStream(
                BZip2CompressorInputStream(
                    BufferedInputStream(FileInputStream(archive), 64 * 1024), true)
            ).use { tar ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    if (cancelRequested) throw CancelledException()
                    val entry = tar.getNextTarEntry() ?: break
                    if (!entry.isFile) continue
                    val rawName = entry.name
                    if (rawName.contains("..")) continue
                    val leaf = rawName.substringAfterLast('/')
                    if (leaf != MODEL_FILE_NAME && leaf != TOKENS_FILE_NAME) continue

                    val target = File(staging, leaf)
                    FileOutputStream(target, false).use { out ->
                        var entryBytes = 0L
                        while (true) {
                            if (cancelRequested) throw CancelledException()
                            val n = tar.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            entryBytes += n
                            val limit = if (leaf == MODEL_FILE_NAME) MODEL_BYTES else TOKENS_BYTES
                            if (entryBytes > limit + 4096) {
                                throw IOException("unexpected extracted entry size")
                            }
                        }
                        out.flush()
                        out.fd.sync()
                    }
                }
            }

            val model = File(staging, MODEL_FILE_NAME)
            val tokens = File(staging, TOKENS_FILE_NAME)
            if (!model.isFile || model.length() != MODEL_BYTES ||
                sha256File(model) != MODEL_SHA256) {
                throw IOException("extracted model verification failed")
            }
            if (!tokens.isFile || tokens.length() != TOKENS_BYTES ||
                sha256File(tokens) != TOKENS_SHA256) {
                throw IOException("extracted tokens verification failed")
            }

            val stampInStaging = stampFileIn(staging)
            stampInStaging.writeText(MODEL_SHA256, Charsets.UTF_8)

            // Reset any cached recognizer bound to previous model files first.
            closeSharedRecognizer()

            val targetDir = modelDir(ctx)
            var movedOld = false
            if (targetDir.exists()) {
                if (!targetDir.renameTo(oldBackup)) {
                    targetDir.deleteRecursively()
                } else {
                    movedOld = true
                }
            }
            val renamed = staging.renameTo(targetDir)
            if (!renamed) {
                staging.copyRecursively(targetDir, overwrite = true)
                stampFileIn(targetDir).writeText(MODEL_SHA256, Charsets.UTF_8)
            }
            if (!isModelReady(ctx)) {
                if (movedOld && oldBackup.exists()) {
                    targetDir.deleteRecursively()
                    oldBackup.renameTo(targetDir)
                }
                throw IOException("installed model failed final check")
            }
            oldBackup.deleteRecursively()
            staging.deleteRecursively()
        } catch (t: Throwable) {
            staging.deleteRecursively()
            throw t
        }
    }

    private fun sha256File(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        val hex = StringBuilder(64)
        for (b in md.digest()) {
            hex.append(String.format("%02x", b.toInt() and 0xff))
        }
        return hex.toString()
    }

    // ---- Streaming recognizer lifecycle ----

    private fun getOrCreateRecognizer(modelPath: String, tokensPath: String): OnlineRecognizer {
        synchronized(recognizerLock) {
            sharedRecognizer?.let { return it }
            if (!nativeLibAvailable()) {
                throw IllegalStateException("sherpa native library not loaded")
            }
            // Official preset for streaming-zipformer-small-ctc-zh-int8 (type 15):
            // only zipformer2Ctc.model + tokens, modelType left as default "".
            val cfg = OnlineRecognizerConfig(
                featConfig = FeatureConfig(sampleRate = 16000, featureDim = 80, dither = 0.0f),
                modelConfig = OnlineModelConfig(
                    zipformer2Ctc = OnlineZipformer2CtcModelConfig(model = modelPath),
                    tokens = tokensPath,
                    numThreads = 2,
                    provider = "cpu",
                    modelType = ""
                ),
                enableEndpoint = false,
                decodingMethod = "greedy_search"
            )
            val rec = OnlineRecognizer(assetManager = null, config = cfg)
            sharedRecognizer = rec
            return rec
        }
    }

    private fun closeSharedRecognizer() {
        synchronized(recognizerLock) {
            val r = sharedRecognizer ?: return
            sharedRecognizer = null
            try { r.release() } catch (_: Throwable) {}
        }
    }

    interface SessionCallback {
        fun onCommandPartial(text: String)
        fun onStandbySegment(text: String)
        fun onCommandFinished(text: String)
        fun onSessionAudioError()
    }

    class Session(
        private val ctx: Context,
        private val commandMode: Boolean,
        private val callback: SessionCallback
    ) {
        @Volatile private var stopped = false
        @Volatile private var activeRecord: AudioRecord? = null
        private var worker: Thread? = null

        fun start() {
            val t = Thread({ runLoop() }, if (commandMode) "mf-local-cmd" else "mf-local-standby")
            t.isDaemon = true
            worker = t
            t.start()
        }

        fun stop() {
            stopped = true
            try {
                activeRecord?.let { r ->
                    try { r.stop() } catch (_: Throwable) {}
                }
            } catch (_: Throwable) {
            }
        }

        private fun cleanText(s: String): String = s.replace(" ", "").trim()

        @SuppressLint("MissingPermission")
        private fun openAudioRecord(): AudioRecord? {
            val minBuf = AudioRecord.getMinBufferSize(
                16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
            ).let { if (it <= 0) 6400 else it }
            val bufSize = maxOf(minBuf * 2, 6400)
            val sources = intArrayOf(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC,
                MediaRecorder.AudioSource.DEFAULT
            )
            for (src in sources) {
                try {
                    val r = AudioRecord(
                        src, 16000, AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT, bufSize)
                    if (r.state == AudioRecord.STATE_INITIALIZED) {
                        activeRecord = r
                        return r
                    }
                    try { r.release() } catch (_: Throwable) {}
                } catch (t: Throwable) {
                    Log.w(TAG, "AudioRecord init failed for source $src", t)
                }
            }
            activeRecord = null
            return null
        }

        private fun runLoop() {
            var stream: OnlineStream? = null
            var record: AudioRecord? = null
            var ns: NoiseSuppressor? = null
            var aec: AcousticEchoCanceler? = null
            var audioFailed = false

            try {
                val dir = modelDir(ctx)
                val rec = getOrCreateRecognizer(
                    File(dir, MODEL_FILE_NAME).absolutePath,
                    File(dir, TOKENS_FILE_NAME).absolutePath
                )
                if (stopped) return

                val s = synchronized(recognizerLock) { rec.createStream() }
                stream = s

                val r = openAudioRecord()
                if (r == null) {
                    audioFailed = true
                    return
                }
                record = r
                try {
                    if (NoiseSuppressor.isAvailable()) {
                        ns = NoiseSuppressor.create(r.audioSessionId)?.apply { enabled = true }
                    }
                } catch (_: Throwable) {
                }
                try {
                    if (AcousticEchoCanceler.isAvailable()) {
                        aec = AcousticEchoCanceler.create(r.audioSessionId)?.apply { enabled = true }
                    }
                } catch (_: Throwable) {
                }

                r.startRecording()
                if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    audioFailed = true
                    return
                }

                val shortBuf = ShortArray(1600) // 100 ms at 16 kHz
                var sessionStartMs = SystemClock.elapsedRealtime()
                var segmentStartMs = sessionStartMs
                var lastTextChangeMs = sessionStartMs
                var prevText = ""
                var lastPartialText = ""
                var lastPartialEmitMs = 0L
                var beepGuardCleared = !commandMode

                while (!stopped) {
                    val n = try {
                        r.read(shortBuf, 0, shortBuf.size)
                    } catch (_: Throwable) {
                        -1
                    }
                    if (stopped) break
                    if (n < 0) {
                        audioFailed = true
                        break
                    }
                    if (n == 0) continue

                    val samples = FloatArray(n)
                    for (i in 0 until n) {
                        samples[i] = shortBuf[i] / 32768.0f
                    }

                    val text: String
                    try {
                        synchronized(recognizerLock) {
                            s.acceptWaveform(samples, 16000)
                            while (rec.isReady(s)) {
                                rec.decode(s)
                            }
                            text = cleanText(rec.getResult(s).text)
                        }
                    } catch (t: Throwable) {
                        Log.w(TAG, "local decode failed", t)
                        audioFailed = true
                        break
                    }

                    val now = SystemClock.elapsedRealtime()

                    // Drop the initial prompt-beep tail so it is never recognized as a command.
                    if (!beepGuardCleared) {
                        if (now - sessionStartMs >= 350L) {
                            try {
                                synchronized(recognizerLock) { rec.reset(s) }
                            } catch (_: Throwable) {}
                            beepGuardCleared = true
                            prevText = ""
                            lastPartialText = ""
                            sessionStartMs = now
                            segmentStartMs = now
                            lastTextChangeMs = now
                        }
                        continue
                    }

                    if (text != prevText) {
                        if (text.isNotEmpty()) lastTextChangeMs = now
                        prevText = text
                    }

                    if (!commandMode) {
                        val dueToSilence = text.isNotEmpty() &&
                            now - lastTextChangeMs >= 1400L
                        val dueToLength = text.isNotEmpty() &&
                            now - segmentStartMs >= 10000L
                        if (dueToSilence || dueToLength) {
                            val outText = text
                            if (!stopped) callback.onStandbySegment(outText)
                            try {
                                synchronized(recognizerLock) { rec.reset(s) }
                            } catch (_: Throwable) {}
                            prevText = ""
                            lastPartialText = ""
                            segmentStartMs = now
                            lastTextChangeMs = now
                        } else if (text.isEmpty() && now - segmentStartMs >= 20000L) {
                            // Periodic state flush on very long non-speech stretches.
                            try {
                                synchronized(recognizerLock) { rec.reset(s) }
                            } catch (_: Throwable) {}
                            segmentStartMs = now
                            lastTextChangeMs = now
                        }
                    } else {
                        if (text.isNotEmpty() && text != lastPartialText &&
                            now - lastPartialEmitMs >= 120L) {
                            lastPartialText = text
                            lastPartialEmitMs = now
                            if (!stopped) callback.onCommandPartial(text)
                        }

                        val doneBySilence = text.isNotEmpty() &&
                            now - lastTextChangeMs >= 1500L
                        val doneByCap = now - sessionStartMs >= 15000L
                        val noSpeechTimeout = text.isEmpty() &&
                            now - sessionStartMs >= 8000L

                        if (doneBySilence || doneByCap || noSpeechTimeout) {
                            if (!stopped) callback.onCommandFinished(text)
                            break
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "local ASR session error", t)
                audioFailed = true
            } finally {
                stopped = true
                activeRecord = null
                try { ns?.release() } catch (_: Throwable) {}
                try { aec?.release() } catch (_: Throwable) {}
                try {
                    if (record != null) {
                        try { record.stop() } catch (_: Throwable) {}
                        record.release()
                    }
                } catch (_: Throwable) {
                }
                val st = stream
                stream = null
                if (st != null) {
                    try {
                        synchronized(recognizerLock) { st.release() }
                    } catch (_: Throwable) {}
                }
                if (audioFailed) {
                    try { callback.onSessionAudioError() } catch (_: Throwable) {}
                }
            }
        }
    }
}
