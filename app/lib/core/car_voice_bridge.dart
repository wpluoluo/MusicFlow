import 'package:flutter/foundation.dart';

/// Bridge between the car UI and the on-device voice assistant.
///
/// The car screen is built and tested independently of the microphone service:
/// buttons call these static hooks, and the voice assistant registers real
/// implementations when it starts. Nothing here starts timers or recognizers.
class CarVoiceBridge {
  CarVoiceBridge._();

  /// Called when the big "语音点歌" button is tapped.
  static Future<void> Function()? onVoiceTap;

  /// Called to start/stop microphone standby (true = enable, false = mute).
  static Future<void> Function(bool enabled)? onSetMicEnabled;

  /// Current standby/listening microphone switch state, mirrored to the UI.
  static final ValueNotifier<bool> micEnabled = ValueNotifier<bool>(true);

  /// Whether the voice overlay is currently active on screen.
  static final ValueNotifier<bool> overlayVisible = ValueNotifier<bool>(false);

  /// Notifies the voice service that car mode opened or closed.
  static void Function(bool open)? onCarScreenChanged;

  /// Leaves car mode without stopping music (registered by CarModeScreen).
  static void Function()? onExitCarScreen;

  static Future<void> triggerVoice() async {
    final cb = onVoiceTap;
    if (cb != null) {
      await cb();
    } else {
      onVoiceUnavailable?.call();
    }
  }

  /// Optional toast hook supplied by the app so pressing the voice button before
  /// the assistant is ready gives feedback instead of failing silently.
  static void Function(String message)? onToast;

  static void Function()? onVoiceUnavailable;

  static Future<void> setMicEnabled(bool enabled) async {
    micEnabled.value = enabled;
    final cb = onSetMicEnabled;
    if (cb != null) await cb(enabled);
  }

  static Future<void> toggleMic() => setMicEnabled(!micEnabled.value);

  @visibleForTesting
  static void resetForTest() {
    onVoiceTap = null;
    onSetMicEnabled = null;
    onCarScreenChanged = null;
    onExitCarScreen = null;
    onToast = null;
    onVoiceUnavailable = null;
    micEnabled.value = true;
    overlayVisible.value = false;
  }
}
