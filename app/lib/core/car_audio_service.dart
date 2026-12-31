import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'player_controller.dart';
import 'playback_phase.dart';
import 'models.dart';

/// Publishes what is playing to the operating system.
///
/// This is the only channel through which a car head unit learns the track
/// title, artist, album and artwork: Android exposes it over AVRCP from the
/// MediaSession that audio_service owns. Without a handler the car shows
/// something like "Bluetooth audio" and nothing else, which is exactly what
/// happened while the service was declared but never started.
///
/// The session is only kept alive while audio is running. When paused the
/// handler publishes `idle`, which makes audio_service deactivate the
/// MediaSession and drop the notification, so car/Bluetooth media keys belong
/// to whatever the user is actually listening to instead of waking MusicFlow.
class MusicFlowAudioHandler extends BaseAudioHandler with SeekHandler {
  MusicFlowAudioHandler(this.controller) {
    controller.addListener(_sync);
    _sync();
  }

  final PlayerController controller;

  /// Last song pushed, so a position-only change does not rebuild the item.
  String? _lastKey;

  void _sync() {
    final song = controller.currentSong;
    if (song == null) {
      _lastKey = null;
      if (mediaItem.value != null) mediaItem.add(null);
      _push(processingState: AudioProcessingState.idle, playing: false);
      return;
    }

    if (song.key != _lastKey) {
      _lastKey = song.key;
      mediaItem.add(_toMediaItem(song));
    }

    final playing = controller.audioRunning;
    // While a new track is resolving the previous one may still be audible;
    // keeping the session in "ready" for that short window avoids tearing the
    // media session down and back up between consecutive tracks.
    final loading = controller.phase == PlaybackPhase.loading;

    if (!playing && !loading) {
      _push(processingState: AudioProcessingState.idle, playing: false);
      return;
    }

    _push(
      processingState: AudioProcessingState.ready,
      playing: playing,
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {MediaAction.seek},
    );
  }

  void _push({
    required AudioProcessingState processingState,
    required bool playing,
    List<MediaControl>? controls,
    Set<MediaAction>? systemActions,
  }) {
    final total = controller.player.duration ?? Duration.zero;
    playbackState.add(playbackState.value.copyWith(
      controls: controls ?? const [],
      systemActions: systemActions ?? const {},
      processingState: processingState,
      playing: playing,
      updatePosition: controller.player.position,
      bufferedPosition: total,
      speed: playing ? controller.player.speed : 0,
    ));
  }

  MediaItem _toMediaItem(Song song) => MediaItem(
        id: song.key,
        title: song.name,
        artist: song.artist,
        album: song.album,
        duration: song.duration > 0
            ? Duration(seconds: song.duration)
            : null,
        artUri: song.cover.isNotEmpty ? Uri.tryParse(song.cover) : null,
      );

  // Transport commands arrive from the car, headphones and lock screen.
  // They are idempotent on purpose: "play" never pauses and "pause" never
  // starts playback, whatever state the sender thinks we are in.
  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> skipToNext() async {
    if (controller.currentSong == null) return;
    await controller.next();
  }

  @override
  Future<void> skipToPrevious() async {
    if (controller.currentSong == null) return;
    await controller.previous();
  }

  @override
  Future<void> seek(Duration position) async {
    if (controller.currentSong == null) return;
    await controller.seek(position);
  }

  @override
  Future<void> stop() async {
    await controller.pause();
    await super.stop();
  }

  /// Detaches from the controller. Not an override: BaseAudioHandler exposes no
  /// dispose to chain to, and the session lives as long as the process.
  void detach() {
    controller.removeListener(_sync);
  }
}

/// Starts the media session and returns its handler.
///
/// Returns null when the platform has no audio service (desktop), where this
/// machinery is unnecessary and just_audio plays through media_kit already.
Future<MusicFlowAudioHandler?> startAudioService(
    PlayerController controller) async {
  try {
    return await AudioService.init(
      builder: () => MusicFlowAudioHandler(controller),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.musicflow.musicflow_app.audio',
        androidNotificationChannelName: 'MusicFlow',
        // The session only exists while audio is running; pausing leaves the
        // foreground state so the notification goes away with it.
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: true,
      ),
    );
  } catch (e) {
    debugPrint('[audio] session unavailable: $e');
    return null;
  }
}
