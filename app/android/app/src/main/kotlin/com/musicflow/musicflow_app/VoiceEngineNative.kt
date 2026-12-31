package com.musicflow.musicflow_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

/**
 * Process-wide, single-instance speech engine shared by MainActivity and
 * VoiceWakeService.
 *
 * Guarantees:
 * - Only ONE SpeechRecognizer exists, so foreground taps, lock-screen wake and
 *   the foreground service can never open competing microphone sessions.
 * - During TTS playback SpeechRecognizer is stopped; on TTS onDone (or watchdog
 *   timeout for broken OEM TTS engines) it resumes into the requested mode.
 * - Partial results are harvested after a silence watchdog so endpointing
 *   never relies solely on OEM recognizer callbacks, with a 15s utterance cap.
 * - STANDBY restarts silently after 300ms on ERROR_NO_MATCH / ERROR_SPEECH_TIMEOUT.
 * - Phone calls / in-call audio modes release the microphone automatically.
 *
 * Contains NO cloud LLM and NO network audio upload: prefers Android's built-in
 * SpeechRecognizer when present, and falls back to on-device sherpa-onnx streaming
 * recognition (LocalOfflineAsr) on devices without a system recognition service.
 * TextToSpeech output remains Android's built-in TTS.
 */
object VoiceEngineNative {
    private const val TAG = "MusicFlowVoice"

    enum class RecogMode { OFF, STANDBY, COMMAND }

    @Volatile
    private var channel: io.flutter.plugin.common.MethodChannel? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val utterSeq = AtomicInteger(0)

    @Volatile
    private var appContext: Context? = null

    // ---- Synced settings ----
    @Volatile var wakeWord: String = "小乐小乐"
    @Volatile var ttsEnabled: Boolean = true
    @Volatile var continuousChat: Boolean = true
    @Volatile var steeringKeyEnabled: Boolean = false
    @Volatile var carScreenWake: Boolean = false
    @Volatile var backgroundWake: Boolean = false

    @Volatile
    var micEnabled: Boolean = true
        private set

    @Volatile
    private var desiredMode: RecogMode = RecogMode.OFF

    private var recognizer: SpeechRecognizer? = null
    private var localSession: LocalOfflineAsr.Session? = null
    private var activeSessionMode: RecogMode = RecogMode.OFF
    @Volatile private var recognizerRunning = false
    @Volatile private var suppressSessionCallbacks = false

    private var tts: TextToSpeech? = null
    @Volatile private var ttsReady = false
    private var pendingSpeakAction: (() -> Unit)? = null
    @Volatile private var speaking = false
    private var currentUtteranceId: String? = null

    private var toneGenerator: ToneGenerator? = null

    private val lastPartialLock = Any()
    private var lastPartial: String = ""

    private var sessionGen = 0
    private var silenceRunnable: Runnable? = null
    private var overallRunnable: Runnable? = null
    private var endOfSpeechRunnable: Runnable? = null
    private var restartRunnable: Runnable? = null
    private var speakFallbackRunnable: Runnable? = null
    private var consecutiveAudioErrors = 0

    fun attach(context: Context, ch: io.flutter.plugin.common.MethodChannel) {
        appContext = context.applicationContext
        channel = ch
        LocalOfflineAsr.setEventSink { map -> handleLocalAsrInfraEvent(map) }
        runOnMain { ensureTts() }
    }

    private fun handleLocalAsrInfraEvent(map: Map<String, Any?>) {
        if (map["type"] == "offlineModelReady") {
            runOnMain {
                val ctx = appContext
                if (ctx != null && micEnabled && !speaking && !isSpeechAvailable(ctx) &&
                    desiredMode == RecogMode.STANDBY) {
                    applyDesiredMode(forceRestart = true)
                }
            }
        }
        sendEvent(map)
    }

    fun getOfflineAsrStatus(context: Context): Map<String, Any?> =
        LocalOfflineAsr.statusMap(context.applicationContext)

    fun downloadOfflineModel(urls: List<String>): Boolean {
        val ctx = appContext ?: return false
        return LocalOfflineAsr.startDownload(ctx, urls)
    }

    fun cancelOfflineModelDownload() {
        LocalOfflineAsr.cancelDownload()
    }

    fun detachChannel(ch: io.flutter.plugin.common.MethodChannel) {
        if (channel === ch) {
            channel = null
            runOnMain {
                // A newer Flutter engine may already have re-attached.
                if (channel != null) return@runOnMain
                // Dart isolate is gone: never keep restarting the mic into a void channel.
                desiredMode = RecogMode.OFF
                stopRecognizerOnly()
                cancelRestart()
                stopSpeakingInternal(resumeAfter = false)
            }
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block()
        else mainHandler.post(block)
    }

    private fun sendEvent(map: Map<String, Any?>) {
        val ch = channel ?: return
        mainHandler.post {
            try {
                ch.invokeMethod("onVoiceEvent", map)
            } catch (_: Exception) {
            }
        }
    }

    fun emitSimpleEvent(type: String) {
        sendEvent(mapOf("type" to type))
    }

    // ---- Settings ----

    fun updateSettings(
        carScreen: Boolean,
        background: Boolean,
        wake: String,
        tts: Boolean,
        continuous: Boolean,
        steering: Boolean
    ) {
        carScreenWake = carScreen
        backgroundWake = background
        val cleanWake = wake.trim()
        wakeWord = if (cleanWake.isNotEmpty()) cleanWake else "小乐小乐"
        ttsEnabled = tts
        continuousChat = continuous
        steeringKeyEnabled = steering
        VoiceWakeService.activeInstance?.refreshNotification()
    }

    // ---- Capability & permissions ----

    fun isSpeechAvailable(context: Context): Boolean {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (SpeechRecognizer.isRecognitionAvailable(context)) return true
            }
        } catch (_: Exception) {
        }
        return try {
            val intent = Intent("android.speech.RecognitionService")
            val list = context.packageManager.queryIntentServices(intent, 0)
            list != null && list.isNotEmpty()
        } catch (_: Exception) {
            false
        }
    }

    fun hasMicPermission(): Boolean {
        val ctx = appContext ?: return false
        return ContextCompat.checkSelfPermission(
            ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    // ---- Public controls called by MethodChannel ----

    fun startStandby(): Boolean {
        var ok = true
        runOnMain {
            if (!micEnabled) { ok = false; return@runOnMain }
            if (!hasMicPermission()) {
                ok = false
                sendEvent(mapOf("type" to "needPermission"))
                return@runOnMain
            }
            val ctx = appContext
            if (ctx == null) {
                ok = false
                sendEvent(mapOf("type" to "unavailable"))
                return@runOnMain
            }
            if (!isSpeechAvailable(ctx)) {
                if (!LocalOfflineAsr.isSupportedOnDevice()) {
                    ok = false
                    sendEvent(mapOf("type" to "unavailable"))
                    return@runOnMain
                }
                if (!LocalOfflineAsr.isModelReady(ctx)) {
                    ok = false
                    sendEvent(mapOf("type" to "offlineModelRequired"))
                    return@runOnMain
                }
            }
            desiredMode = RecogMode.STANDBY
            applyDesiredMode()
        }
        return ok
    }

    fun startCommandListening() {
        runOnMain {
            if (!micEnabled) return@runOnMain
            if (!hasMicPermission()) {
                sendEvent(mapOf("type" to "needPermission"))
                return@runOnMain
            }
            val ctx = appContext
            if (ctx == null) {
                sendEvent(mapOf("type" to "unavailable"))
                return@runOnMain
            }
            if (!isSpeechAvailable(ctx)) {
                if (!LocalOfflineAsr.isSupportedOnDevice()) {
                    sendEvent(mapOf("type" to "unavailable"))
                    return@runOnMain
                }
                if (!LocalOfflineAsr.isModelReady(ctx)) {
                    desiredMode = if (backgroundWake || carScreenWake) RecogMode.STANDBY else RecogMode.OFF
                    sendEvent(mapOf("type" to "offlineModelRequired"))
                    return@runOnMain
                }
            }
            desiredMode = RecogMode.COMMAND
            applyDesiredMode(forceRestart = true)
        }
    }

    fun stopListening() {
        runOnMain {
            desiredMode = RecogMode.OFF
            stopRecognizerOnly()
            cancelRestart()
        }
    }

    fun setMicEnabled(enabled: Boolean) {
        runOnMain {
            micEnabled = enabled
            if (!enabled) {
                desiredMode = RecogMode.OFF
                stopRecognizerOnly()
                stopSpeakingInternal(resumeAfter = false)
                cancelRestart()
            } else {
                if (desiredMode == RecogMode.OFF && (backgroundWake || carScreenWake)) {
                    desiredMode = RecogMode.STANDBY
                }
                applyDesiredMode(forceRestart = true)
            }
            VoiceWakeService.activeInstance?.refreshNotification()
            sendEvent(mapOf("type" to "micState", "enabled" to enabled))
        }
    }

    fun beep() {
        runOnMain { playBeepSound() }
    }

    private fun playBeepSound() {
        try {
            if (toneGenerator == null) {
                // Notification stream, not media: the acknowledgement beep must
                // not register as a media source or pause other apps' audio.
                toneGenerator = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 90)
            }
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_ACK, 130)
        } catch (_: Exception) {
        }
    }

    fun beepThenListen() {
        runOnMain {
            if (!micEnabled) return@runOnMain
            desiredMode = RecogMode.COMMAND
            stopRecognizerOnly()
            playBeepSound()
            val gen = sessionGen
            mainHandler.postDelayed({
                if (gen == sessionGen && desiredMode == RecogMode.COMMAND &&
                    micEnabled && !speaking) {
                    startRecognizerSession(RecogMode.COMMAND)
                }
            }, 210L)
        }
    }

    fun speak(text: String, resumeModeName: String) {
        runOnMain {
            val resumeMode = when (resumeModeName) {
                "standby" -> RecogMode.STANDBY
                "command" -> RecogMode.COMMAND
                else -> RecogMode.OFF
            }
            desiredMode = resumeMode
            // Never talk over ourselves: cancel recognizer and watchdogs first.
            stopRecognizerOnly()
            cancelRestart()
            speaking = true

            if (!ttsEnabled || text.trim().isEmpty()) {
                finishTtsAndResume(null, cancelled = true)
                return@runOnMain
            }
            ensureTts()
            val action: () -> Unit = action@{
                val t = tts
                if (!ttsReady || t == null) {
                    finishTtsAndResume(null, cancelled = true)
                    return@action
                }
                try {
                    val id = "mf_tts_${utterSeq.incrementAndGet()}"
                    currentUtteranceId = id
                    val params = Bundle().apply {
                        putInt(TextToSpeech.Engine.KEY_PARAM_STREAM, AudioManager.STREAM_MUSIC)
                    }
                    // Assistant usage: spoken replies duck other audio briefly
                    // instead of claiming the media focus and pausing the
                    // video or music the user is listening to.
                    val attrs = AudioAttributes.Builder()
                        .setUsage(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                                AudioAttributes.USAGE_ASSISTANT
                            else
                                AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                    t.setAudioAttributes(attrs)
                    val r = t.speak(text, TextToSpeech.QUEUE_FLUSH, params, id)
                    if (r == TextToSpeech.ERROR) {
                        finishTtsAndResume(id, cancelled = true)
                    } else {
                        // Watchdog for OEM TTS engines that drop onDone callbacks.
                        val maxMs = (text.length * 420L + 4000L).coerceIn(6000L, 22000L)
                        val gen = id
                        val task = Runnable {
                            if (speaking && currentUtteranceId == gen) {
                                finishTtsAndResume(gen, cancelled = true, stopTts = true)
                            }
                        }
                        speakFallbackRunnable = task
                        mainHandler.postDelayed(task, maxMs)
                    }
                } catch (_: Exception) {
                    finishTtsAndResume(null, cancelled = true)
                }
            }

            if (ttsReady) {
                action()
            } else {
                pendingSpeakAction = action
                // If TTS service never binds, fail open quickly and resume mode.
                val gen = utterSeq.incrementAndGet()
                currentUtteranceId = "pending_$gen"
                val timeoutTask = Runnable {
                    if (speaking && currentUtteranceId == "pending_$gen") {
                        pendingSpeakAction = null
                        finishTtsAndResume(null, cancelled = true)
                    }
                }
                speakFallbackRunnable = timeoutTask
                mainHandler.postDelayed(timeoutTask, 3500L)
            }
        }
    }

    fun stopSpeaking() {
        runOnMain {
            // Explicit Dart-side stop: Dart decides the next recognizer mode.
            desiredMode = RecogMode.OFF
            stopSpeakingInternal(resumeAfter = false)
        }
    }

    private fun stopSpeakingInternal(resumeAfter: Boolean) {
        pendingSpeakAction = null
        val hadSpeaking = speaking
        speaking = false
        currentUtteranceId = null
        speakFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        speakFallbackRunnable = null
        try { tts?.stop() } catch (_: Exception) {}
        if (hadSpeaking && resumeAfter) {
            sendEvent(mapOf("type" to "ttsDone", "interrupted" to true))
            applyDesiredMode()
        }
    }

    private fun finishTtsAndResume(id: String?, cancelled: Boolean, stopTts: Boolean = false) {
        if (id != null && currentUtteranceId != id) return
        speakFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        speakFallbackRunnable = null
        val wasPending = currentUtteranceId?.startsWith("pending_") == true
        if (wasPending) pendingSpeakAction = null
        speaking = false
        currentUtteranceId = null
        if (stopTts || cancelled) {
            try { tts?.stop() } catch (_: Exception) {}
        }
        sendEvent(mapOf("type" to "ttsDone", "interrupted" to cancelled))
        // Give audio hardware a beat to release before reopening mic.
        mainHandler.postDelayed({
            if (!speaking) applyDesiredMode()
        }, 220L)
    }

    // ---- TTS init ----

    private fun ensureTts() {
        if (tts != null) return
        val ctx = appContext ?: return
        try {
            tts = TextToSpeech(ctx) { status ->
                runOnMain {
                    ttsReady = status == TextToSpeech.SUCCESS
                    val t = tts
                    if (ttsReady && t != null) {
                        val langRes = t.setLanguage(Locale.SIMPLIFIED_CHINESE)
                        if (langRes == TextToSpeech.LANG_MISSING_DATA ||
                            langRes == TextToSpeech.LANG_NOT_SUPPORTED) {
                            ttsReady = false
                        }
                    }
                    val pending = pendingSpeakAction
                    pendingSpeakAction = null
                    if (ttsReady) {
                        pending?.invoke()
                    } else if (pending != null) {
                        finishTtsAndResume(null, cancelled = true)
                    }
                }
            }
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {}
                override fun onDone(utteranceId: String?) {
                    runOnMain {
                        if (utteranceId == currentUtteranceId) {
                            finishTtsAndResume(utteranceId, cancelled = false)
                        }
                    }
                }
                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    runOnMain {
                        if (utteranceId == currentUtteranceId) {
                            finishTtsAndResume(utteranceId, cancelled = true)
                        }
                    }
                }
                override fun onError(utteranceId: String?, errorCode: Int) {
                    runOnMain {
                        if (utteranceId == currentUtteranceId) {
                            finishTtsAndResume(utteranceId, cancelled = true)
                        }
                    }
                }
            })
        } catch (_: Exception) {
            ttsReady = false
        }
    }

    // ---- Recognizer state machine ----

    private fun cancelRestart() {
        restartRunnable?.let { mainHandler.removeCallbacks(it) }
        restartRunnable = null
    }

    private fun cancelSessionTimers() {
        silenceRunnable?.let { mainHandler.removeCallbacks(it) }
        silenceRunnable = null
        overallRunnable?.let { mainHandler.removeCallbacks(it) }
        overallRunnable = null
        endOfSpeechRunnable?.let { mainHandler.removeCallbacks(it) }
        endOfSpeechRunnable = null
    }

    private fun applyDesiredMode(forceRestart: Boolean = false) {
        if (!micEnabled || speaking) {
            stopRecognizerOnly()
            return
        }
        val target = desiredMode
        if (target == RecogMode.OFF) {
            stopRecognizerOnly()
            return
        }
        if (recognizerRunning && activeSessionMode == target && !forceRestart) {
            return
        }
        stopRecognizerOnly()
        startRecognizerSession(target)
    }

    private fun stopRecognizerOnly() {
        stopLocalSession()
        sessionGen++
        cancelSessionTimers()
        suppressSessionCallbacks = true
        recognizerRunning = false
        activeSessionMode = RecogMode.OFF
        synchronized(lastPartialLock) { lastPartial = "" }
        try { recognizer?.stopListening() } catch (_: Exception) {}
        try { recognizer?.cancel() } catch (_: Exception) {}
    }

    private fun scheduleStandbyRestart(delayMs: Long) {
        cancelRestart()
        val target = desiredMode
        if (!micEnabled || target == RecogMode.OFF) return
        val task = Runnable {
            restartRunnable = null
            if (micEnabled && !speaking && desiredMode == target) {
                if (desiredMode != RecogMode.OFF && activeSessionMode == RecogMode.OFF) {
                    applyDesiredMode()
                }
            }
        }
        restartRunnable = task
        mainHandler.postDelayed(task, delayMs)
    }

    private fun isCallOrPhoneModeActive(): Boolean {
        val ctx = appContext ?: return false
        return try {
            val am = ctx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            val m = am?.mode ?: AudioManager.MODE_NORMAL
            m == AudioManager.MODE_IN_CALL ||
                m == AudioManager.MODE_RINGTONE ||
                m == AudioManager.MODE_IN_COMMUNICATION
        } catch (_: Exception) {
            false
        }
    }

    private fun startRecognizerSession(mode: RecogMode) {
        val ctx = appContext ?: return
        if (!micEnabled || speaking) return
        if (!hasMicPermission()) {
            desiredMode = RecogMode.OFF
            sendEvent(mapOf("type" to "needPermission"))
            return
        }
        if (isCallOrPhoneModeActive()) {
            // Phone call in progress: stay off the mic, retry after call settles.
            scheduleStandbyRetryForMode(mode, 2000L)
            return
        }
        if (!isSpeechAvailable(ctx)) {
            if (!LocalOfflineAsr.isSupportedOnDevice()) {
                desiredMode = RecogMode.OFF
                sendEvent(mapOf("type" to "unavailable"))
                return
            }
            if (!LocalOfflineAsr.isModelReady(ctx)) {
                desiredMode = RecogMode.OFF
                sendEvent(mapOf("type" to "offlineModelRequired"))
                return
            }
            startLocalSession(mode)
            return
        }
        stopLocalSession()
        val r = ensureRecognizer(ctx) ?: return

        cancelSessionTimers()
        sessionGen++
        val gen = sessionGen
        suppressSessionCallbacks = false
        activeSessionMode = mode
        synchronized(lastPartialLock) { lastPartial = "" }

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
            putExtra("android.speech.extra.CALLING_PACKAGE", ctx.packageName)
            // Silence hints for engines that honour them (ms).
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS,
                if (mode == RecogMode.STANDBY) 900L else 1500L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                if (mode == RecogMode.STANDBY) 900L else 1700L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                if (mode == RecogMode.STANDBY) 700L else 1500L)
        }

        try {
            recognizerRunning = true
            r.startListening(intent)
            // Overall command utterance cap (~15s) so listening cannot run forever.
            if (mode == RecogMode.COMMAND) {
                val cap = Runnable {
                    if (gen == sessionGen && recognizerRunning && mode == activeSessionMode) {
                        harvestPartialAndFinish("commandTimeout")
                    }
                }
                overallRunnable = cap
                mainHandler.postDelayed(cap, 15000L)
            }
        } catch (e: Exception) {
            Log.w(TAG, "startListening failed", e)
            recognizerRunning = false
            activeSessionMode = RecogMode.OFF
            scheduleStandbyRestart(1500L)
        }
    }

    private fun stopLocalSession() {
        val s = localSession ?: return
        localSession = null
        try { s.stop() } catch (_: Throwable) {}
    }

    private fun startLocalSession(mode: RecogMode) {
        val ctx = appContext ?: return
        stopLocalSession()
        cancelSessionTimers()
        sessionGen++
        val gen = sessionGen
        suppressSessionCallbacks = false
        activeSessionMode = mode
        synchronized(lastPartialLock) { lastPartial = "" }
        consecutiveAudioErrors = 0

        val session = LocalOfflineAsr.Session(
            ctx, mode == RecogMode.COMMAND,
            object : LocalOfflineAsr.SessionCallback {
                override fun onCommandPartial(text: String) {
                    mainHandler.post {
                        if (gen != sessionGen || !recognizerRunning ||
                            activeSessionMode != RecogMode.COMMAND || suppressSessionCallbacks) return@post
                        if (!micEnabled || speaking) return@post
                        sendEvent(mapOf("type" to "partial", "text" to text, "mode" to "command"))
                    }
                }

                override fun onStandbySegment(text: String) {
                    mainHandler.post {
                        if (gen != sessionGen || !recognizerRunning ||
                            activeSessionMode != RecogMode.STANDBY || suppressSessionCallbacks) return@post
                        if (!micEnabled || speaking || desiredMode != RecogMode.STANDBY) return@post
                        sendEvent(mapOf("type" to "utterance", "text" to text, "mode" to "standby"))
                    }
                }

                override fun onCommandFinished(text: String) {
                    mainHandler.post {
                        if (gen != sessionGen || activeSessionMode != mode) return@post
                        stopLocalSession()
                        recognizerRunning = false
                        activeSessionMode = RecogMode.OFF
                        suppressSessionCallbacks = true
                        if (!micEnabled) return@post
                        if (text.isNotEmpty()) {
                            sendEvent(mapOf("type" to "utterance", "text" to text, "mode" to "command"))
                        } else {
                            sendEvent(mapOf("type" to "commandTimeout", "mode" to "command"))
                            if (desiredMode == RecogMode.COMMAND) {
                                desiredMode = if (backgroundWake || carScreenWake) {
                                    RecogMode.STANDBY
                                } else {
                                    RecogMode.OFF
                                }
                                if (!speaking) applyDesiredMode()
                            }
                        }
                    }
                }

                override fun onSessionAudioError() {
                    mainHandler.post {
                        if (gen != sessionGen || activeSessionMode != mode) return@post
                        localSession = null
                        recognizerRunning = false
                        activeSessionMode = RecogMode.OFF
                        suppressSessionCallbacks = true
                        if (!micEnabled || speaking || desiredMode == RecogMode.OFF) return@post
                        consecutiveAudioErrors++
                        if (consecutiveAudioErrors >= 4 || mode == RecogMode.COMMAND) {
                            desiredMode = RecogMode.OFF
                            sendEvent(mapOf("type" to "micReleased", "code" to -1))
                        } else {
                            scheduleStandbyRestart(1500L)
                        }
                    }
                }
            })

        localSession = session
        recognizerRunning = true
        try {
            session.start()
        } catch (t: Throwable) {
            Log.w(TAG, "failed to start local ASR session", t)
            localSession = null
            recognizerRunning = false
            activeSessionMode = RecogMode.OFF
            if (mode == RecogMode.STANDBY) {
                scheduleStandbyRestart(1500L)
            } else {
                desiredMode = RecogMode.OFF
                sendEvent(mapOf("type" to "commandTimeout", "mode" to "command"))
            }
        }
    }

    private fun scheduleStandbyRetryForMode(mode: RecogMode, delayMs: Long) {
        cancelRestart()
        val task = Runnable {
            restartRunnable = null
            if (micEnabled && !speaking && desiredMode == mode) {
                startRecognizerSession(mode)
            }
        }
        restartRunnable = task
        mainHandler.postDelayed(task, delayMs)
    }

    private fun ensureRecognizer(ctx: Context): SpeechRecognizer? {
        recognizer?.let { return it }
        if (!isSpeechAvailable(ctx)) {
            desiredMode = RecogMode.OFF
            sendEvent(mapOf("type" to "unavailable"))
            return null
        }
        return try {
            val created = SpeechRecognizer.createSpeechRecognizer(ctx)
            created.setRecognitionListener(buildListener())
            recognizer = created
            created
        } catch (e: Exception) {
            Log.w(TAG, "createSpeechRecognizer failed", e)
            sendEvent(mapOf("type" to "unavailable"))
            null
        }
    }

    private fun extractBest(results: Bundle?): String {
        val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        return list?.firstOrNull()?.trim() ?: ""
    }

    private fun partialSilenceDelayMs(mode: RecogMode): Long =
        if (mode == RecogMode.STANDBY) 1500L else 2200L

    private fun scheduleSilenceHarvest(mode: RecogMode, delayMs: Long) {
        silenceRunnable?.let { mainHandler.removeCallbacks(it) }
        val gen = sessionGen
        val task = Runnable {
            if (gen != sessionGen || !recognizerRunning || suppressSessionCallbacks) return@Runnable
            harvestPartialAndFinish(null)
        }
        silenceRunnable = task
        mainHandler.postDelayed(task, delayMs)
    }

    private fun harvestPartialAndFinish(fallbackTypeIfEmpty: String?) {
        val mode = activeSessionMode
        val partial: String
        synchronized(lastPartialLock) {
            partial = lastPartial.trim()
            lastPartial = ""
        }
        // Invalidate session and cancel recognizer so a late onResults from the
        // cancelled utterance can never be delivered twice.
        stopRecognizerOnly()

        if (partial.isNotEmpty()) {
            sendEvent(mapOf(
                "type" to "utterance",
                "text" to partial,
                "mode" to if (mode == RecogMode.STANDBY) "standby" else "command"))
        } else if (fallbackTypeIfEmpty != null) {
            sendEvent(mapOf("type" to fallbackTypeIfEmpty, "mode" to "command"))
        } else {
            // Harvested nothing: treat like no-match below.
        }

        if (mode == RecogMode.STANDBY) {
            if (desiredMode == RecogMode.STANDBY) scheduleStandbyRestart(300L)
        } else if (fallbackTypeIfEmpty != null && desiredMode == RecogMode.COMMAND) {
            // Leftover command mode without Dart action: return to standby so
            // the mic is not left hot open indefinitely.
            desiredMode = if (backgroundWake || carScreenWake) RecogMode.STANDBY else RecogMode.OFF
            applyDesiredMode()
        }
    }

    private fun buildListener() = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {
            if (suppressSessionCallbacks) return
            recognizerRunning = true
        }

        override fun onBeginningOfSpeech() {
            if (suppressSessionCallbacks) return
            recognizerRunning = true
        }

        override fun onRmsChanged(rmsdB: Float) {
            if (suppressSessionCallbacks || rmsdB <= 2.0f) return
            val mode = activeSessionMode
            if (mode == RecogMode.OFF) return
            // Voice energy resumed: keep any pending partial harvest alive and
            // push its deadline back instead of cutting off a breath pause.
            endOfSpeechRunnable?.let { mainHandler.removeCallbacks(it) }
            endOfSpeechRunnable = null
            if (silenceRunnable != null) {
                scheduleSilenceHarvest(mode, partialSilenceDelayMs(mode))
            }
        }

        override fun onBufferReceived(buffer: ByteArray?) {}

        override fun onEndOfSpeech() {
            if (suppressSessionCallbacks) return
            // Fallback in case onResults never follows onEndOfSpeech.
            endOfSpeechRunnable?.let { mainHandler.removeCallbacks(it) }
            val gen = sessionGen
            val mode = activeSessionMode
            val fallbackMs = if (mode == RecogMode.COMMAND) 2600L else 1200L
            val task = Runnable {
                if (gen == sessionGen && activeSessionMode != RecogMode.OFF) {
                    harvestPartialAndFinish(if (activeSessionMode == RecogMode.COMMAND) "commandTimeout" else null)
                }
            }
            endOfSpeechRunnable = task
            mainHandler.postDelayed(task, fallbackMs)
        }

        override fun onError(error: Int) {
            if (suppressSessionCallbacks) return
            val mode = activeSessionMode
            cancelSessionTimers()
            recognizerRunning = false
            activeSessionMode = RecogMode.OFF
            synchronized(lastPartialLock) { lastPartial = "" }

            if (!micEnabled || speaking || desiredMode == RecogMode.OFF) return

            when (error) {
                SpeechRecognizer.ERROR_NO_MATCH,
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> {
                    consecutiveAudioErrors = 0
                    if (mode == RecogMode.STANDBY) {
                        // Silent 300ms restart in standby.
                        scheduleStandbyRestart(300L)
                    } else {
                        sendEvent(mapOf("type" to "commandTimeout"))
                    }
                }
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> {
                    desiredMode = RecogMode.OFF
                    sendEvent(mapOf("type" to "needPermission"))
                }
                SpeechRecognizer.ERROR_AUDIO,
                SpeechRecognizer.ERROR_CLIENT -> {
                    consecutiveAudioErrors++
                    if (consecutiveAudioErrors >= 3) {
                        // Mic occupied (phone call, other assistant): release it.
                        desiredMode = RecogMode.OFF
                        sendEvent(mapOf("type" to "micReleased", "code" to error))
                    } else if (mode == RecogMode.STANDBY) {
                        scheduleStandbyRestart(1500L)
                    } else {
                        desiredMode = RecogMode.OFF
                        sendEvent(mapOf("type" to "micReleased", "code" to error))
                    }
                }
                else -> {
                    if (mode == RecogMode.STANDBY) {
                        scheduleStandbyRestart(1500L)
                    } else {
                        desiredMode = RecogMode.OFF
                        sendEvent(mapOf("type" to "commandError", "code" to error))
                    }
                }
            }
        }

        override fun onResults(results: Bundle?) {
            if (suppressSessionCallbacks) return
            val mode = activeSessionMode
            cancelSessionTimers()
            recognizerRunning = false
            activeSessionMode = RecogMode.OFF
            val best = extractBest(results)
            val text = if (best.isNotEmpty()) best else {
                synchronized(lastPartialLock) { lastPartial.also { lastPartial = "" } }
            }
            consecutiveAudioErrors = 0
            if (!micEnabled || speaking) return

            if (text.trim().isNotEmpty()) {
                sendEvent(mapOf(
                    "type" to "utterance",
                    "text" to text,
                    "mode" to if (mode == RecogMode.STANDBY) "standby" else "command"))
            } else if (mode == RecogMode.COMMAND) {
                sendEvent(mapOf("type" to "commandTimeout"))
            }

            // STANDBY continuously re-arms itself; COMMAND waits for Dart to
            // decide next step (avoid racing while a command is executing).
            if (mode == RecogMode.STANDBY && desiredMode == RecogMode.STANDBY) {
                scheduleStandbyRestart(300L)
            }
        }

        override fun onPartialResults(partialResults: Bundle?) {
            if (suppressSessionCallbacks) return
            val text = extractBest(partialResults)
            if (text.isEmpty()) return
            consecutiveAudioErrors = 0
            val mode = activeSessionMode
            synchronized(lastPartialLock) { lastPartial = text }
            if (!micEnabled || speaking) return

            sendEvent(mapOf(
                "type" to "partial",
                "text" to text,
                "mode" to if (mode == RecogMode.STANDBY) "standby" else "command"))

            // Silence watchdog: if partial stops updating for this window and
            // the recognizer does not deliver onResults, harvest it ourselves.
            scheduleSilenceHarvest(mode, partialSilenceDelayMs(mode))
        }

        override fun onEvent(eventType: Int, params: Bundle?) {}
    }
}
