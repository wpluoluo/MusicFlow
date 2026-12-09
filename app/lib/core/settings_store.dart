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

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    cacheOnPlay = p.getBool('cacheOnPlay') ?? true;
    autoNext = p.getBool('autoNext') ?? true;
    showLyricsOnPlay = p.getBool('showLyricsOnPlay') ?? false;
    searchAllSources = p.getBool('searchAllSources') ?? true;
    downloadLyric = p.getBool('downloadLyric') ?? true;
    searchTimeout = Duration(seconds: p.getInt('searchTimeoutSec') ?? 4);
    speed = p.getDouble('speed') ?? 1.0;
    notifyListeners();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('cacheOnPlay', cacheOnPlay);
    await p.setBool('autoNext', autoNext);
    await p.setBool('showLyricsOnPlay', showLyricsOnPlay);
    await p.setBool('searchAllSources', searchAllSources);
    await p.setBool('downloadLyric', downloadLyric);
    await p.setInt('searchTimeoutSec', searchTimeout.inSeconds);
    await p.setDouble('speed', speed);
  }

  void setCacheOnPlay(bool v) { cacheOnPlay = v; _save(); notifyListeners(); }
  void setAutoNext(bool v) { autoNext = v; _save(); notifyListeners(); }
  void setShowLyricsOnPlay(bool v) { showLyricsOnPlay = v; _save(); notifyListeners(); }
  void setSearchAllSources(bool v) { searchAllSources = v; _save(); notifyListeners(); }
  void setDownloadLyric(bool v) { downloadLyric = v; _save(); notifyListeners(); }
  void setSearchTimeout(Duration d) { searchTimeout = d; _save(); notifyListeners(); }
  void setSpeed(double v) { speed = v; _save(); notifyListeners(); }
}
