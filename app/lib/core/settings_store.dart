import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User preferences, persisted with shared_preferences.
class SettingsStore extends ChangeNotifier {
  SettingsStore() {
    _load();
  }

  bool cacheOnPlay = true;
  bool autoNext = true;
  bool showLyricsOnPlay = false;
  bool searchAllSources = true;
  bool downloadLyric = true;
  Duration searchTimeout = const Duration(seconds: 4);
  double speed = 1.0;

  /// Per-track lyric timing offset in milliseconds, keyed by [Song.groupKey].
  /// Positive means lyrics are delayed (shown later), negative means earlier.
  Map<String, int> lyricOffsetsMs = {};

  /// Car / driving automation preferences.
  bool carAutoPlayOnConnect = false;
  String carAutoPlaySource = 'resume'; // resume | liked
  bool carAutoExitOnDisconnect = false;
  Map<String, String> rememberedCars = {};
  List<String> ignoredBluetoothDevices = [];

  /// Voice assistant preferences. Never uses cloud LLM or online ASR upload.
  bool voiceWakeCarScreen = false;
  bool voiceWakeBackground = false;
  String voiceWakeWord = '小乐小乐';
  bool voiceTtsEnabled = true;
  bool voiceContinuousChat = true;
  bool voiceSteeringKey = false;

  int lyricOffsetOf(String groupKey) => lyricOffsetsMs[groupKey] ?? 0;

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      cacheOnPlay = p.getBool('cacheOnPlay') ?? true;
      autoNext = p.getBool('autoNext') ?? true;
      showLyricsOnPlay = p.getBool('showLyricsOnPlay') ?? false;
      searchAllSources = p.getBool('searchAllSources') ?? true;
      downloadLyric = p.getBool('downloadLyric') ?? true;
      searchTimeout =
          Duration(seconds: (p.getInt('searchTimeoutSec') ?? 4).clamp(2, 10));
      speed = p.getDouble('speed') ?? 1.0;

      final rawOffsets = p.getString('lyricOffsetsMs');
      if (rawOffsets != null && rawOffsets.isNotEmpty) {
        final decoded = jsonDecode(rawOffsets);
        if (decoded is Map) {
          lyricOffsetsMs = {
            for (final e in decoded.entries)
              if (e.value is int) e.key.toString(): e.value as int,
          };
        }
      }

      carAutoPlayOnConnect = p.getBool('carAutoPlayOnConnect') ?? false;
      carAutoPlaySource = p.getString('carAutoPlaySource') ?? 'resume';
      carAutoExitOnDisconnect = p.getBool('carAutoExitOnDisconnect') ?? false;
      final rawCars = p.getString('rememberedCars');
      if (rawCars != null && rawCars.isNotEmpty) {
        final decoded = jsonDecode(rawCars);
        if (decoded is Map) {
          rememberedCars = {
            for (final e in decoded.entries)
              e.key.toString(): e.value.toString(),
          };
        }
      }
      ignoredBluetoothDevices =
          p.getStringList('ignoredBluetoothDevices') ?? <String>[];

      voiceWakeCarScreen = p.getBool('voiceWakeCarScreen') ?? false;
      voiceWakeBackground = p.getBool('voiceWakeBackground') ?? false;
      voiceWakeWord = p.getString('voiceWakeWord') ?? '小乐小乐';
      voiceTtsEnabled = p.getBool('voiceTtsEnabled') ?? true;
      voiceContinuousChat = p.getBool('voiceContinuousChat') ?? true;
      voiceSteeringKey = p.getBool('voiceSteeringKey') ?? false;
      notifyListeners();
    } catch (e) {
      debugPrint('[settings] load skipped: $e');
    }
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('cacheOnPlay', cacheOnPlay);
      await p.setBool('autoNext', autoNext);
      await p.setBool('showLyricsOnPlay', showLyricsOnPlay);
      await p.setBool('searchAllSources', searchAllSources);
      await p.setBool('downloadLyric', downloadLyric);
      await p.setInt('searchTimeoutSec', searchTimeout.inSeconds);
      await p.setDouble('speed', speed);
      await p.setString('lyricOffsetsMs', jsonEncode(lyricOffsetsMs));

      await p.setBool('carAutoPlayOnConnect', carAutoPlayOnConnect);
      await p.setString('carAutoPlaySource', carAutoPlaySource);
      await p.setBool('carAutoExitOnDisconnect', carAutoExitOnDisconnect);
      await p.setString('rememberedCars', jsonEncode(rememberedCars));
      await p.setStringList('ignoredBluetoothDevices', ignoredBluetoothDevices);

      await p.setBool('voiceWakeCarScreen', voiceWakeCarScreen);
      await p.setBool('voiceWakeBackground', voiceWakeBackground);
      await p.setString('voiceWakeWord', voiceWakeWord);
      await p.setBool('voiceTtsEnabled', voiceTtsEnabled);
      await p.setBool('voiceContinuousChat', voiceContinuousChat);
      await p.setBool('voiceSteeringKey', voiceSteeringKey);
    } catch (e) {
      debugPrint('[settings] save skipped: $e');
    }
  }

  void setCacheOnPlay(bool v) {
    cacheOnPlay = v;
    _save();
    notifyListeners();
  }

  void setAutoNext(bool v) {
    autoNext = v;
    _save();
    notifyListeners();
  }

  void setShowLyricsOnPlay(bool v) {
    showLyricsOnPlay = v;
    _save();
    notifyListeners();
  }

  void setSearchAllSources(bool v) {
    searchAllSources = v;
    _save();
    notifyListeners();
  }

  void setDownloadLyric(bool v) {
    downloadLyric = v;
    _save();
    notifyListeners();
  }

  void setSearchTimeout(Duration d) {
    searchTimeout = Duration(seconds: d.inSeconds.clamp(2, 10));
    _save();
    notifyListeners();
  }

  void setSpeed(double v) {
    speed = v;
    _save();
    notifyListeners();
  }

  void setLyricOffset(String groupKey, int ms) {
    final clamped = ms.clamp(-15000, 15000);
    if (clamped == 0) {
      lyricOffsetsMs.remove(groupKey);
    } else {
      lyricOffsetsMs[groupKey] = clamped;
    }
    _save();
    notifyListeners();
  }

  void setCarAutoPlayOnConnect(bool v) {
    carAutoPlayOnConnect = v;
    _save();
    notifyListeners();
  }

  void setCarAutoPlaySource(String v) {
    carAutoPlaySource = v == 'liked' ? 'liked' : 'resume';
    _save();
    notifyListeners();
  }

  void setCarAutoExitOnDisconnect(bool v) {
    carAutoExitOnDisconnect = v;
    _save();
    notifyListeners();
  }

  void rememberCar(String id, String name) {
    if (id.trim().isEmpty) return;
    rememberedCars[id] = name.trim().isEmpty ? '我的车机' : name.trim();
    ignoredBluetoothDevices.remove(id);
    _save();
    notifyListeners();
  }

  void forgetCar(String id) {
    rememberedCars.remove(id);
    _save();
    notifyListeners();
  }

  void ignoreBluetoothDevice(String id) {
    if (id.trim().isEmpty) return;
    rememberedCars.remove(id);
    if (!ignoredBluetoothDevices.contains(id)) {
      ignoredBluetoothDevices = [...ignoredBluetoothDevices, id];
    }
    _save();
    notifyListeners();
  }

  void setVoiceWakeCarScreen(bool v) {
    voiceWakeCarScreen = v;
    _save();
    notifyListeners();
  }

  void setVoiceWakeBackground(bool v) {
    voiceWakeBackground = v;
    _save();
    notifyListeners();
  }

  void setVoiceWakeWord(String v) {
    final clean = v.trim();
    voiceWakeWord = clean.isEmpty ? '小乐小乐' : clean;
    _save();
    notifyListeners();
  }

  void setVoiceTtsEnabled(bool v) {
    voiceTtsEnabled = v;
    _save();
    notifyListeners();
  }

  void setVoiceContinuousChat(bool v) {
    voiceContinuousChat = v;
    _save();
    notifyListeners();
  }

  void setVoiceSteeringKey(bool v) {
    voiceSteeringKey = v;
    _save();
    notifyListeners();
  }
}
