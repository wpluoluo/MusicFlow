import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'player_controller.dart';
import 'models.dart';

/// Publishes what is playing to the operating system.
///
/// This is the only channel through which a car head unit learns the track
/// title, artist, album and artwork: Android exposes it over AVRCP from the
/// MediaSession that audio_service owns. Without a handler the car shows
/// something like "Bluetooth audio" and nothing else, which is exactly what
/// happened while the service was declared but never started.
class MusicFlowAudioHandler extends BaseAudioHandler with SeekHandler {
  MusicFlowAudioHandler(this.controller) {
    controller.addListener(_sync);
    _sync();
  }

  final PlayerController controller;

  /// Last song pushed, so a position-only change does not rebuild the item.
  String? _lastKey;
  bool? _lastPlaying;

  void _sync() {
    final song = controller.currentSong;
    if (song == null) {
      playbackState.add(playbackState.value.copyWith(
        processingState: AudioProcessingState.idle,
        playing: false,
      ));
      return;
    }

    if (song.key != _lastKey) {
      _lastKey = song.key;
      mediaItem.add(_toMediaItem(song));
    }

    final playing = controller.audioRunning;
    if (playing != _lastPlaying) {
      _lastPlaying = playing;
    }
    final total = controller.player.duration ?? Duration.zero;
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {MediaAction.seek},
      processingState: AudioProcessingState.ready,
      playing: playing,
      updatePosition: controller.player.position,
      bufferedPosition: total,
      speed: controller.player.speed,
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
  @override
  Future<void> play() => controller.toggle();

  @override
  Future<void> pause() => controller.toggle();

  @override
  Future<void> skipToNext() => controller.next();

  @override
  Future<void> skipToPrevious() => controller.previous();

  @override
  Future<void> seek(Duration position) => controller.seek(position);

  @override
  Future<void> stop() async {
    await controller.player.pause();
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
        // Keep the notification visible while paused: a car head unit uses it
        // to keep the media source alive between tracks.
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: true,
      ),
    );
  } catch (e) {
    debugPrint('[audio] session unavailable: $e');
    return null;
  }
}