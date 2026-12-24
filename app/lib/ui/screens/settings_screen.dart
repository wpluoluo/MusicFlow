import 'dart:convert';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/backup_store.dart';
import '../../core/engine_client.dart';
import '../../core/player_controller.dart';
import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/settings_store.dart';
import '../../core/theme_store.dart';
import '../../core/update_service.dart';
import '../responsive.dart';
import '../widgets/update_banner.dart';
import '../widgets/fnos_sync_section.dart';
import 'equalizer_screen.dart';
import 'theme_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.embedded = false});
  final bool embedded;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic> _engineInfo = {};

  @override
  void initState() {
    super.initState();
    _loadEngineInfo();
  }

  Future<void> _loadEngineInfo() async {
    try {
      final info = await context.read<EngineClient>().engineSettings();
      if (mounted) setState(() => _engineInfo = info);
    } catch (_) {}
  }

  bool _busy = false;

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  /// Builds the full backup: engine library plus the app's own preferences.
  ///
  /// Preferences live in SharedPreferences on the device, not in the engine, so
  /// a library-only export would lose the theme and playback settings.
  Map<String, dynamic> _preferences(SettingsStore settings, ThemeStore theme) => {
        'theme': theme.palette.name,
        'dynamicAccent': theme.dynamicAccent,
        'autoNext': settings.autoNext,
        'cacheOnPlay': settings.cacheOnPlay,
        'showLyricsOnPlay': settings.showLyricsOnPlay,
        'searchAllSources': settings.searchAllSources,
        'downloadLyric': settings.downloadLyric,
        'speed': settings.speed,
        'searchTimeout': settings.searchTimeout.inSeconds,
      };

  Future<void> _exportBackup() async {
    setState(() => _busy = true);
    try {
      final engine = context.read<EngineClient>();
      final settings = context.read<SettingsStore>();
      final theme = context.read<ThemeStore>();
      final libraryJson = await engine.exportLibrary();
      final bundle = jsonEncode({
        'version': 2,
        'app': 'MusicFlow',
        'exportedAt': DateTime.now().millisecondsSinceEpoch,
        'library': jsonDecode(libraryJson),
        'preferences': _preferences(settings, theme),
      });
      // Android writes to the public Downloads folder so the file survives an
      // uninstall and is reachable from a file manager; desktop keeps the
      // engine's folder beside the app's data.
      final path = await BackupStore()
              .save(backupFileName(DateTime.now()), bundle) ??
          await engine.saveBackup(bundle);
      _toast(path == null ? '导出失败' : '已导出到\n$path');
    } catch (e) {
      _toast('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importBackup() async {
    setState(() => _busy = true);
    final store = BackupStore();
    List<Map<String, dynamic>> backups = const [];
    try {
      final engine = context.read<EngineClient>();
      final private = await engine.listBackups();
      final public = await store.list();
      backups = [
        ...public,
        ...private.map((b) => {...b, 'source': 'app'}),
      ]..sort((a, b) =>
          ((b['at'] as num?) ?? 0).compareTo((a['at'] as num?) ?? 0));
    } catch (e) {
      _toast('读取备份列表失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (backups.isEmpty && !store.supported) {
      _toast('还没有备份文件，请先在另一台设备导出并放到备份目录');
      return;
    }
    final picked = await showDialog<Object>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择要导入的备份', style: TextStyle(fontSize: 15)),
        children: [
          // Any backup the user copied from a computer or NAS, wherever it is.
          if (store.supported)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop('pick'),
              child: const Row(children: [
                Icon(Icons.folder_open_rounded, size: 18),
                SizedBox(width: 8),
                Expanded(
                    child: Text('从文件选择…', style: TextStyle(fontSize: 13))),
              ]),
            ),
          for (final b in backups)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(b),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text((b['name'] ?? '').toString(),
                      style: const TextStyle(fontSize: 13)),
                  Text(
                      '${((b['bytes'] as num?) ?? 0) ~/ 1024} KB'
                      '${b['source'] == 'public' ? ' · 下载目录' : ''}',
                      style: const TextStyle(fontSize: 11)),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final engine = context.read<EngineClient>();
      String? raw;
      if (picked == 'pick') {
        raw = await store.pick();
        if (raw == null) return;
      } else if (picked is Map) {
        final b = Map<String, dynamic>.from(picked);
        raw = b['source'] == 'public'
            ? await store.read((b['uri'] ?? '').toString())
            : await engine.readBackup((b['path'] ?? '').toString());
      }
      if (raw == null) {
        _toast('读取备份失败');
        return;
      }
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      // v2 bundles wrap the library; bare Library files are still accepted.
      final libraryPart =
          decoded.containsKey('library') ? decoded['library'] : decoded;
      final summary =
          await engine.importLibrary(jsonEncode(libraryPart));

      final prefs = decoded['preferences'];
      if (prefs is Map<String, dynamic> && mounted) {
        await _applyPreferences(prefs);
      }
      if (!mounted) return;
      await context.read<LibraryStore>().refresh();
      _toast('导入完成：$summary');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Applies imported preferences, ignoring anything missing.
  Future<void> _applyPreferences(Map<String, dynamic> prefs) async {
    final settings = context.read<SettingsStore>();
    final theme = context.read<ThemeStore>();
    if (prefs['theme'] is String) {
      theme.setPalette(prefs['theme'] as String);
    }
    if (prefs['dynamicAccent'] is bool) {
      theme.setDynamicAccent(prefs['dynamicAccent'] as bool);
    }
    if (prefs['autoNext'] is bool) settings.setAutoNext(prefs['autoNext'] as bool);
    if (prefs['cacheOnPlay'] is bool) {
      settings.setCacheOnPlay(prefs['cacheOnPlay'] as bool);
    }
    if (prefs['showLyricsOnPlay'] is bool) {
      settings.setShowLyricsOnPlay(prefs['showLyricsOnPlay'] as bool);
    }
    if (prefs['searchAllSources'] is bool) {
      settings.setSearchAllSources(prefs['searchAllSources'] as bool);
    }
    if (prefs['downloadLyric'] is bool) {
      settings.setDownloadLyric(prefs['downloadLyric'] as bool);
    }
    if (prefs['speed'] is num) settings.setSpeed((prefs['speed'] as num).toDouble());
    if (prefs['searchTimeout'] is num) {
      settings.setSearchTimeout(
          Duration(seconds: (prefs['searchTimeout'] as num).round()));
    }
  }

  String _updateSubtitle(UpdateService u) {
    switch (u.status) {
      case UpdateStatus.checking:
        return '正在检查更新…';
      case UpdateStatus.downloading:
        return '正在下载 v${u.info?.version ?? ''} ${(u.progress * 100).round()}%';
      case UpdateStatus.ready:
        return 'v${u.info?.version ?? ''} 已下载，点击立即更新';
      case UpdateStatus.upToDate:
        return '已是最新版本 v${u.currentVersion}';
      case UpdateStatus.failed:
        return '检查失败：${u.error ?? '网络不可用'}，点击重试';
      case UpdateStatus.idle:
        return '当前版本 v${u.currentVersion}';
    }
  }

  /// Clears every cache layer: the engine's lookup caches and the on-disk image
  /// cache Flutter keeps for network covers.
  Future<void> _clearCache() async {
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await context.read<EngineClient>().clearCache();
      // Network images are cached by package:cached_network_image, separately
      // from the engine, so both have to go.
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await DefaultCacheManager().emptyCache();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? '缓存已清理' : '清理失败，请重试'),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final player = context.watch<PlayerController>();
    final updates = maybeUpdateService(context);

    final body = ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _group('云同步'),
          const FnosSyncSection(),
          _group('外观'),
          ListTile(
            leading: const Icon(Icons.palette_outlined, size: 22),
            title: const Text('主题配色', style: TextStyle(fontSize: 14.5)),
            subtitle: Text(
              context.watch<ThemeStore>().palette.name,
              style: const TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () {
              if (isDesktopLayout(context)) {
                context.read<DesktopNav>().open(
                    const PaneEntry(kind: PaneKind.theme, title: '主题配色'));
                return;
              }
              Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ThemeScreen()));
            },
          ),
          _group('播放'),
          SwitchListTile(
            value: settings.cacheOnPlay,
            onChanged: settings.setCacheOnPlay,
            title: const Text('播放时缓存到本地', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('播放过的歌曲自动保存一份，断网也能听',
                style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.45))),
            secondary: const Icon(Icons.sd_storage_outlined, size: 22),
          ),
          SwitchListTile(
            value: settings.autoNext,
            onChanged: settings.setAutoNext,
            title: const Text('自动播放下一首', style: TextStyle(fontSize: 14.5)),
            secondary: const Icon(Icons.skip_next_outlined, size: 22),
          ),
          SwitchListTile(
            value: settings.showLyricsOnPlay,
            onChanged: settings.setShowLyricsOnPlay,
            title: const Text('播放页默认显示歌词', style: TextStyle(fontSize: 14.5)),
            secondary: const Icon(Icons.lyrics_outlined, size: 22),
          ),
          ListTile(
            leading: const Icon(Icons.speed_rounded, size: 22),
            title: const Text('播放速度', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('${settings.speed.toStringAsFixed(1)}x',
                style: const TextStyle(fontSize: 12)),
            trailing: SizedBox(
              width: 150,
              child: Slider(
                value: settings.speed,
                min: 0.5,
                max: 2.0,
                divisions: 6,
                onChanged: (v) {
                  settings.setSpeed(v);
                  player.setSpeed(v);
                },
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.equalizer_rounded, size: 22),
            title: const Text('均衡器', style: TextStyle(fontSize: 14.5)),
            subtitle: Text(
              player.equalizer != null ? 'Android 原生均衡器' : 'libmpv 音频滤镜',
              style: const TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () {
              if (isDesktopLayout(context)) {
                context.read<DesktopNav>().open(
                    const PaneEntry(kind: PaneKind.equalizer, title: '均衡器'));
                return;
              }
              Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const EqualizerScreen()));
            },
          ),
          _group('搜索'),
          SwitchListTile(
            value: settings.searchAllSources,
            onChanged: settings.setSearchAllSources,
            title: const Text('搜索全部音乐源', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('五个平台同时搜索，慢的源自动跳过',
                style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.45))),
            secondary: const Icon(Icons.travel_explore_rounded, size: 22),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined, size: 22),
            title: const Text('单源超时', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('${settings.searchTimeout.inSeconds} 秒',
                style: const TextStyle(fontSize: 12)),
            trailing: SizedBox(
              width: 150,
              child: Slider(
                value: settings.searchTimeout.inSeconds.toDouble(),
                min: 2,
                max: 10,
                divisions: 8,
                onChanged: (v) =>
                    settings.setSearchTimeout(Duration(seconds: v.round())),
              ),
            ),
          ),
          _group('下载'),
          ListTile(
            leading: const Icon(Icons.folder_outlined, size: 22),
            title: const Text('下载目录', style: TextStyle(fontSize: 14.5)),
            subtitle: Text((_engineInfo['downloadDir'] ?? '').toString(),
                style: const TextStyle(fontSize: 11.5)),
          ),
          SwitchListTile(
            value: settings.downloadLyric,
            onChanged: settings.setDownloadLyric,
            title: const Text('同时保存歌词', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('在同目录生成同名 .lrc 文件',
                style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.45))),
            secondary: const Icon(Icons.subtitles_outlined, size: 22),
          ),
          _group('数据备份与互通'),
          ListTile(
            leading: const Icon(Icons.save_alt_rounded, size: 22),
            title: const Text('导出备份', style: TextStyle(fontSize: 14.5)),
            subtitle: const Text('歌单、喜欢、收听记录与偏好设置，导出为一个文件',
                style: TextStyle(fontSize: 12)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: _busy ? null : _exportBackup,
          ),
          ListTile(
            leading: const Icon(Icons.restore_rounded, size: 22),
            title: const Text('导入备份', style: TextStyle(fontSize: 14.5)),
            subtitle: const Text('从备份文件恢复，与现有数据合并，不会覆盖',
                style: TextStyle(fontSize: 12)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: _busy ? null : _importBackup,
          ),
          _group('存储'),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined, size: 22),
            title: const Text('清理缓存', style: TextStyle(fontSize: 14.5)),
            subtitle: const Text('清除封面、歌词和图片缓存，不影响歌单与下载',
                style: TextStyle(fontSize: 12)),
            trailing: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: _busy ? null : _clearCache,
          ),
          _group('关于'),
          if (updates != null)
            ListTile(
              leading: const Icon(Icons.system_update_rounded, size: 22),
              title: const Text('检查更新', style: TextStyle(fontSize: 14.5)),
              subtitle: Text(_updateSubtitle(updates),
                  style: const TextStyle(fontSize: 12)),
              trailing: updates.status == UpdateStatus.ready
                  ? TextButton(
                      onPressed: () => installUpdate(context, updates),
                      child: const Text('立即更新', style: TextStyle(fontSize: 13)),
                    )
                  : updates.status == UpdateStatus.checking ||
                          updates.status == UpdateStatus.downloading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 20),
              onTap: updates.status == UpdateStatus.ready
                  ? () => installUpdate(context, updates)
                  : () => updates.check(manual: true),
            ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded, size: 22),
            title: const Text('MusicFlow', style: TextStyle(fontSize: 14.5)),
            subtitle: Text(
                '五源聚合播放器 · AGPL-3.0${updates == null ? '' : ' · v${updates.currentVersion}'}',
                style: const TextStyle(fontSize: 12)),
          ),
          // The licence and its disclaimer belong in the app, not only in the
          // repository: someone who installs a build never sees the repo.
          ListTile(
            dense: true,
            leading: const Icon(Icons.gavel_rounded, size: 20),
            title: const Text('许可与免责声明', style: TextStyle(fontSize: 14)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 18),
            onTap: () => _showNotice(context),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.code_rounded, size: 20),
            title: const Text('第三方开源许可', style: TextStyle(fontSize: 14)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 18),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'MusicFlow',
              applicationLegalese: '代码以 AGPL-3.0 授权。\n'
                  '所有音乐、歌词与封面均来自第三方平台，著作权归各自权利人所有。',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Text(
              '本应用不提供、不存储、不分发任何音乐内容。所有音频来自第三方平台，'
              '使用者需自行遵守所在地区的著作权法律与各平台服务条款。',
              style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: Colors.white.withValues(alpha: 0.32)),
            ),
          ),
        ],
      );

    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('设置')), body: body);
  }

  /// Key points of the licence, in the app itself.
  ///
  /// Short on purpose: the full text lives in LICENSE, but a user who installs
  /// the binary should still learn that commercial use is not permitted and that
  /// no content is provided by this app.
  void _showNotice(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('许可与免责声明', style: TextStyle(fontSize: 16)),
        content: const SingleChildScrollView(
          child: Text(
            '许可\n'
            '代码以 GNU AGPL-3.0 授权。分发本软件或将其作为网络服务提供给他人时，'
            '必须提供完整源代码，衍生作品同样以 AGPL-3.0 授权。\n\n'
            '仅供学习研究，24 小时内删除\n'
            '本应用仅供个人学习与技术研究使用。通过本应用获取的任何内容请在 24 小时内'
            '删除，不得传播或用于商业用途。\n\n'
            '不存储任何数据\n'
            '本应用不保存任何音乐、歌词或封面文件，本地只保存你自己的歌单与播放记录。\n\n'
            '不提供音乐内容\n'
            '本应用不包含、不存储、不分发任何音乐。它把搜索请求转发给公开的音乐平台接口，'
            '并在播放时向平台请求音频流。\n\n'
            '版权归属\n'
            '所有音频、歌词、专辑封面的著作权归各自权利人所有。本项目不对这些内容主张'
            '任何权利，也不授予任何使用权。\n\n'
            '与平台无关\n'
            '本项目与网易云音乐、QQ 音乐、酷狗、酷我、咪咕等任何平台均无关联，未获其'
            '授权或认可。\n\n'
            '使用者责任\n'
            '请确保使用行为符合所在地区著作权法律与平台服务条款。下载的内容请在'
            '24 小时内删除，不传播，不用于商业用途。因使用本应用产生的后果由使用者'
            '自行承担。',
            style: TextStyle(fontSize: 13, height: 1.6),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _group(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
      child: Text(title,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
              letterSpacing: 0.5)),
    );
  }
}

class DownloadJobsScreen extends StatefulWidget {
  const DownloadJobsScreen({super.key, this.embedded = false});
  final bool embedded;
  @override
  State<DownloadJobsScreen> createState() => _DownloadJobsScreenState();
}

class _DownloadJobsScreenState extends State<DownloadJobsScreen> {
  @override
  Widget build(BuildContext context) {
    final body = FutureBuilder(
        future: context.read<EngineClient>().downloadJobs(),
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final jobs = snap.data!;
          if (jobs.isEmpty) {
            return const Center(child: Text('暂无下载任务', style: TextStyle(color: Colors.white38)));
          }
          return ListView.builder(
            itemCount: jobs.length,
            itemBuilder: (context, i) {
              final j = jobs[i];
              return ListTile(
                leading: Icon(
                  j.state == 'done'
                      ? Icons.check_circle_rounded
                      : j.state == 'error'
                          ? Icons.error_rounded
                          : Icons.downloading_rounded,
                  color: j.state == 'done'
                      ? const Color(0xFF10B981)
                      : j.state == 'error'
                          ? const Color(0xFFE5484D)
                          : null,
                ),
                title: Text(j.song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  j.state == 'error' ? j.error : '${j.song.artist} · ${j.state}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5),
                ),
              );
            },
          );
        },
      );

    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('下载任务')), body: body);
  }
}
