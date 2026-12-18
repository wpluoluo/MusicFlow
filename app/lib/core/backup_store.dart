import 'dart:io';

import 'package:flutter/services.dart';

/// Backup files that outlive an uninstall.
///
/// The engine's own backup folder lives in app-private storage, which Android
/// deletes when the app is uninstalled. On Android exports therefore go to
/// the public Downloads/MusicFlow folder instead, and imports can pick any
/// backup file the user copied in from a computer or a NAS.
class BackupStore {
  BackupStore({MethodChannel? channel, bool? mobile})
      : _channel = channel ?? _native,
        _mobile = mobile ?? Platform.isAndroid;

  static const _native = MethodChannel('musicflow/native');

  final MethodChannel _channel;
  final bool _mobile;

  /// Whether public-folder backups are available on this platform.
  bool get supported => _mobile;

  /// Writes [json] as [name] into the public backup folder.
  ///
  /// Returns a user-recognisable path, or null when this platform has no
  /// public folder (or the write was refused); callers then fall back to the
  /// engine's private backup folder.
  Future<String?> save(String name, String json) async {
    if (!_mobile) return null;
    try {
      final path = await _channel.invokeMethod<String>(
          'saveBackupFile', {'name': name, 'content': json});
      return (path == null || path.isEmpty) ? null : path;
    } catch (_) {
      return null;
    }
  }

  /// Lists backups in the public folder. Each entry carries `name`, `bytes`,
  /// `at` and `uri`, plus `source: 'public'` for the import dialog.
  Future<List<Map<String, dynamic>>> list() async {
    if (!_mobile) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listBackupFiles');
      if (raw == null) return const [];
      final out = <Map<String, dynamic>>[];
      for (final e in raw) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        m['source'] = 'public';
        out.add(m);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Reads one public backup by the `uri` from [list].
  Future<String?> read(String uri) async {
    if (!_mobile) return null;
    try {
      return await _channel.invokeMethod<String>('readBackupFile', {'uri': uri});
    } catch (_) {
      return null;
    }
  }

  /// Opens the system file picker and returns the chosen backup's text.
  ///
  /// Null means the user cancelled or the file could not be read.
  Future<String?> pick() async {
    if (!_mobile) return null;
    try {
      return await _channel.invokeMethod<String>('pickBackupFile');
    } catch (_) {
      return null;
    }
  }
}

/// File name for an exported backup, matching the engine's naming so both
/// folders list and sort the same way.
String backupFileName(DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  final d = '${at.year}${two(at.month)}${two(at.day)}';
  final t = '${two(at.hour)}${two(at.minute)}${two(at.second)}';
  return 'musicflow-backup-$d-$t.json';
}
