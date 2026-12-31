import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/widgets/voice_overlay_card.dart';
import 'app_navigator.dart';
import 'car_bluetooth_service.dart';
import 'car_voice_bridge.dart';
import 'library_store.dart';
import 'models.dart';
import 'player_controller.dart';
import 'play_mode.dart';
import 'settings_store.dart';
import 'update_service.dart';
import 'voice_command_parser.dart';

enum VoicePhase { idle, standby, listening, executing, speaking }

/// On-device voice assistant orchestrator.
///
/// Uses Android's built-in SpeechRecognizer first, and automatically falls back
/// to a local on-device streaming recognizer (sherpa-onnx) when the system has
/// no recognition service, through [MethodChannel] `musicflow/voice`.
/// Zero LLM APIs, zero API keys, zero cloud ASR / audio uploads by our code.
///
/// Architecture:
/// - Native owns the single SpeechRecognizer instance, partial/silence harvest,
///   TTS playback with microphone pause+resume onDone, and the foreground
///   microphone service (lock-screen capable).
/// - This Dart service owns high-level intent: wake-word matching, direct
///   prefix-stripped commands ("小乐小乐播放晴天"), beep-then-listen, the 8s
///   wake-free follow-up window, command execution, 10% music ducking and the
///   centered large-text overlay with 4 one-tap quick buttons.
///
/// No Timer is created in the constructor or in attach(); every Timer is
/// cancelled in resetForTest / disposeForTest / stopForAppShutdown.
class VoiceAssistantService extends ChangeNotifier with WidgetsBindingObserver {
  VoiceAssistantService._({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('musicflow/voice');

  static final VoiceAssistantService instance = VoiceAssistantService._();

  factory VoiceAssistantService.forTest({MethodChannel? channel}) =>
      VoiceAssistantService._(channel: channel);

  final MethodChannel _channel;

  SettingsStore? _settings;
  LibraryStore? _library;
  PlayerController? _player;

  bool _started = false;
  bool _disposed = false;
  bool _appInForeground = true;
  bool _carScreenOpen = false;

  VoicePhase phase = VoicePhase.idle;
  String heardText = '';
  String replyText = '';
  bool offlineModelSupported = false;
  bool offlineModelReady = false;
  bool offlineModelDownloading = false;
  double offlineModelProgress = 0.0;
  String offlineModelStage = 'download';
  String offlineModelError = '';

  String _sessionBareHint = '正在聆听，说完停一下即可';
  String _lastSettingsSig = '';
  bool _sessionBareQueryAllowed = false;
  bool _followUpActive = false;
  bool _executing = false;
  bool _ducked = false;
  bool _standbyBlockedByError = false;
  bool _modelLatchActive = false;
  bool _resumeVoiceAfterModelDownload = false;
  bool _downloadFromVoicePrompt = false;
  bool _resumeRecheckInFlight = false;
  int _sessionGen = 0;
  String? _lastWakeKey;

  OverlayEntry? _overlayEntry;

  // Non-blocking bottom notice (download progress, failure retry, settings hint).
  OverlayEntry? _noticeEntry;
  String _noticeTitle = '';
  String _noticeMessage = '';
  bool _noticeProgress = false;
  double? _noticeValue;
  String? _noticeActionLabel;
  String? _noticeAction;

  Timer? _autoCloseTimer;
  Timer? _followUpTimer;
  Timer? _maxListenTimer;
  Timer? _partialSilenceTimer;
  Timer? _ttsFallbackTimer;

  bool get isOverlayShowing => _overlayEntry != null;
  bool get followUpWindowActive => _followUpActive;
  bool get isDucked => _ducked;
  bool get standbyBlockedByError => _standbyBlockedByError;

  String get wakeWord => _settings?.voiceWakeWord ?? '小乐小乐';

  String get statusLabel => switch (phase) {
        VoicePhase.listening => _followUpActive ? '接着说，无需再喊唤醒词' : _sessionBareHint,
        VoicePhase.executing => '正在执行，请稍候…',
        VoicePhase.speaking => '语音回复中',
        VoicePhase.standby => '待机中 · 喊「$wakeWord」唤醒',
        VoicePhase.idle => '语音助手已就绪',
      };

  void attach({
    required SettingsStore settings,
    required LibraryStore library,
    required PlayerController player,
  }) {
    if (_settings != settings) {
      _settings?.removeListener(_onSettingsChanged);
      _settings = settings;
      settings.addListener(_onSettingsChanged);
    }
    _library = library;
    _player = player;
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    unawaited(syncFromSettings());
  }

  void setCarScreenOpen(bool open) {
    if (_carScreenOpen == open) return;
    _carScreenOpen = open;
    if (_disposed) return;
    unawaited(syncFromSettings());
  }

  bool _wakeEnabledForContext() {
    final s = _settings;
    if (s == null) return false;
    return s.voiceWakeBackground ||
        (s.voiceWakeCarScreen && _carScreenOpen && _appInForeground);
  }

  bool _wakeFeatureEnabledAny() {
    final s = _settings;
    if (s == null) return false;
    return s.voiceWakeBackground || s.voiceWakeCarScreen;
  }

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);

    CarVoiceBridge.onVoiceTap = triggerManualVoice;
    CarVoiceBridge.onSetMicEnabled = setMicEnabled;
    CarVoiceBridge.onVoiceUnavailable = () {
      _toastOrReply('语音助手正在初始化，请稍后再试');
    };
    CarVoiceBridge.onCarScreenChanged = (open) => setCarScreenOpen(open);
    CarVoiceBridge.micEnabled.addListener(_onBridgeMicChanged);

    try {
      _channel.setMethodCallHandler(_onNativeCall);
    } catch (_) {}

    unawaited(refreshOfflineModelStatus());
    await syncFromSettings(force: true);
  }

  void _onBridgeMicChanged() {
    final enabled = CarVoiceBridge.micEnabled.value;
    if (!enabled && (phase == VoicePhase.listening || phase == VoicePhase.speaking)) {
      _endSessionToIdle(stopNative: false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appInForeground = state == AppLifecycleState.resumed;
    if (_disposed) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_onAppResumedRecheck());
      return;
    }
    // Leaving the app ends a foreground listening/executing session and drops
    // standby that only existed for the visible car screen, so MusicFlow never
    // keeps the microphone open or runs a voice command over another app.
    final bgWake = _settings?.voiceWakeBackground ?? false;
    if (!bgWake &&
        (phase == VoicePhase.listening || phase == VoicePhase.executing)) {
      _endSessionToIdle(stopNative: true);
    }
    unawaited(syncFromSettings());
  }

  /// Returning from system settings must re-check speech availability so the
  /// user never has to toggle wake switches off and on again. Never interrupts
  /// an active listening / speaking / executing session.
  Future<void> _onAppResumedRecheck() async {
    if (_disposed || _resumeRecheckInFlight) return;
    if (phase == VoicePhase.listening ||
        phase == VoicePhase.speaking ||
        phase == VoicePhase.executing) {
      return;
    }
    _resumeRecheckInFlight = true;
    try {
      await refreshOfflineModelStatus();
      if (_disposed) return;
      if (_standbyBlockedByError) {
        final cleared = await _tryClearStandbyBlock();
        if (_disposed || !cleared || _standbyBlockedByError) return;
        await _invoke('stopListening');
        if (_disposed || _standbyBlockedByError) return;
        phase = VoicePhase.idle;
        _hideOverlay();
        _hideNotice();
      }
      if (_disposed || _standbyBlockedByError) return;
      await syncFromSettings(force: true);
    } finally {
      _resumeRecheckInFlight = false;
    }
  }

  Future<T?> _invoke<T>(String method, [Object? args]) async {
    if (_disposed) return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  Future<void> syncFromSettings({bool force = false}) async {
    final s = _settings;
    if (s == null || _disposed) return;
    final sig = [
      s.voiceWakeCarScreen,
      s.voiceWakeBackground,
      s.voiceWakeWord,
      s.voiceTtsEnabled,
      s.voiceContinuousChat,
      s.voiceSteeringKey,
      _carScreenOpen,
      _appInForeground,
    ].join('|');
    if (!force && sig == _lastSettingsSig) return;
    _lastSettingsSig = sig;

    final wakeKey = '${s.voiceWakeCarScreen}|${s.voiceWakeBackground}';
    final wakeJustEnabled = _lastWakeKey != null &&
        wakeKey != _lastWakeKey &&
        (s.voiceWakeCarScreen || s.voiceWakeBackground);
    _lastWakeKey = wakeKey;

    await _invoke('syncVoiceSettings', {
      'carScreen': s.voiceWakeCarScreen,
      'background': s.voiceWakeBackground,
      'wakeWord': s.voiceWakeWord,
      'ttsEnabled': s.voiceTtsEnabled,
      'continuousChat': s.voiceContinuousChat,
      'steeringKey': s.voiceSteeringKey,
    });
    if (_disposed) return;

    // If background wake was enabled earlier and persisted, start the
    // microphone foreground service proactively while app is in foreground.
    if (s.voiceWakeBackground && _appInForeground && CarVoiceBridge.micEnabled.value) {
      await _invoke('startVoiceWakeService');
    }

    if (!CarVoiceBridge.micEnabled.value) return;
    if (_standbyBlockedByError) {
      // Only an explicit settings wake toggle (verified healthy) or a manual
      // user entry point may clear an error latch; ordinary syncs never re-arm.
      final cleared = wakeJustEnabled ? await _tryClearStandbyBlock() : false;
      if (!cleared) {
        if (phase == VoicePhase.standby) phase = VoicePhase.idle;
        _emit();
        return;
      }
    }
    if (_wakeEnabledForContext()) {
      if (phase == VoicePhase.idle && !_standbyBlockedByError) {
        final gen = _sessionGen;
        final ok = await _invoke<bool>('startStandby');
        if (_disposed || _standbyBlockedByError || gen != _sessionGen) return;
        phase = ok == true ? VoicePhase.standby : VoicePhase.idle;
        _emit();
      }
    } else if (phase == VoicePhase.standby) {
      await _invoke('stopListening');
      if (_disposed || _standbyBlockedByError) return;
      phase = VoicePhase.idle;
      _emit();
    }
  }

  Future<bool> _tryClearStandbyBlock() async {
    if (!_standbyBlockedByError) return true;
    final granted = await _invoke<bool>('hasRecordAudioPermission');
    if (_disposed || granted != true) return false;
    var healthy = false;
    final avail = await _invoke<bool>('isSpeechAvailable');
    if (_disposed) return false;
    if (avail == true) {
      healthy = true;
    } else {
      final off = await _offlineStatusInfo();
      if (_disposed) return false;
      if (off != null && off.supported && off.modelReady) {
        healthy = true;
        offlineModelSupported = true;
        offlineModelReady = true;
      }
    }
    if (!healthy) return false;
    _standbyBlockedByError = false;
    _hideNotice();
    _modelLatchActive = false;
    return true;
  }

  Future<({bool supported, bool modelReady, bool downloading})?>
      _offlineStatusInfo() async {
    final raw = await _invoke<Map>('getOfflineAsrStatus');
    if (raw is! Map) return null;
    return (
      supported: raw['supported'] == true,
      modelReady: raw['modelReady'] == true,
      downloading: raw['downloading'] == true,
    );
  }

  /// Queries native offline-model state (used by settings and lifecycle resume).
  Future<void> refreshOfflineModelStatus() async {
    final raw = await _invoke<Map>('getOfflineAsrStatus');
    if (_disposed || raw is! Map) return;
    offlineModelSupported = raw['supported'] == true;
    offlineModelReady = raw['modelReady'] == true;
    offlineModelDownloading = raw['downloading'] == true;
    final p = raw['progress'];
    if (p is num) offlineModelProgress = p.toDouble().clamp(0.0, 1.0);
    if (offlineModelReady) offlineModelError = '';
    _emit();
  }

  static const String _offlineModelGithubUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/'
      'sherpa-onnx-streaming-zipformer-small-ctc-zh-int8-2025-04-01.tar.bz2';

  /// Downloads the local ASR model once (with mirror fallback in native).
  ///
  /// Downloads are always silent on the main UI: when [forVoicePrompt] is true
  /// (manual voice entry) a compact bottom notice shows progress and, once
  /// installed, the pending listen session starts when [resumeVoiceAfter] is
  /// true. When started from the settings page pass `forVoicePrompt: false` so
  /// progress stays inline on that row.
  Future<void> downloadOfflineModel({
    bool resumeVoiceAfter = false,
    bool forVoicePrompt = true,
  }) async {
    if (_disposed) return;
    final prompt = forVoicePrompt || _downloadFromVoicePrompt;
    if (forVoicePrompt) {
      _resumeVoiceAfterModelDownload =
          resumeVoiceAfter || _resumeVoiceAfterModelDownload;
      _downloadFromVoicePrompt = true;
    }
    if (prompt || _modelLatchActive) {
      _modelLatchActive = true;
      _standbyBlockedByError = true;
    }
    if (offlineModelDownloading) {
      if (prompt) {
        _showDownloadNotice();
        _emit();
      }
      return;
    }

    offlineModelSupported = true;
    offlineModelDownloading = true;
    offlineModelProgress = 0.0;
    offlineModelStage = 'download';
    offlineModelError = '';

    if (_modelLatchActive) {
      _sessionGen++;
      _cancelAllSessionTimers();
      _followUpActive = false;
      _executing = false;
      _releaseDuck();
      _phaseSet(VoicePhase.idle);
      heardText = '';
      unawaited(_invoke('stopListening'));
      unawaited(_invoke('stopSpeaking'));
      _hideOverlay();
    }
    if (_downloadFromVoicePrompt) _showDownloadNotice();
    _emit();

    final urls = <String>[
      _offlineModelGithubUrl,
      for (final b in updateMirrorBases) '$b$_offlineModelGithubUrl',
    ];
    final ok =
        await _invoke<bool>('downloadOfflineAsrModel', {'urls': urls});
    if (_disposed) return;
    if (ok == false) {
      final wasPrompt = _downloadFromVoicePrompt;
      offlineModelDownloading = false;
      _resumeVoiceAfterModelDownload = false;
      _downloadFromVoicePrompt = false;
      offlineModelError = '当前设备无法启动本地语音模型下载';
      if (wasPrompt && _modelLatchActive) {
        _showNotice(
          title: '当前设备无法下载本地语音模型',
          message: offlineModelError,
        );
      }
      _emit();
    }
  }

  Future<void> cancelOfflineModelDownload() async {
    if (!offlineModelDownloading) return;
    _resumeVoiceAfterModelDownload = false;
    await _invoke('cancelOfflineAsrDownload');
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    if (call.method == 'onVoiceEvent') {
      final args = call.arguments;
      if (args is Map) await handleVoiceEvent(args);
    }
    return null;
  }

  /// Entry point for native recognizer/TTS/service events and unit tests.
  Future<void> handleVoiceEvent(Map<dynamic, dynamic> args) async {
    if (_disposed) return;
    final type = (args['type'] ?? '').toString();

    switch (type) {
      case 'partial':
        final text = (args['text'] ?? '').toString().trim();
        final mode = (args['mode'] ?? '').toString();
        if (text.isEmpty || !CarVoiceBridge.micEnabled.value) return;
        if (mode == 'standby') {
          // Partial standby results are routinely cut mid-command; only the
          // final utterance may act on the wake word or stripped suffix.
          return;
        }
        // command-mode partial
        if (phase != VoicePhase.listening) return;
        heardText = text;
        _armPartialSilenceTimer();
        _emit();
        break;

      case 'utterance':
        final text = (args['text'] ?? '').toString().trim();
        final mode = (args['mode'] ?? '').toString();
        if (!CarVoiceBridge.micEnabled.value) return;
        if (mode == 'standby') {
          if (phase != VoicePhase.standby && phase != VoicePhase.idle) return;
          if (text.isEmpty) return;
          final after = extractAfterWakeWord(text, wakeWord);
          if (after == null) return; // no wake word: never act on ambient speech
          if (after.isNotEmpty) {
            await _startActiveSession(initialText: after);
          } else {
            await _startActiveSession();
          }
        } else {
          if (phase != VoicePhase.listening) return;
          if (text.isEmpty) return;
          _cancelTimer(_partialSilenceTimer);
          _partialSilenceTimer = null;
          await _executeText(text);
        }
        break;

      case 'ttsDone':
        if (phase != VoicePhase.speaking) return;
        _onTtsFinished();
        break;

      case 'commandTimeout':
        if (phase != VoicePhase.listening) return;
        _cancelTimer(_partialSilenceTimer);
        if (heardText.trim().isNotEmpty) {
          await _executeText(heardText);
        } else if (_followUpActive) {
          // Quiet silence inside the 8s follow-up window must not nag via TTS.
          _endFollowUpWindow();
        } else {
          await _presentReply('没太听清，你可以再试一次或点下面快捷按钮', speak: true);
        }
        break;

      case 'commandError':
        if (phase != VoicePhase.listening) return;
        if (heardText.trim().isNotEmpty) {
          // Local controls often already arrived in partial results.
          await _executeText(heardText);
        } else if (_followUpActive) {
          _endFollowUpWindow();
        } else {
          await _presentReply('语音识别暂时不可用，请检查网络或稍后再试', speak: true);
        }
        break;

      case 'micReleased':
        // Phone call or system took microphone: release cleanly, keep music.
        _endSessionToIdle(stopNative: true, reply: '麦克风已释放');
        break;

      case 'needPermission':
        // Never auto-request permission from an event callback (loop risk).
        await _blockStandbyForError(
            '需要麦克风权限才能语音点歌，请在系统弹窗或设置中允许');
        break;

      case 'unavailable':
        await _blockStandbyForError(
            '这台设备未检测到可用的系统语音识别服务，请先启用系统语音服务');
        break;

      case 'offlineModelRequired':
        await _blockForOfflineModelNeeded();
        break;

      case 'offlineModelProgress':
        offlineModelDownloading = true;
        offlineModelError = '';
        final p = args['progress'];
        if (p is num) offlineModelProgress = p.toDouble().clamp(0.0, 1.0);
        final stage = (args['stage'] ?? '').toString();
        if (stage.isNotEmpty) offlineModelStage = stage;
        if (_downloadFromVoicePrompt) _showDownloadNotice();
        _emit();
        break;

      case 'offlineModelReady':
        final handleVoiceUi = _modelLatchActive ||
            _downloadFromVoicePrompt ||
            _resumeVoiceAfterModelDownload;
        final resumeVoice = _resumeVoiceAfterModelDownload;
        _modelLatchActive = false;
        _resumeVoiceAfterModelDownload = false;
        _downloadFromVoicePrompt = false;
        offlineModelSupported = true;
        offlineModelReady = true;
        offlineModelDownloading = false;
        offlineModelProgress = 1.0;
        offlineModelStage = 'done';
        offlineModelError = '';
        if (handleVoiceUi) {
          _standbyBlockedByError = false;
          _hideNotice();
        }
        _emit();
        if (handleVoiceUi) {
          if (resumeVoice && CarVoiceBridge.micEnabled.value) {
            await _startActiveSession(fromManualTap: true);
          } else {
            if (phase == VoicePhase.idle) _hideOverlay();
            await syncFromSettings(force: true);
          }
        } else if (!_standbyBlockedByError &&
            (phase == VoicePhase.idle || phase == VoicePhase.standby)) {
          await syncFromSettings(force: true);
        }
        break;

      case 'offlineModelError':
        offlineModelDownloading = false;
        final wasPrompt = _downloadFromVoicePrompt;
        _downloadFromVoicePrompt = false;
        final msg = (args['message'] ?? '').toString().trim();
        offlineModelError = msg.isEmpty ? '本地语音模型下载失败，请重试' : msg;
        if (wasPrompt) {
          _standbyBlockedByError = true;
          _sessionGen++;
          _cancelAllSessionTimers();
          _followUpActive = false;
          _executing = false;
          _releaseDuck();
          _phaseSet(VoicePhase.idle);
          _showNotice(
            title: '本地语音模型下载失败',
            message: offlineModelError,
            actionLabel: '重试',
            action: 'retry-download',
          );
        }
        _emit();
        break;

      case 'offlineModelCancelled':
        offlineModelDownloading = false;
        final wasPrompt = _downloadFromVoicePrompt;
        _downloadFromVoicePrompt = false;
        if (wasPrompt && _modelLatchActive && !offlineModelReady) {
          _resumeVoiceAfterModelDownload = false;
          _showNotice(
            title: '已取消下载本地语音模型',
            message: '模型约 21 MB，下载一次后即可离线使用',
            actionLabel: '重新下载',
            action: 'download',
          );
        }
        _emit();
        break;

      case 'micState':
        final enabled = args['enabled'] is bool ? args['enabled'] as bool : true;
        CarVoiceBridge.micEnabled.value = enabled;
        if (!enabled) {
          _endSessionToIdle(stopNative: false);
        } else if (phase == VoicePhase.idle &&
            !_disposed &&
            !_standbyBlockedByError) {
          await syncFromSettings(force: true);
        }
        break;

      case 'steeringKey':
        await triggerManualVoice();
        break;
    }
  }

  Future<void> _blockStandbyForError(String message,
      {bool showNotice = false}) async {
    _standbyBlockedByError = true;
    _modelLatchActive = false;
    _downloadFromVoicePrompt = false;
    _sessionGen++;
    _cancelAllSessionTimers();
    _followUpActive = false;
    _executing = false;
    _releaseDuck();
    _phaseSet(VoicePhase.idle);
    replyText = message;
    unawaited(_invoke('stopSpeaking'));
    unawaited(_invoke('stopListening'));
    _hideOverlay();
    // Automatic standby failures (app launch, car screen wake, native events)
    // stay silent: settings shows the model row and a manual tap explains it.
    if (showNotice) {
      _showNotice(
        title: message,
        actionLabel: '去设置',
        action: 'open-settings',
      );
    }
    _emit();
  }

  Future<void> _blockForOfflineModelNeeded() async {
    offlineModelReady = false;
    _standbyBlockedByError = true;
    _modelLatchActive = true;
    _sessionGen++;
    _cancelAllSessionTimers();
    _followUpActive = false;
    _executing = false;
    _releaseDuck();
    _phaseSet(VoicePhase.idle);
    offlineModelError = '';
    unawaited(_invoke('stopSpeaking'));
    unawaited(_invoke('stopListening'));
    _hideOverlay();
    _emit();
  }

  /// Big car voice button / steering-wheel voice key entry.
  Future<void> triggerManualVoice() async {
    if (_disposed) return;
    _hideNotice();

    // Explicit tap turns microphone back on if user had muted it.
    if (!CarVoiceBridge.micEnabled.value) {
      await setMicEnabled(true);
    }

    final granted = await _invoke<bool>('hasRecordAudioPermission');
    if (_disposed) return;
    if (granted == false) {
      final req = await _invoke<bool>('requestRecordAudio');
      if (_disposed) return;
      if (req != true) {
        await _blockStandbyForError(
            '没有麦克风权限，请在系统设置里允许 MusicFlow 使用麦克风',
            showNotice: true);
        return;
      }
    }

    final avail = await _invoke<bool>('isSpeechAvailable');
    if (_disposed) return;
    if (avail != true) {
      final off = await _offlineStatusInfo();
      if (_disposed) return;
      if (off != null && off.supported) {
        offlineModelSupported = true;
        if (off.modelReady) {
          offlineModelReady = true;
          _modelLatchActive = false;
          _standbyBlockedByError = false;
          await _startActiveSession(fromManualTap: true);
          return;
        }
        await downloadOfflineModel(
            resumeVoiceAfter: true, forVoicePrompt: true);
        return;
      }
      await _blockStandbyForError(
          '这台设备没有可用的系统语音识别服务，请在系统设置中开启',
          showNotice: true);
      return;
    }

    // Verified healthy explicit user retry: release any prior error latch.
    _standbyBlockedByError = false;
    _modelLatchActive = false;
    await _startActiveSession(fromManualTap: true);
  }

  Future<void> openSpeechSettings() => _invoke('openSpeechSettings');

  Future<void> _startActiveSession({String? initialText, bool fromManualTap = false}) async {
    if (_disposed || !CarVoiceBridge.micEnabled.value) return;
    if (_standbyBlockedByError && !fromManualTap) return;
    final gen = ++_sessionGen;
    _executing = false;
    _cancelAllSessionTimers();
    _followUpActive = false;
    _hideNotice();
    _sessionBareQueryAllowed = true;
    _sessionBareHint = fromManualTap ? '请说出歌名或指令' : '我在听，请说…';

    if (initialText != null && initialText.trim().isNotEmpty) {
      // "小乐小乐播放晴天": stripped prefix goes straight to execution.
      heardText = initialText.trim();
      await _executeText(heardText, allowBareQuery: true, sessionGen: gen);
      return;
    }

    _phaseSet(VoicePhase.listening);
    heardText = '';
    replyText = '';
    _ensureDucked();
    _showOverlay();
    _emit();

    // Native stops recognizer, plays short "滴", then opens command listening.
    await _invoke('beepThenListen');
    if (_disposed || _standbyBlockedByError || gen != _sessionGen) return;

    _maxListenTimer = Timer(const Duration(seconds: 15), () {
      if (_disposed || gen != _sessionGen || phase != VoicePhase.listening) return;
      if (heardText.trim().isNotEmpty) {
        unawaited(_executeText(heardText));
      } else {
        unawaited(_presentReply('没有听清，请再试一次或点下面快捷按钮', speak: true));
      }
    });
  }

  void _phaseSet(VoicePhase p) {
    phase = p;
  }

  void _armPartialSilenceTimer() {
    final gen = _sessionGen;
    // Once the user starts speaking in the follow-up window, never cut them
    // off at the fixed 8s deadline; execution or timeout decides afterwards.
    if (_followUpActive) {
      _cancelTimer(_followUpTimer);
      _followUpTimer = null;
    }
    _cancelTimer(_partialSilenceTimer);
    _partialSilenceTimer = Timer(const Duration(milliseconds: 2800), () {
      if (_disposed || gen != _sessionGen || phase != VoicePhase.listening) return;
      if (heardText.trim().isNotEmpty) {
        unawaited(_executeText(heardText));
      }
    });
  }

  // ---- Command execution ----

  bool _isGenCurrent(int gen) => !_disposed && gen == _sessionGen;

  Future<void> _executeText(String rawText,
      {bool? allowBareQuery, int? sessionGen}) async {
    if (_disposed || _executing) return;
    final text = rawText.trim();
    if (text.isEmpty) return;

    final gen = sessionGen ?? ++_sessionGen;
    _executing = true;
    _followUpActive = false;
    _cancelTimer(_partialSilenceTimer);
    _partialSilenceTimer = null;
    _cancelTimer(_maxListenTimer);
    _maxListenTimer = null;
    _cancelTimer(_followUpTimer);
    _followUpTimer = null;

    heardText = text;
    replyText = '';
    _phaseSet(VoicePhase.executing);

    try {
      await _invoke('stopListening');
      if (!_isGenCurrent(gen)) return;
      _ensureDucked();
      _showOverlay();
      _emit();

      final store = _library;
      final player = _player;
      if (store == null || player == null) {
        await _presentReply('播放器还没准备好，请稍后再试',
            speak: false, gen: gen);
        return;
      }

      final allowBare = allowBareQuery ?? _sessionBareQueryAllowed;
      final names = store.playlists.map((e) => e.name).toList();
      final cmd = parseVoiceCommand(
        text,
        wakeWord: wakeWord,
        stripWakePrefix: true,
        allowBareQuery: allowBare,
        playlistNames: names,
      );

      Song? libraryFallbackHit;
      if (cmd.type == VoiceCommandType.unknown && !allowBare) {
        // Follow-up convenience: allow bare title ONLY when it strongly
        // matches a track the user already likes / recently played.
        final pool = <Song>[...store.liked, ...store.recent];
        final m = pickBestSongForVoice(pool, text);
        if (m != null && scoreSongForVoice(m, text) >= 0.82) {
          libraryFallbackHit = m;
        }
      }

      String reply;
      const speak = true;

      if (libraryFallbackHit != null) {
        final pool = <Song>[...store.liked, ...store.recent];
        if (!_isGenCurrent(gen)) return;
        await player.playSong(libraryFallbackHit, context: pool);
        if (!_isGenCurrent(gen)) return;
        reply = '为你播放${libraryFallbackHit.name}';
      } else {
        switch (cmd.type) {
          case VoiceCommandType.next:
            await player.next();
            if (!_isGenCurrent(gen)) return;
            reply = '好的，下一首';
            break;
          case VoiceCommandType.previous:
            await player.previous();
            if (!_isGenCurrent(gen)) return;
            reply = '好的，上一首';
            break;
          case VoiceCommandType.pause:
            if (player.audioRunning) {
              await player.toggle();
              if (!_isGenCurrent(gen)) return;
            }
            reply = '已暂停播放';
            break;
          case VoiceCommandType.resume:
            await player.resumeSaved();
            if (!_isGenCurrent(gen)) return;
            reply = '继续播放';
            break;
          case VoiceCommandType.playMode:
            final m = cmd.mode;
            if (m != null) {
              player.setMode(m);
              reply = '已切换为${m.label}';
            } else {
              reply = '好的';
            }
            break;
          case VoiceCommandType.volume:
            if (cmd.volumeLevel != null) {
              await player.setVolume(cmd.volumeLevel!);
              if (!_isGenCurrent(gen)) return;
              reply = '音量已调到 ${(cmd.volumeLevel! * 100).round()}%';
            } else if (cmd.volumeDelta != null) {
              final nextV =
                  (player.unduckedVolume + cmd.volumeDelta!).clamp(0.0, 1.0);
              await player.setVolume(nextV);
              if (!_isGenCurrent(gen)) return;
              reply = cmd.volumeDelta! > 0 ? '音量已调大' : '音量已调小';
            } else {
              reply = '好的';
            }
            break;
          case VoiceCommandType.mute:
            await player.setMuted(true);
            if (!_isGenCurrent(gen)) return;
            reply = '已静音';
            break;
          case VoiceCommandType.unmute:
            await player.setMuted(false);
            if (!_isGenCurrent(gen)) return;
            reply = '声音已恢复';
            break;

          case VoiceCommandType.like:
            final song = player.currentSong;
            if (song == null) {
              reply = '当前没有正在播放的歌曲';
            } else if (store.isLiked(song)) {
              reply = '这首歌已经在喜欢列表里啦';
            } else {
              await store.toggleLike(song);
              if (!_isGenCurrent(gen)) return;
              reply = '已加入我喜欢';
            }
            break;
          case VoiceCommandType.unlike:
            final song = player.currentSong;
            if (song == null) {
              reply = '当前没有正在播放的歌曲';
            } else if (!store.isLiked(song)) {
              reply = '这首歌不在喜欢列表里';
            } else {
              await store.toggleLike(song);
              if (!_isGenCurrent(gen)) return;
              reply = '已取消喜欢';
            }
            break;

          case VoiceCommandType.addToPlaylist:
            final song = player.currentSong;
            if (song == null) {
              reply = '当前没有正在播放的歌曲';
            } else if (cmd.query.isEmpty) {
              reply = '请说加到哪个歌单，例如加到通勤歌单';
            } else {
              final pl = _matchPlaylist(cmd.query);
              if (pl == null) {
                reply = '没找到叫「${cmd.query}」的歌单，可以试试说新建歌单';
              } else {
                final ok = await store.addSong(pl.id, song);
                if (!_isGenCurrent(gen)) return;
                reply = ok ? '已把这首歌加到「${pl.name}」' : '添加失败了，请稍后再试';
              }
            }
            break;

          case VoiceCommandType.createPlaylistAndAdd:
            final name = cmd.query.isNotEmpty
                ? cmd.query
                : _uniquePlaylistName('车载歌单');
            try {
              final created = await store.create(name);
              if (!_isGenCurrent(gen)) return;
              final current = player.currentSong;
              if (current != null) {
                await store.addSong(created.id, current);
                if (!_isGenCurrent(gen)) return;
                reply = '已创建歌单「${created.name}」并加入当前歌曲';
              } else {
                reply = '已创建歌单「${created.name}」';
              }
            } catch (_) {
              if (!_isGenCurrent(gen)) return;
              reply = '新建歌单失败了，请稍后再试';
            }
            break;

          case VoiceCommandType.playLiked:
            if (store.liked.isEmpty) {
              try {
                await store.refresh(silent: true);
              } catch (_) {}
            }
            if (!_isGenCurrent(gen)) return;
            if (store.liked.isEmpty) {
              reply = '你的喜欢列表还是空的，先去喜欢几首歌吧';
            } else {
              await player.playQueue(store.liked, 0);
              if (!_isGenCurrent(gen)) return;
              reply = '为你播放我喜欢的歌曲';
            }
            break;

          case VoiceCommandType.playRecent:
            if (store.recent.isEmpty) {
              try {
                await store.refresh(silent: true);
              } catch (_) {}
            }
            if (!_isGenCurrent(gen)) return;
            if (store.recent.isEmpty) {
              reply = '还没有最近播放的记录';
            } else {
              await player.playQueue(store.recent, 0);
              if (!_isGenCurrent(gen)) return;
              reply = '为你播放最近播放的歌曲';
            }
            break;

          case VoiceCommandType.playLocal:
            reply = await _playLocalTracks(player, store, gen: gen);
            if (!_isGenCurrent(gen)) return;
            break;

          case VoiceCommandType.playPlaylist:
            final pl = _matchPlaylist(cmd.query);
            if (pl == null) {
              reply = '没找到叫「${cmd.query}」的歌单';
            } else {
              final songs = await _playlistSongs(pl.id, gen: gen);
              if (!_isGenCurrent(gen)) return;
              if (songs.isEmpty) {
                reply = '歌单「${pl.name}」里还没有歌曲';
              } else {
                await player.playQueue(songs, 0);
                if (!_isGenCurrent(gen)) return;
                reply = '为你播放歌单「${pl.name}」';
              }
            }
            break;

          case VoiceCommandType.playQuery:
            reply = await _playVoiceQuery(cmd.query, cmd.artist, player, store,
                gen: gen);
            if (!_isGenCurrent(gen)) return;
            break;

          case VoiceCommandType.exitCar:
            final exit = CarVoiceBridge.onExitCarScreen;
            if (CarBluetoothService.instance.isCarScreenOpen && exit != null) {
              exit();
              reply = '已退出车载界面，音乐继续播放';
            } else if (CarBluetoothService.instance.isCarScreenOpen) {
              rootNavigatorKey.currentState?.maybePop();
              reply = '已退出车载界面，音乐继续播放';
            } else {
              reply = '当前不在车载界面';
            }
            break;

          case VoiceCommandType.goBack:
            _endSessionToIdle(stopNative: false);
            await _restoreStandbyAfterExit();
            return;

          case VoiceCommandType.closeAssistant:
            _endSessionToIdle(stopNative: true);
            final idleGen = _sessionGen;
            if (!_standbyBlockedByError &&
                _wakeFeatureEnabledAny() &&
                CarVoiceBridge.micEnabled.value) {
              final ok = await _invoke<bool>('startStandby');
              if (_isGenCurrent(idleGen) &&
                  !_standbyBlockedByError &&
                  ok == true) {
                phase = VoicePhase.standby;
                _emit();
              }
            }
            return;

          case VoiceCommandType.unknown:
            reply = '没太听懂这句话。你可以说播放某首歌，或直接点下面的快捷按钮';
            break;
        }
      }

      await _presentReply(reply, speak: speak, gen: gen);
    } catch (_) {
      if (_isGenCurrent(gen)) {
        await _presentReply('执行失败了，请再试一次或点快捷按钮', speak: true, gen: gen);
      }
    } finally {
      if (gen == _sessionGen) _executing = false;
    }
  }

  UserPlaylist? _matchPlaylist(String query) {
    final store = _library;
    if (store == null) return null;
    final names = store.playlists.map((p) => p.name).toList();
    final matchedName = bestFuzzyPlaylistMatch(query, names);
    if (matchedName == null) return null;
    for (final p in store.playlists) {
      if (p.name == matchedName) return p;
    }
    return null;
  }

  String _uniquePlaylistName(String base) {
    final store = _library;
    if (store == null) return base;
    final existing = store.playlists.map((p) => p.name).toSet();
    if (!existing.contains(base)) return base;
    var i = 2;
    while (existing.contains('$base $i')) {
      i++;
    }
    return '$base $i';
  }

  Future<List<Song>> _playlistSongs(String id, {int? gen}) async {
    final store = _library;
    if (store == null) return const [];
    final cached = store.playlistTracksCache[id];
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final raw = await store.engine.library();
      if (gen != null && !_isGenCurrent(gen)) return const [];
      final list = raw['playlists'];
      if (list is List) {
        for (final e in list) {
          if (e is! Map || (e['id'] ?? '').toString() != id) continue;
          final tracks = e['tracks'];
          if (tracks is List) {
            return [
              for (final t in tracks)
                if (t is Map)
                  Song.fromJson(Map<String, dynamic>.from(
                      t['song'] is Map ? t['song'] as Map : t)),
            ];
          }
        }
      }
    } catch (_) {}
    try {
      return await store.engine.playlistTracks(id);
    } catch (_) {
      return const [];
    }
  }

  Future<String> _playLocalTracks(PlayerController player, LibraryStore store,
      {required int gen}) async {
    try {
      final locals = await store.engine.localTracks();
      if (!_isGenCurrent(gen)) return '';
      final songs = <Song>[for (final t in locals) t.toSong()];
      if (songs.isEmpty) return '还没有下载到本地的歌曲';
      await player.playQueue(songs, 0);
      return '为你播放本地下载的歌曲';
    } catch (_) {
      if (!_isGenCurrent(gen)) return '';
      return '读取本地歌曲失败了，请稍后再试';
    }
  }

  Future<String> _playVoiceQuery(
      String query, String? artist, PlayerController player, LibraryStore store,
      {required int gen}) async {
    final q = query.trim();
    if (q.isEmpty) return '没听清歌名，请再说一次';
    final engine = store.engine;

    Future<List<Song>> doSearch(String text) async {
      try {
        final r = await engine
            .search(text, timeout: const Duration(seconds: 4))
            .timeout(const Duration(seconds: 6));
        return r.songs;
      } catch (_) {
        return const [];
      }
    }

    final artistName = artist?.trim() ?? '';
    final hasArtist = artistName.isNotEmpty;
    final combined = hasArtist ? '$artistName $q' : q;
    var candidates = await doSearch(combined);
    if (!_isGenCurrent(gen)) return '';

    var best =
        pickBestSongForVoice(candidates, q, artist: hasArtist ? artistName : null);
    if (best == null && hasArtist) {
      // Parser splits on the first 「的」, which also splits titles like
      // 「我们的爱」 into artist=我们 / title=爱. Retry the intact phrase with
      // relaxed (artist-free) matching before touching any title fragment.
      final fullTitle = '$artistName的$q';
      final relaxed = await doSearch(fullTitle);
      if (!_isGenCurrent(gen)) return '';
      final relaxedBest = pickBestSongForVoice(relaxed, fullTitle) ??
          (q.length >= 2 ? pickBestSongForVoice(relaxed, q) : null);
      if (relaxedBest != null) {
        if (!_isGenCurrent(gen)) return '';
        await player.playSong(relaxedBest,
            context: relaxed.isNotEmpty ? relaxed : candidates);
        return _isGenCurrent(gen) ? '为你播放${relaxedBest.name}' : '';
      }

      if (candidates.isEmpty && combined != q) {
        candidates = await doSearch(q);
        if (!_isGenCurrent(gen)) return '';
      }
      // Title-only second pass on combined candidates.
      best = pickBestSongForVoice(candidates, q);
    }
    if (best == null && combined != q) {
      final more = await doSearch(q);
      if (!_isGenCurrent(gen)) return '';
      final merged = <Song>[...candidates, ...more];
      best = pickBestSongForVoice(merged, q);
      if (best != null && merged.isNotEmpty) candidates = merged;
    }

    if (!_isGenCurrent(gen)) return '';
    if (best == null) {
      if (candidates.isEmpty) {
        return '没搜到「$q」，请检查网络或换个歌名试试';
      }
      return '找到一些结果但不太确定是哪首，请补充歌手名，比如$q加歌手名';
    }

    await player.playSong(best, context: candidates);
    return _isGenCurrent(gen) ? '为你播放${best.name}' : '';
  }

  // ---- TTS, ducking, follow-up window & overlay lifecycle ----

  Future<void> _presentReply(
    String reply, {
    required bool speak,
    bool allowFollowUp = true,
    bool sticky = false,
    int? gen,
  }) async {
    if (_disposed || (gen != null && !_isGenCurrent(gen))) return;
    _cancelTimer(_autoCloseTimer);
    _autoCloseTimer = null;
    replyText = reply;
    _showOverlay();

    final s = _settings;
    final wantTts = speak &&
        allowFollowUp &&
        !_standbyBlockedByError &&
        (s?.voiceTtsEnabled ?? true) &&
        reply.trim().isNotEmpty;

    if (wantTts) {
      _ensureDucked();
      _phaseSet(VoicePhase.speaking);
      _emit();
      final resumeMode = _resumeModeAfterTts(s);
      await _invoke('speak', {'text': reply, 'resumeMode': resumeMode});
      if (_disposed ||
          (gen != null && !_isGenCurrent(gen)) ||
          phase != VoicePhase.speaking) {
        return;
      }
      // Safety net if OEM TTS never returns onDone and native watchdog fails.
      // Must land after native's length*420+4000 (min 6s) watchdog.
      _cancelTimer(_ttsFallbackTimer);
      final ms = (reply.length * 420 + 4500).clamp(6500, 23000);
      _ttsFallbackTimer = Timer(Duration(milliseconds: ms), () {
        if (_disposed ||
            (gen != null && !_isGenCurrent(gen)) ||
            phase != VoicePhase.speaking) {
          return;
        }
        _onTtsFinished();
      });
    } else {
      _phaseSet(VoicePhase.idle);
      _onTtsFinished(
          fromDirectNonTts: true,
          allowFollowUp: allowFollowUp,
          sticky: sticky);
    }
  }

  String _resumeModeAfterTts(SettingsStore? s) {
    if (!CarVoiceBridge.micEnabled.value) return 'off';
    if (s?.voiceContinuousChat ?? true) return 'command';
    if (_wakeEnabledForContext()) return 'standby';
    return 'off';
  }

  void _onTtsFinished({
    bool fromDirectNonTts = false,
    bool allowFollowUp = true,
    bool sticky = false,
  }) {
    if (_disposed) return;
    _cancelTimer(_ttsFallbackTimer);
    _ttsFallbackTimer = null;

    final s = _settings;
    final micOn = CarVoiceBridge.micEnabled.value;
    final continuous = allowFollowUp &&
        !_standbyBlockedByError &&
        (s?.voiceContinuousChat ?? true) &&
        micOn;

    if (continuous) {
      _followUpActive = true;
      _sessionBareQueryAllowed = false;
      _phaseSet(VoicePhase.listening);
      heardText = '';
      _ensureDucked();
      if (fromDirectNonTts) {
        // When TTS was disabled we bypassed native speak(), so start command
        // recognition explicitly for the follow-up window.
        unawaited(_invoke('startCommandListening'));
      }
      _cancelTimer(_followUpTimer);
      _followUpTimer = Timer(const Duration(seconds: 8), _endFollowUpWindow);
    } else {
      _followUpActive = false;
      final canStandby = allowFollowUp &&
          !sticky &&
          !_standbyBlockedByError &&
          _wakeEnabledForContext() &&
          micOn;
      _phaseSet(canStandby ? VoicePhase.standby : VoicePhase.idle);
      _releaseDuck();
      if (fromDirectNonTts || !allowFollowUp || sticky || _standbyBlockedByError) {
        unawaited(_invoke(
            phase == VoicePhase.standby ? 'startStandby' : 'stopListening'));
      }
    }

    // Result card auto-hides after ~3s or on tap; follow-up mic window runs its
    // full 8 seconds even if the card already closed.
    _cancelTimer(_autoCloseTimer);
    _autoCloseTimer = null;
    if (!sticky) {
      _autoCloseTimer = Timer(const Duration(seconds: 3), () {
        _hideOverlay();
      });
    }
    _emit();
  }

  void _endFollowUpWindow() {
    _cancelTimer(_followUpTimer);
    _followUpTimer = null;
    _followUpActive = false;
    if (_disposed) return;
    if (phase == VoicePhase.listening) {
      phase = !_standbyBlockedByError &&
              _wakeEnabledForContext() &&
              CarVoiceBridge.micEnabled.value
          ? VoicePhase.standby
          : VoicePhase.idle;
      _releaseDuck();
      unawaited(_invoke(
          phase == VoicePhase.standby ? 'startStandby' : 'stopListening'));
    }
    _hideOverlay();
    _emit();
  }

  void _endSessionToIdle({required bool stopNative, String? reply}) {
    _sessionGen++;
    _cancelAllSessionTimers();
    _followUpActive = false;
    _executing = false;
    _releaseDuck();
    phase = VoicePhase.idle;
    if (stopNative) {
      unawaited(_invoke('stopSpeaking'));
      unawaited(_invoke('stopListening'));
    }
    _hideOverlay();
    if (reply != null && reply.isNotEmpty) {
      _showNotice(title: reply);
      _cancelTimer(_autoCloseTimer);
      _autoCloseTimer = Timer(const Duration(seconds: 3), () {
        _hideNotice();
        _emit();
      });
    }
    _emit();
  }

  Future<void> _restoreStandbyAfterExit() async {
    _releaseDuck();
    _hideOverlay();
    if (_standbyBlockedByError) {
      final blockedGen = _sessionGen;
      await _invoke('stopListening');
      if (_disposed || blockedGen != _sessionGen) return;
      phase = VoicePhase.idle;
      _emit();
      return;
    }
    final gen = _sessionGen;
    if (_wakeEnabledForContext() && CarVoiceBridge.micEnabled.value) {
      final ok = await _invoke<bool>('startStandby');
      if (_disposed || _standbyBlockedByError || gen != _sessionGen) return;
      phase = ok == true ? VoicePhase.standby : VoicePhase.idle;
    } else {
      await _invoke('stopListening');
      if (_disposed || _standbyBlockedByError || gen != _sessionGen) return;
      phase = VoicePhase.idle;
    }
    _emit();
  }

  void _ensureDucked() {
    final p = _player;
    if (p == null || _disposed) return;
    _ducked = true;
    unawaited(p.duckVolume(0.1).catchError((_) {}));
  }

  void _releaseDuck() {
    if (!_ducked) return;
    _ducked = false;
    final p = _player;
    if (p == null) return;
    unawaited(p.restoreDuckVolume().catchError((_) {}));
  }

  void _cancelTimer(Timer? t) {
    t?.cancel();
  }

  void _cancelAllSessionTimers() {
    _cancelTimer(_autoCloseTimer);
    _autoCloseTimer = null;
    _cancelTimer(_followUpTimer);
    _followUpTimer = null;
    _cancelTimer(_maxListenTimer);
    _maxListenTimer = null;
    _cancelTimer(_partialSilenceTimer);
    _partialSilenceTimer = null;
    _cancelTimer(_ttsFallbackTimer);
    _ttsFallbackTimer = null;
  }

  // ---- Overlay plumbing ----

  void _showOverlay() {
    if (_disposed) return;
    final existing = _overlayEntry;
    if (existing != null) {
      if (existing.mounted) existing.markNeedsBuild();
      return;
    }
    final overlay = rootNavigatorKey.currentState?.overlay;
    if (overlay == null) return;
    final entry = OverlayEntry(builder: _buildOverlay);
    _overlayEntry = entry;
    overlay.insert(entry);
  }

  void _hideOverlay() {
    final entry = _overlayEntry;
    _overlayEntry = null;
    if (entry != null) {
      try {
        if (entry.mounted) entry.remove();
      } catch (_) {}
    }
    _emit();
  }

  /// User tapped card/outside/close button: close immediately, restore volume
  /// and return microphone to standby (or off when wake is disabled).
  void closeOverlayFromUser() {
    if (_disposed) return;
    _phaseSet(VoicePhase.idle);
    unawaited(_invoke('stopSpeaking'));
    unawaited(_invoke('stopListening'));
    _endSessionToIdle(stopNative: false);
    if (_standbyBlockedByError) return;
    unawaited(_restoreStandbyAfterExit());
  }

  /// Closes the bottom notice. A running model download keeps going in the
  /// background; dropping the resume flag prevents it from opening the mic
  /// unexpectedly once installed.
  void closeNoticeFromUser() {
    if (_disposed) return;
    if (offlineModelDownloading) _resumeVoiceAfterModelDownload = false;
    _hideNotice();
    _emit();
  }

  Widget _buildOverlay(BuildContext context) {
    final player = _player;
    return VoiceOverlayCard(
      statusLabel: statusLabel,
      busy: phase == VoicePhase.executing || phase == VoicePhase.speaking,
      listening: phase == VoicePhase.listening,
      heardText: heardText,
      replyText: replyText,
      primaryPlayLabel:
          (player != null && player.audioRunning) ? '暂停播放' : '继续播放',
      onClose: closeOverlayFromUser,
      onQuickLiked: () =>
          unawaited(_runQuickCommand(VoiceCommandType.playLiked)),
      onQuickNext: () => unawaited(_runQuickCommand(VoiceCommandType.next)),
      onQuickPlayPause: () => unawaited(_runQuickCommand(
          (player != null && player.audioRunning)
              ? VoiceCommandType.pause
              : VoiceCommandType.resume)),
      onQuickRoam: () => unawaited(_runQuickRoam()),
    );
  }

  Widget _buildNotice(BuildContext context) {
    return VoiceNoticeBanner(
      title: _noticeTitle,
      message: _noticeMessage,
      showProgress: _noticeProgress,
      progress: _noticeValue,
      actionLabel: _noticeActionLabel,
      onAction: _noticeAction != null ? _handleNoticeAction : null,
      onClose: closeNoticeFromUser,
    );
  }

  void _showDownloadNotice() {
    final pct = (offlineModelProgress.clamp(0.0, 1.0) * 100).round();
    final extracting = offlineModelStage == 'extract';
    _showNotice(
      title: extracting ? '正在解压本地语音模型' : '正在下载本地语音模型 $pct%',
      message: extracting ? '首次安装需要校验模型文件' : '首次使用约 21 MB，完成后自动继续',
      showProgress: true,
      progress: offlineModelProgress,
    );
  }

  void _showNotice({
    required String title,
    String message = '',
    bool showProgress = false,
    double? progress,
    String? actionLabel,
    String? action,
  }) {
    _noticeTitle = title;
    _noticeMessage = message;
    _noticeProgress = showProgress;
    _noticeValue = progress;
    _noticeActionLabel = actionLabel;
    _noticeAction = action;
    final existing = _noticeEntry;
    if (existing == null) {
      final overlay = rootNavigatorKey.currentState?.overlay;
      if (overlay == null) return;
      final entry = OverlayEntry(builder: _buildNotice);
      _noticeEntry = entry;
      overlay.insert(entry);
    } else if (existing.mounted) {
      existing.markNeedsBuild();
    }
  }

  void _hideNotice() {
    final entry = _noticeEntry;
    _noticeEntry = null;
    _noticeTitle = '';
    _noticeMessage = '';
    _noticeProgress = false;
    _noticeValue = null;
    _noticeActionLabel = null;
    _noticeAction = null;
    if (entry != null) {
      try {
        if (entry.mounted) entry.remove();
      } catch (_) {}
    }
  }

  void _handleNoticeAction() {
    final action = _noticeAction;
    if (action == 'retry-download' || action == 'download') {
      unawaited(downloadOfflineModel(
          resumeVoiceAfter: _resumeVoiceAfterModelDownload,
          forVoicePrompt: true));
    } else if (action == 'open-settings') {
      unawaited(openSpeechSettings());
    }
  }

  Future<void> _runQuickCommand(VoiceCommandType type) async {
    if (_disposed || _executing) return;
    final label = switch (type) {
      VoiceCommandType.playLiked => '一键：播放我喜欢',
      VoiceCommandType.next => '一键：下一首',
      VoiceCommandType.pause => '一键：暂停播放',
      VoiceCommandType.resume => '一键：继续播放',
      _ => '一键指令',
    };
    _cancelAllSessionTimers();
    _followUpActive = false;
    heardText = label;
    replyText = '';
    _phaseSet(VoicePhase.executing);
    _showOverlay();
    _emit();

    // Execute via a synthetic command mapped back through parser-equivalent
    // type so execution stays single-sourced in _executeText.
    final syntheticText = switch (type) {
      VoiceCommandType.playLiked => '播放我喜欢',
      VoiceCommandType.next => '下一首',
      VoiceCommandType.pause => '暂停播放',
      VoiceCommandType.resume => '继续播放',
      _ => '',
    };
    if (syntheticText.isNotEmpty) {
      await _executeText(syntheticText, allowBareQuery: false);
    }
  }

  Future<void> _runQuickRoam() async {
    if (_disposed || _executing) return;
    final gen = ++_sessionGen;
    _executing = true;
    _cancelAllSessionTimers();
    _followUpActive = false;
    heardText = '一键：随机漫游';
    replyText = '';
    _phaseSet(VoicePhase.executing);
    _ensureDucked();
    _showOverlay();
    _emit();
    var reply = '漫游暂时没有推荐歌曲';
    try {
      final store = _library;
      if (store != null) {
        final songs = await store.engine.roam(mode: 'mixed', limit: 40);
        if (!_isGenCurrent(gen)) return;
        if (songs.isNotEmpty && _player != null) {
          await _player!.playQueue(songs, 0);
          if (!_isGenCurrent(gen)) return;
          reply = '为你播放漫游推荐';
        }
      }
    } catch (_) {
      if (!_isGenCurrent(gen)) return;
      reply = '漫游加载失败，请检查网络';
    } finally {
      if (gen == _sessionGen) _executing = false;
    }
    if (!_isGenCurrent(gen)) return;
    await _presentReply(reply, speak: true, gen: gen);
  }

  // ---- Mic toggle from car icon / notification ----

  Future<void> setMicEnabled(bool enabled) async {
    if (_disposed) return;
    CarVoiceBridge.micEnabled.value = enabled;
    await _invoke('setMicEnabled', {'enabled': enabled});
    if (_disposed) return;
    if (!enabled) {
      _endSessionToIdle(stopNative: false);
    } else {
      if (_standbyBlockedByError) await _tryClearStandbyBlock();
      if (_disposed) return;
      await syncFromSettings(force: true);
    }
    _emit();
  }

  void _toastOrReply(String msg) {
    if (_disposed) return;
    _showNotice(title: msg);
    _cancelTimer(_autoCloseTimer);
    _autoCloseTimer = Timer(const Duration(seconds: 3), () {
      _hideNotice();
      _emit();
    });
    _emit();
  }

  void _emit() {
    if (_disposed) return;
    if (_overlayEntry?.mounted ?? false) _overlayEntry!.markNeedsBuild();
    if (_noticeEntry?.mounted ?? false) _noticeEntry!.markNeedsBuild();
    notifyListeners();
  }

  /// Stops timers/overlays/listeners cleanly so a singleton can be reused by
  /// another test without stream/handler cross-talk. Keeps ChangeNotifier alive.
  void resetForTest() {
    _sessionGen++;
    _standbyBlockedByError = false;
    _modelLatchActive = false;
    _resumeVoiceAfterModelDownload = false;
    _downloadFromVoicePrompt = false;
    _resumeRecheckInFlight = false;
    offlineModelSupported = false;
    offlineModelReady = false;
    offlineModelDownloading = false;
    offlineModelProgress = 0.0;
    offlineModelStage = 'download';
    offlineModelError = '';
    _lastWakeKey = null;
    _cancelAllSessionTimers();
    _hideOverlay();
    _hideNotice();
    _ducked = false;
    _followUpActive = false;
    _executing = false;
    _lastSettingsSig = '';
    phase = VoicePhase.idle;
    heardText = '';
    replyText = '';
    _carScreenOpen = false;
    CarBluetoothService.instance.isCarScreenOpen = false;
  }

  Future<void> disposeForTest() async {
    if (_disposed) return;
    final settings = _settings;
    if (settings != null) {
      settings.removeListener(_onSettingsChanged);
    }
    CarVoiceBridge.micEnabled.removeListener(_onBridgeMicChanged);
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
    resetForTest();
    _disposed = true;
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {}
    if (identical(CarVoiceBridge.onVoiceTap, triggerManualVoice)) {
      CarVoiceBridge.onVoiceTap = null;
    }
    CarVoiceBridge.onSetMicEnabled = null;
    CarVoiceBridge.onCarScreenChanged = null;
    CarVoiceBridge.onVoiceUnavailable = null;
    CarVoiceBridge.onExitCarScreen = null;
    super.dispose();
  }

  /// App shutdown hook for main.dart (does not mark service disposed for future
  /// hot-restart re-attach, but stops timers and overlay).
  void stopForAppShutdown() {
    final settings = _settings;
    if (settings != null) settings.removeListener(_onSettingsChanged);
    CarVoiceBridge.micEnabled.removeListener(_onBridgeMicChanged);
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
    _sessionGen++;
    _executing = false;
    _cancelAllSessionTimers();
    _hideOverlay();
    _hideNotice();
    _releaseDuck();
  }

  @override
  void dispose() {
    stopForAppShutdown();
    _disposed = true;
    super.dispose();
  }
}
