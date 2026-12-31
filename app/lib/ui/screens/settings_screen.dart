import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../core/backup_store.dart';
import '../../core/desktop_nav.dart';
import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/player_controller.dart';
import '../../core/settings_store.dart';
import '../../core/theme_store.dart';
import '../../core/update_service.dart';
import '../../core/voice_assistant_service.dart';
import '../responsive.dart';
import '../widgets/section_card.dart';
import '../themes.dart';
import '../widgets/update_banner.dart';
import '../widgets/fnos_sync_section.dart';
import 'equalizer_screen.dart';
import 'theme_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.embedded = false, this.initialSection});
  final bool embedded;
  final String? initialSection;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _nativeChannel = MethodChannel('musicflow/native');
  static const _voiceChannel = MethodChannel('musicflow/voice');

  static const _sections = <({String id, String label, IconData icon})>[
    (id: 'cloudSync', label: '云同步', icon: Icons.cloud_sync_outlined),
    (id: 'voice', label: '语音与车载', icon: Icons.directions_car_outlined),
    (id: 'appearance', label: '外观主题', icon: Icons.palette_outlined),
    (id: 'playback', label: '播放与音质', icon: Icons.play_circle_outline_rounded),
    (id: 'search', label: '搜索与下载', icon: Icons.search_rounded),
    (id: 'backup', label: '数据备份', icon: Icons.backup_outlined),
    (id: 'storage', label: '存储与缓存', icon: Icons.cleaning_services_outlined),
    (id: 'about', label: '关于更新', icon: Icons.info_outline_rounded),
  ];

  static const _sectionIds = {
    'cloudSync',
    'voice',
    'appearance',
    'playback',
    'search',
    'backup',
    'storage',
    'about',
  };

  Map<String, dynamic> _engineInfo = {};
  bool _busy = false;
  String _activeId = 'cloudSync';
  String _cacheInfo = '';
  String _cacheFreedText = '';
  bool _clearingCache = false;

  final ScrollController _scrollCtrl = ScrollController();
  late final Map<String, GlobalKey> _groupKeys = {
    for (final s in _sections) s.id: GlobalKey(debugLabel: 'settings_${s.id}'),
  };

  String _normalizeSection(String? raw) {
    final v = (raw ?? '').trim();
    if (v.isEmpty) return 'cloudSync';
    if (_sectionIds.contains(v)) return v;
    return switch (v) {
      'theme' => 'appearance',
      'car' => 'voice',
      'audio' => 'playback',
      'download' => 'search',
      'cache' => 'storage',
      'update' => 'about',
      _ => 'cloudSync',
    };
  }

  @override
  void initState() {
    super.initState();
    _activeId = _normalizeSection(widget.initialSection);
    _loadEngineInfo();
    unawaited(_loadCacheUsage());
    VoiceAssistantService.instance.addListener(_onVoiceModelStateChanged);
    unawaited(VoiceAssistantService.instance.refreshOfflineModelStatus());
    if (widget.initialSection != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollTo(_activeId);
      });
    }
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSection != oldWidget.initialSection &&
        widget.initialSection != null) {
      _activeId = _normalizeSection(widget.initialSection);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollTo(_activeId);
      });
    }
  }

  void _onVoiceModelStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    VoiceAssistantService.instance.removeListener(_onVoiceModelStateChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollTo(String id) {
    final ctx = _groupKeys[id]?.currentContext;
    if (ctx == null || !ctx.mounted) return;
    setState(() => _activeId = id);
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      alignment: 0.0,
    );
  }

  Future<void> _loadEngineInfo() async {
    try {
      final info = await context.read<EngineClient>().engineSettings();
      if (mounted) setState(() => _engineInfo = info);
    } catch (_) {}
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  // ---- Backup ----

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
    if (_busy) return;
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
      final path = await BackupStore()
              .save(backupFileName(DateTime.now()), bundle) ??
          await engine.saveBackup(bundle);
      if (!mounted) return;
      if (path == null || path.isEmpty) {
        _toast('导出失败，请稍后重试');
      } else {
        await _showExportResult(path);
      }
    } catch (e) {
      _toast('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _canOpenFolderDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  Future<void> _openFolder(String path) async {
    if (path.trim().isEmpty) return;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', [path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [path]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [path]);
      }
    } catch (_) {
      _toast('无法打开文件夹，请手动前往该目录');
    }
  }

  Future<void> _openContainingFolder(String filePath) async {
    if (filePath.trim().isEmpty) return;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', ['/select,', filePath]);
        return;
      }
    } catch (_) {}
    final sep = filePath.contains('\\') ? '\\' : '/';
    final idx = filePath.lastIndexOf(sep);
    final dir = idx > 0 ? filePath.substring(0, idx) : filePath;
    await _openFolder(dir);
  }

  Future<void> _showExportResult(String path) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.check_circle_rounded, color: Color(0xFF22C55E), size: 22),
            SizedBox(width: 8),
            Text('备份已导出', style: TextStyle(fontSize: 16)),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('文件已保存到以下位置，可将其复制到其他设备恢复：',
                  style: TextStyle(fontSize: 12.5, height: 1.5)),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(path,
                    style: const TextStyle(fontSize: 12, height: 1.4)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: path));
              ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
                content: Text('路径已复制'),
                behavior: SnackBarBehavior.floating,
              ));
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('复制路径'),
          ),
          if (_canOpenFolderDesktop)
            FilledButton.tonalIcon(
              onPressed: () => _openContainingFolder(path),
              icon: const Icon(Icons.folder_open_rounded, size: 16),
              label: const Text('打开所在文件夹'),
            ),
        ],
      ),
    );
  }

  String _formatBackupTime(dynamic atRaw) {
    final at = (atRaw as num?)?.toInt() ?? 0;
    if (at <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(
        at < 100000000000 ? at * 1000 : at);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Future<void> _importBackup() async {
    if (_busy) return;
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 2),
                  Text(
                      [
                        if (_formatBackupTime(b['at']).isNotEmpty)
                          _formatBackupTime(b['at']),
                        b['source'] == 'public' ? '下载目录' : '应用备份目录',
                        '${((b['bytes'] as num?) ?? 0) ~/ 1024} KB',
                      ].join(' · '),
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
      final libraryPart =
          decoded.containsKey('library') ? decoded['library'] : decoded;
      final summary =
          await engine.importLibrary(jsonEncode(libraryPart));

      final prefs = decoded['preferences'];
      if (prefs is Map<String, dynamic> && mounted) {
        await _applyPreferences(prefs);
      }
      if (!mounted) return;
      try {
        await context.read<LibraryStore>().refresh();
      } catch (_) {}
      _toast('导入完成：$summary');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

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
    if (prefs['speed'] is num) {
      final v = (prefs['speed'] as num).toDouble();
      settings.setSpeed(v);
      try {
        context.read<PlayerController>().setSpeed(v);
      } catch (_) {}
    }
    if (prefs['searchTimeout'] is num) {
      settings.setSearchTimeout(
          Duration(seconds: (prefs['searchTimeout'] as num).round()));
    }
  }

  // ---- Cache ----

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<int> _diskImageCacheBytes() async {
    var total = 0;
    try {
      final temp = await getTemporaryDirectory();
      for (final name in const ['libCachedImageData', 'musicflow-cache']) {
        final dir = Directory('${temp.path}${Platform.pathSeparator}$name');
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            try {
              total += await entity.length();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return total;
  }

  Future<void> _clearDiskImageCacheDir() async {
    try {
      final temp = await getTemporaryDirectory();
      final dir = Directory('${temp.path}${Platform.pathSeparator}libCachedImageData');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<int> _engineCacheBytes() async {
    try {
      final st = await context
          .read<EngineClient>()
          .cacheStats()
          .timeout(const Duration(seconds: 3));
      return (st['bytes'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _loadCacheUsage() async {
    final results = await Future.wait([_engineCacheBytes(), _diskImageCacheBytes()]);
    if (!mounted) return;
    setState(() => _cacheInfo = '当前占用：约 ${formatBytes(results[0] + results[1])}');
  }

  Future<void> _clearCache() async {
    if (_clearingCache) return;
    final before = (await _engineCacheBytes()) + (await _diskImageCacheBytes());
    if (!mounted) return;
    setState(() {
      _clearingCache = true;
      _cacheFreedText = '';
    });
    var ok = false;
    try {
      ok = await context.read<EngineClient>().clearCache();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await _clearDiskImageCacheDir();
    } catch (_) {
      ok = false;
    }
    final after = (await _engineCacheBytes()) + (await _diskImageCacheBytes());
    if (!mounted) return;
    final freed = before > after ? before - after : 0;
    setState(() {
      _clearingCache = false;
      _cacheInfo = '当前占用：约 ${formatBytes(after)}';
      _cacheFreedText = ok ? '本次释放 ${formatBytes(freed)}' : '';
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? '缓存已清理，释放 ${formatBytes(freed)}' : '清理失败，请重试'),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  // ---- Voice & car native helpers ----

  Future<void> _syncVoiceNative(SettingsStore settings) async {
    try {
      await _voiceChannel.invokeMethod<void>('syncVoiceSettings', {
        'carScreen': settings.voiceWakeCarScreen,
        'background': settings.voiceWakeBackground,
        'wakeWord': settings.voiceWakeWord,
        'ttsEnabled': settings.voiceTtsEnabled,
        'continuousChat': settings.voiceContinuousChat,
        'steeringKey': settings.voiceSteeringKey,
      });
    } catch (_) {}
  }

  Future<void> _setVoiceSwitch(
      SettingsStore settings, String key, bool value) async {
    if ((key == 'background' || key == 'carScreen') && value) {
      try {
        final granted =
            await _nativeChannel.invokeMethod<bool>('requestRecordAudio');
        if (granted == false) {
          _toast('需要麦克风权限才能使用语音唤醒，请在系统设置中允许');
          return;
        }
      } catch (_) {}
    }
    switch (key) {
      case 'background':
        settings.setVoiceWakeBackground(value);
      case 'carScreen':
        settings.setVoiceWakeCarScreen(value);
      case 'tts':
        settings.setVoiceTtsEnabled(value);
      case 'continuous':
        settings.setVoiceContinuousChat(value);
      case 'steering':
        settings.setVoiceSteeringKey(value);
    }
    await _syncVoiceNative(settings);
  }

  Future<void> _addCurrentBluetoothCar(SettingsStore settings) async {
    List<dynamic>? devices;
    try {
      devices = await _nativeChannel
          .invokeMethod<List<dynamic>>('getConnectedBluetoothDevices');
    } catch (_) {
      devices = null;
    }
    final cars = <({String id, String name})>[];
    for (final d in devices ?? const []) {
      if (d is Map) {
        final id = (d['id'] ?? '').toString();
        final name = (d['name'] ?? '蓝牙音频设备').toString();
        if (id.isNotEmpty) cars.add((id: id, name: name));
      }
    }
    if (!mounted) return;
    if (cars.isEmpty) {
      _toast('未检测到已连接的蓝牙音频设备，请先在系统蓝牙里连接车机');
      return;
    }
    String? pickedId;
    String pickedName = '';
    if (cars.length == 1) {
      pickedId = cars.first.id;
      pickedName = cars.first.name;
    } else {
      pickedId = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择要设为我的车的设备',
              style: TextStyle(fontSize: 15)),
          children: [
            for (final c in cars)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(c.id),
                child: Text(c.name, style: const TextStyle(fontSize: 13.5)),
              ),
          ],
        ),
      );
      for (final c in cars) {
        if (c.id == pickedId) pickedName = c.name;
      }
    }
    if (pickedId != null && pickedId.isNotEmpty) {
      settings.rememberCar(pickedId, pickedName);
      _toast('已把「$pickedName」设为我的车');
    }
  }

  Future<void> _editWakeWord(SettingsStore settings) async {
    final ctrl = TextEditingController(text: settings.voiceWakeWord);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义唤醒词', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 12,
          decoration: const InputDecoration(
            labelText: '唤醒词（建议四字叠词，如 小乐小乐）',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text),
              child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (result != null && result.trim().isNotEmpty) {
      settings.setVoiceWakeWord(result);
      await _syncVoiceNative(settings);
    }
  }

  // ---- Update / misc ----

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

  String _speedText(double v) {
    var s = v.toStringAsFixed(2);
    while (s.contains('.') && s.endsWith('0') && !s.endsWith('.0')) {
      s = s.substring(0, s.length - 1);
    }
    return '${s}x';
  }

  void _openEqualizer() {
    if (isDesktopLayout(context)) {
      try {
        context.read<DesktopNav>().open(
            const PaneEntry(kind: PaneKind.equalizer, title: '均衡器'));
        return;
      } catch (_) {}
    }
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const EqualizerScreen()));
  }

  void _openTheme() {
    if (isDesktopLayout(context)) {
      try {
        context.read<DesktopNav>().open(
            const PaneEntry(kind: PaneKind.theme, title: '主题配色'));
        return;
      } catch (_) {}
    }
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ThemeScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final scheme = Theme.of(context).colorScheme;
    final twoPane = isDesktopLayout(context);

    final sectionWidgets = <Widget>[
      for (final s in _sections) ...[
        KeyedSubtree(
          key: _groupKeys[s.id],
          child: SectionGroupTitle(s.label,
              trailing: s.id == 'cloudSync' && twoPane
                  ? Text('点卡片查看同步详情',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurface.withValues(alpha: 0.48)))
                  : null),
        ),
        ..._buildSectionContent(s.id, settings),
        const SizedBox(height: 6),
      ],
    ];

    final rightList = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
          controller: _scrollCtrl,
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 36),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: sectionWidgets,
          ),
        ),
      ),
    );

    Widget body;
    if (twoPane) {
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 164,
            margin: const EdgeInsets.fromLTRB(12, 8, 6, 12),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(16),
              border:
                  Border.all(color: scheme.onSurface.withValues(alpha: 0.06)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final s in _sections)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Material(
                      color: _activeId == s.id
                          ? scheme.primary.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _scrollTo(s.id),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          child: Row(
                            children: [
                              Icon(s.icon,
                                  size: 18,
                                  color: _activeId == s.id
                                      ? scheme.primary
                                      : scheme.onSurface
                                          .withValues(alpha: 0.62)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(s.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: _activeId == s.id
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: _activeId == s.id
                                          ? scheme.primary
                                          : scheme.onSurface,
                                    )),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: rightList),
        ],
      );
    } else {
      body = Column(
        children: [
          SizedBox(
            height: 48,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              itemCount: _sections.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final s = _sections[i];
                final selected = _activeId == s.id;
                return ChoiceChip(
                  label: Text(s.label, style: const TextStyle(fontSize: 12)),
                  selected: selected,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _scrollTo(s.id),
                );
              },
            ),
          ),
          Expanded(child: rightList),
        ],
      );
    }

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(top: false, child: body),
    );
  }

  List<Widget> _buildSectionContent(String id, SettingsStore settings) {
    final scheme = Theme.of(context).colorScheme;
    final secondary = TextStyle(
        fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.62));

    switch (id) {
      case 'cloudSync':
        return const [FnosSyncSection()];

      case 'voice':
        final cars = settings.rememberedCars.entries.toList();
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.play_arrow_rounded,
              title: '上车自动播放',
              subtitle: '连接已记住的车机蓝牙后自动开始播放（默认关闭）',
              trailing: Switch.adaptive(
                value: settings.carAutoPlayOnConnect,
                onChanged: settings.setCarAutoPlayOnConnect,
              ),
              onTap: () =>
                  settings.setCarAutoPlayOnConnect(!settings.carAutoPlayOnConnect),
            ),
            if (settings.carAutoPlayOnConnect)
              Padding(
                padding: const EdgeInsets.fromLTRB(60, 0, 16, 12),
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('继续上次播放',
                          style: TextStyle(fontSize: 12)),
                      selected: settings.carAutoPlaySource == 'resume',
                      onSelected: (_) => settings.setCarAutoPlaySource('resume'),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('播放我喜欢的',
                          style: TextStyle(fontSize: 12)),
                      selected: settings.carAutoPlaySource == 'liked',
                      onSelected: (_) => settings.setCarAutoPlaySource('liked'),
                    ),
                  ],
                ),
              ),
            sectionCardTile(
              context: context,
              icon: Icons.bluetooth_disabled_rounded,
              title: '下车自动退出车载界面',
              subtitle: '车机蓝牙断开后自动退出车载界面，音乐继续播放',
              trailing: Switch.adaptive(
                value: settings.carAutoExitOnDisconnect,
                onChanged: settings.setCarAutoExitOnDisconnect,
              ),
              onTap: () => settings
                  .setCarAutoExitOnDisconnect(!settings.carAutoExitOnDisconnect),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.directions_car_filled_outlined,
              title: '我的车机',
              subtitle: cars.isEmpty
                  ? '尚未记住车机；首次连接车机蓝牙时会询问是否设为我的车'
                  : '已记住 ${cars.length} 台车机，仅这些设备连上时提示进入车载',
              trailing: TextButton.icon(
                onPressed: () => _addCurrentBluetoothCar(settings),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('添加当前已连接',
                    style: TextStyle(fontSize: 12)),
              ),
            ),
            for (final c in cars)
              ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 0),
                leading: const Icon(Icons.bluetooth_connected_rounded, size: 18),
                title: Text(c.value, style: const TextStyle(fontSize: 13.5)),
                subtitle: Text(c.key,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11)),
                trailing: IconButton(
                  tooltip: '删除这台记住的车',
                  onPressed: () => settings.forgetCar(c.key),
                  icon: const Icon(Icons.delete_outline_rounded, size: 19),
                ),
              ),
          ]),
          SectionGroupTitle('语音助手（无大模型 API，支持端侧离线）',
              trailing: null),
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.record_voice_over_rounded,
              title: '车载亮屏语音唤醒',
              subtitle: '在车载界面中喊「${settings.voiceWakeWord}」或点语音按钮发起指令',
              trailing: Switch.adaptive(
                value: settings.voiceWakeCarScreen,
                onChanged: (v) => _setVoiceSwitch(settings, 'carScreen', v),
              ),
              onTap: () =>
                  _setVoiceSwitch(settings, 'carScreen', !settings.voiceWakeCarScreen),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.phonelink_ring_rounded,
              title: '锁屏与后台语音唤醒',
              subtitle: '开启后以前台服务持续监听唤醒词，通知栏显示监听状态',
              trailing: Switch.adaptive(
                value: settings.voiceWakeBackground,
                onChanged: (v) => _setVoiceSwitch(settings, 'background', v),
              ),
              onTap: () => _setVoiceSwitch(
                  settings, 'background', !settings.voiceWakeBackground),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.spellcheck_rounded,
              title: '唤醒词',
              subtitle: settings.voiceWakeWord,
              onTap: () => _editWakeWord(settings),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.forum_outlined,
              title: '8 秒连续对话',
              subtitle: '一次指令完成后 8 秒内可直接说下一句，无需重复喊唤醒词',
              trailing: Switch.adaptive(
                value: settings.voiceContinuousChat,
                onChanged: (v) => _setVoiceSwitch(settings, 'continuous', v),
              ),
              onTap: () =>
                  _setVoiceSwitch(settings, 'continuous', !settings.voiceContinuousChat),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.volume_up_outlined,
              title: '语音播报结果',
              subtitle: '播报期间自动停止识别麦克风，防止误识别自己的声音',
              trailing: Switch.adaptive(
                value: settings.voiceTtsEnabled,
                onChanged: (v) => _setVoiceSwitch(settings, 'tts', v),
              ),
              onTap: () =>
                  _setVoiceSwitch(settings, 'tts', !settings.voiceTtsEnabled),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.settings_remote_outlined,
              title: '方向盘 / 车机语音键唤醒',
              subtitle: '开启后拦截车机语音按键直接唤起语音点歌（默认关闭）',
              trailing: Switch.adaptive(
                value: settings.voiceSteeringKey,
                onChanged: (v) => _setVoiceSwitch(settings, 'steering', v),
              ),
              onTap: () =>
                  _setVoiceSwitch(settings, 'steering', !settings.voiceSteeringKey),
            ),
            if (defaultTargetPlatform == TargetPlatform.android) ...[
              sectionCardTile(
                context: context,
                icon: Icons.offline_bolt_outlined,
                title: '端侧离线语音模型（无系统识别时兜底）',
                subtitle: VoiceAssistantService.instance.offlineModelDownloading
                    ? '正在下载本地语音模型… ${(VoiceAssistantService.instance.offlineModelProgress.clamp(0.0, 1.0) * 100).round()}%'
                    : VoiceAssistantService.instance.offlineModelReady
                        ? '已就绪，无系统语音服务的机型自动使用，全程本地识别不上传'
                        : '未下载（约 21 MB，仅首次下载，之后完全离线识别）',
                trailing: VoiceAssistantService.instance.offlineModelDownloading
                    ? TextButton(
                        onPressed: () => unawaited(VoiceAssistantService
                            .instance.cancelOfflineModelDownload()),
                        child: const Text('取消', style: TextStyle(fontSize: 12)),
                      )
                    : TextButton(
                        key: const Key('settings_download_offline_model'),
                        onPressed: () => unawaited(VoiceAssistantService.instance
                            .downloadOfflineModel(
                                resumeVoiceAfter: false, forVoicePrompt: false)),
                        child: Text(
                            VoiceAssistantService.instance.offlineModelReady
                                ? '重新下载'
                                : '下载',
                            style: const TextStyle(fontSize: 12)),
                      ),
                onTap: () {
                  if (!VoiceAssistantService.instance.offlineModelDownloading) {
                    unawaited(VoiceAssistantService.instance
                        .downloadOfflineModel(
                            resumeVoiceAfter: false, forVoicePrompt: false));
                  }
                },
              ),
              if (VoiceAssistantService.instance.offlineModelDownloading)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: LinearProgressIndicator(
                    value: VoiceAssistantService.instance.offlineModelProgress
                        .clamp(0.0, 1.0),
                    minHeight: 4,
                  ),
                ),
            ],
          ]),
        ];

      case 'appearance':
        final theme = context.watch<ThemeStore>();
        final player = context.read<PlayerController>();
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.palette_outlined,
              title: '主题配色',
              subtitle: '${theme.palette.name} · 共 ${appPalettes.length} 套配色',
              onTap: _openTheme,
            ),
            sectionCardTile(
              context: context,
              icon: Icons.auto_awesome_rounded,
              title: '跟随封面变色',
              subtitle: theme.dynamicAccent ? '已开启：播放时用封面主色作为强调色' : '已关闭：始终使用主题默认强调色',
              trailing: Switch.adaptive(
                value: theme.dynamicAccent,
                onChanged: theme.setDynamicAccent,
              ),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.equalizer_rounded,
              title: '均衡器',
              subtitle: player.equalizer != null ? '系统原生均衡器与音效调节' : '内置多频段音效调节',
              onTap: _openEqualizer,
            ),
          ]),
        ];

      case 'playback':
        final player = context.watch<PlayerController>();
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.sd_storage_outlined,
              title: '播放时缓存到本地',
              subtitle: '播放过的歌曲自动保存一份，断网也能听',
              trailing: Switch.adaptive(
                value: settings.cacheOnPlay,
                onChanged: settings.setCacheOnPlay,
              ),
              onTap: () => settings.setCacheOnPlay(!settings.cacheOnPlay),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.skip_next_outlined,
              title: '自动播放下一首',
              subtitle: '当前歌曲结束后自动播放队列中的下一首',
              trailing: Switch.adaptive(
                value: settings.autoNext,
                onChanged: settings.setAutoNext,
              ),
              onTap: () => settings.setAutoNext(!settings.autoNext),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.lyrics_outlined,
              title: '播放页默认显示歌词',
              subtitle: '进入正在播放页面时优先展示歌词面板',
              trailing: Switch.adaptive(
                value: settings.showLyricsOnPlay,
                onChanged: settings.setShowLyricsOnPlay,
              ),
              onTap: () => settings
                  .setShowLyricsOnPlay(!settings.showLyricsOnPlay),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      sectionIconBadge(Icons.speed_rounded, scheme.primary),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Text('播放速度',
                            style: TextStyle(
                                fontSize: 14.5, fontWeight: FontWeight.w500)),
                      ),
                      Text(_speedText(settings.speed),
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: scheme.primary)),
                      if ((settings.speed - 1.0).abs() > 0.001) ...[
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: () {
                            settings.setSpeed(1.0);
                            player.setSpeed(1.0);
                          },
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 30),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: const Text('恢复 1.0x',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ],
                  ),
                  Slider(
                    value: settings.speed.clamp(0.5, 2.0),
                    min: 0.5,
                    max: 2.0,
                    divisions: 6,
                    label: _speedText(settings.speed),
                    onChanged: (v) {
                      settings.setSpeed(v);
                      player.setSpeed(v);
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: Row(
                      children: [
                        for (final v in const [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
                          Expanded(
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  v.toStringAsFixed(v == 1.0 ? 0 : (v * 100 % 50 == 0 ? 1 : 2))
                                      .replaceAll(RegExp(r'\.?0$'), ''),
                                  maxLines: 1,
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: scheme.onSurface
                                          .withValues(alpha: 0.55)),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ]),
        ];

      case 'search':
        final dir = (_engineInfo['downloadDir'] ?? '').toString();
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.travel_explore_rounded,
              title: '搜索全部音乐源',
              subtitle: '五个平台同时搜索，慢的源自动跳过',
              trailing: Switch.adaptive(
                value: settings.searchAllSources,
                onChanged: settings.setSearchAllSources,
              ),
              onTap: () =>
                  settings.setSearchAllSources(!settings.searchAllSources),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      sectionIconBadge(Icons.timer_outlined, scheme.primary),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Text('单源超时',
                            style: TextStyle(
                                fontSize: 14.5, fontWeight: FontWeight.w500)),
                      ),
                      Text('${settings.searchTimeout.inSeconds} 秒',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary)),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('超过该时间未返回的平台自动跳过，不影响已出结果',
                        style: secondary),
                  ),
                  Slider(
                    value: settings.searchTimeout.inSeconds
                        .clamp(2, 10)
                        .toDouble(),
                    min: 2,
                    max: 10,
                    divisions: 8,
                    label: '${settings.searchTimeout.inSeconds} 秒',
                    onChanged: (v) => settings
                        .setSearchTimeout(Duration(seconds: v.round())),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: Row(
                      children: [
                        for (final s in const [2, 3, 4, 5, 6, 7, 8, 9, 10])
                          Expanded(
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('${s}s',
                                    maxLines: 1,
                                    style: TextStyle(
                                        fontSize: 10,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.55))),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.folder_outlined,
              title: '下载目录',
              subtitle: dir.isEmpty ? '读取中…' : dir,
              trailing: Wrap(
                spacing: 4,
                children: [
                  IconButton(
                    tooltip: '复制下载目录',
                    onPressed: dir.isEmpty
                        ? null
                        : () {
                            Clipboard.setData(ClipboardData(text: dir));
                            _toast('下载目录已复制');
                          },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                  if (_canOpenFolderDesktop)
                    IconButton(
                      tooltip: '打开文件夹',
                      onPressed: dir.isEmpty ? null : () => _openFolder(dir),
                      icon: const Icon(Icons.folder_open_rounded, size: 19),
                    ),
                ],
              ),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.subtitles_outlined,
              title: '同时保存歌词',
              subtitle: '在同目录生成同名 .lrc 歌词文件',
              trailing: Switch.adaptive(
                value: settings.downloadLyric,
                onChanged: settings.setDownloadLyric,
              ),
              onTap: () => settings.setDownloadLyric(!settings.downloadLyric),
            ),
          ]),
        ];

      case 'backup':
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.save_alt_rounded,
              title: '导出备份',
              subtitle: '歌单、喜欢、收听记录与偏好设置，导出为一个文件',
              onTap: _busy ? null : _exportBackup,
            ),
            sectionCardTile(
              context: context,
              icon: Icons.restore_rounded,
              title: '导入备份',
              subtitle: '从备份文件恢复，与现有数据合并，不会覆盖',
              onTap: _busy ? null : _importBackup,
            ),
          ]),
        ];

      case 'storage':
        return [
          SectionCard(children: [
            sectionCardTile(
              context: context,
              icon: Icons.cleaning_services_outlined,
              title: '清理缓存',
              subtitle: [
                if (_cacheInfo.isNotEmpty) _cacheInfo,
                if (_cacheFreedText.isNotEmpty) _cacheFreedText,
                if (_cacheInfo.isEmpty) '清除封面、歌词和图片缓存，不影响歌单与下载',
              ].join(' · '),
              trailing: _clearingCache
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(
                      onPressed: _clearingCache ? null : _clearCache,
                      child: const Text('立即清理'),
                    ),
              onTap: _clearingCache ? null : _clearCache,
            ),
            sectionCardTile(
              context: context,
              icon: Icons.refresh_rounded,
              title: '重新统计缓存占用',
              subtitle: '刷新引擎与封面磁盘缓存占用估算',
              onTap: _loadCacheUsage,
            ),
          ]),
        ];

      default:
        final updates = maybeUpdateService(context);
        return [
          SectionCard(children: [
            if (updates != null)
              sectionCardTile(
                context: context,
                icon: Icons.system_update_rounded,
                title: '检查更新',
                subtitle: _updateSubtitle(updates),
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
                            child:
                                CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 20),
                onTap: updates.status == UpdateStatus.ready
                    ? () => installUpdate(context, updates)
                    : () => updates.check(manual: true),
              ),
            sectionCardTile(
              context: context,
              icon: Icons.info_outline_rounded,
              title: 'MusicFlow',
              subtitle:
                  '五源聚合播放器 · AGPL-3.0${updates == null ? '' : ' · v${updates.currentVersion}'}',
            ),
            sectionCardTile(
              context: context,
              icon: Icons.gavel_rounded,
              title: '许可与免责声明',
              onTap: () => _showNotice(context),
            ),
            sectionCardTile(
              context: context,
              icon: Icons.code_rounded,
              title: '第三方开源许可',
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'MusicFlow',
                applicationLegalese: '代码以 AGPL-3.0 授权。\n'
                    '所有音乐、歌词与封面均来自第三方平台，著作权归各自权利人所有。',
              ),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Text(
              '本应用不提供、不存储、不分发任何音乐内容。所有音频来自第三方平台，'
              '使用者需自行遵守所在地著作权法律与各平台服务条款。',
              style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: scheme.onSurface.withValues(alpha: 0.5)),
            ),
          ),
        ];
    }
  }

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
            '请确保使用行为符合所在地著作权法律与平台服务条款。下载的内容请在'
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
    final scheme = Theme.of(context).colorScheme;
    final body = FutureBuilder(
        future: context.read<EngineClient>().downloadJobs(),
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final jobs = snap.data!;
          if (jobs.isEmpty) {
            return Center(
                child: Text('暂无下载任务',
                    style: TextStyle(
                        color: scheme.onSurface.withValues(alpha: 0.45))));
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
