import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/cloud_sync_coordinator.dart';
import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/sync_error_text.dart';
import '../widgets/fnos_sync_section.dart';

/// Dedicated cloud-sync detail page: status card, stats, live automatic-sync
/// stage and a persistent inline result banner, auto-sync toggle, recent
/// 10-run history, edit dialog and a bottom danger zone.
class CloudSyncDetailScreen extends StatefulWidget {
  const CloudSyncDetailScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<CloudSyncDetailScreen> createState() => _CloudSyncDetailScreenState();
}

class _CloudSyncDetailScreenState extends State<CloudSyncDetailScreen>
    with SingleTickerProviderStateMixin {
  Map<String, dynamic>? _cfg;
  bool _loadFailed = false;
  bool _busy = false;
  bool _loginDialogOpen = false;
  String _stage = '';

  bool? _bannerOk;
  bool _bannerUpdated = false;
  String _bannerTitle = '';
  String _bannerBody = '';

  List<Map<String, dynamic>> _history = const [];
  Timer? _stageTimer;
  Timer? _statusPollTimer;
  bool _statusPolling = false;
  bool _externalRunning = false;
  bool _pollRunning = false;
  bool _skipNextPollBanner = false;
  int _seenCoordVersion = 0;
  int _seenDoneSeq = -1;

  bool get _runningNow =>
      _busy || _externalRunning || _pollRunning || _cfg?['running'] == true;
  late final AnimationController _spinCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    _seenCoordVersion = CloudSyncCoordinator.instance.resultVersion;
    _externalRunning = CloudSyncCoordinator.instance.autoRunning;
    CloudSyncCoordinator.instance.addListener(_onCoordinator);
    _load();
    _statusPollTimer = Timer.periodic(
        const Duration(seconds: 2), (_) => unawaited(_pollStatus()));
  }

  @override
  void dispose() {
    _stageTimer?.cancel();
    _statusPollTimer?.cancel();
    CloudSyncCoordinator.instance.removeListener(_onCoordinator);
    _spinCtrl.dispose();
    super.dispose();
  }

  void _syncSpin() {
    if (!mounted) return;
    if (_runningNow) {
      if (!_spinCtrl.isAnimating) unawaited(_spinCtrl.repeat());
    } else if (_spinCtrl.isAnimating) {
      _spinCtrl.stop();
    }
  }

  LibraryStore? _libraryOrNull() {
    try {
      return context.read<LibraryStore>();
    } catch (_) {
      return null;
    }
  }

  bool get _loggedIn => _cfg?['loggedIn'] == true;

  Future<void> _load() async {
    final engine = context.read<EngineClient>();
    CloudSyncCoordinator.instance.attach(engine: engine, library: _libraryOrNull());
    try {
      final cfg = await engine
          .syncConfig()
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _loadFailed = false;
        if (cfg['history'] is List) {
          _history = _parseHistory(cfg['history']);
        }
      });
      unawaited(_refreshHistoryQuietly());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cfg = null;
        _loadFailed = true;
      });
    }
  }

  List<Map<String, dynamic>> _parseHistory(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .take(10)
        .toList();
  }

  Future<void> _refreshHistoryQuietly() async {
    final engine = context.read<EngineClient>();
    try {
      final st = await engine
          .syncStatus()
          .timeout(const Duration(seconds: 3));
      if (!mounted) return;
      if (st['history'] is List) {
        setState(() => _history = _parseHistory(st['history']));
        return;
      }
    } catch (_) {}
    try {
      final h = await engine
          .syncHistory()
          .timeout(const Duration(seconds: 3));
      if (mounted) setState(() => _history = h.take(10).toList());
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

  Future<void> _openLogin() async {
    if (!mounted || _loginDialogOpen) return;
    _loginDialogOpen = true;
    final ok = await showCloudSyncLoginDialog(context);
    _loginDialogOpen = false;
    if (ok == true && mounted) {
      CloudSyncSession.startupSyncAttempted = true;
      CloudSyncCoordinator.instance.markOpenSyncDone();
      await _load();
      if (mounted) await _runSync();
    }
  }

  Future<void> _openEdit() async {
    final cfg = _cfg;
    if (cfg == null || _busy) return;
    final saved = await showSyncEditDialog(context, cfg);
    if (saved == true && mounted) {
      await _load();
      if (mounted) _toast('同步设置已保存');
    }
  }

  Future<void> _toggleAutoSync(bool v) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await context.read<EngineClient>().saveSyncConfig(autoSync: v);
      if (!mounted) return;
      if (r['ok'] == true) {
        setState(() => _cfg = {...?_cfg, ...r});
      } else {
        _toast((r['error'] as String?) ?? '设置失败');
      }
    } catch (_) {
      if (mounted) _toast('设置失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static int _num(Map<String, dynamic> m, String key) =>
      (m[key] as num?)?.toInt() ?? 0;

  String _deltaSummary(Map<String, dynamic> r) {
    final parts = <String>[];
    final ap = _num(r, 'addedPlaylists');
    final al = _num(r, 'addedLiked');
    final at = _num(r, 'addedTracks');
    final ul = _num(r, 'uploadedLiked');
    final ut = _num(r, 'uploadedTracks');
    if (ap > 0) parts.add('新增歌单 +$ap');
    if (al > 0) parts.add('新增喜欢 +$al');
    if (at > 0) parts.add('合并歌曲 +$at');
    if (ul > 0) parts.add('上传喜欢 +$ul');
    if (ut > 0) parts.add('上传歌曲 +$ut');
    return parts.join(' · ');
  }

  Future<void> _runSync() async {
    if (!mounted || _busy) return;
    final engine = context.read<EngineClient>();
    final lib = _libraryOrNull();
    final coord = CloudSyncCoordinator.instance;
    _skipNextPollBanner = true;
    setState(() {
      _busy = true;
      _stage = '正在连接服务器';
      _bannerOk = null;
      _bannerTitle = '';
      _bannerBody = '';
    });
    _syncSpin();

    const fallbackStages = ['正在连接服务器', '正在合并歌单', '正在上传核对'];
    var tick = 0;
    _stageTimer?.cancel();
    _stageTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
      tick++;
      engine.syncStatus().timeout(const Duration(seconds: 2)).then((st) {
        if (!mounted || !_busy) return;
        final s = (st['stage'] ?? '').toString();
        setState(() {
          _stage = s.isNotEmpty
              ? s
              : fallbackStages[tick % fallbackStages.length];
        });
      }).catchError((_) {
        if (!mounted || !_busy) return;
        setState(
            () => _stage = fallbackStages[tick % fallbackStages.length]);
      });
    });

    Map<String, dynamic> r;
    try {
      r = await engine.runSync();
    } catch (e) {
      r = <String, dynamic>{'ok': false, 'error': '$e'};
    }
    coord.noteExternalSyncCompleted();

    _stageTimer?.cancel();
    _stageTimer = null;

    Map<String, dynamic>? fresh;
    try {
      fresh = await engine.syncConfig();
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _busy = false;
      _applyResultBanner(r, fresh);
    });
    _syncSpin();

    if (r['ok'] == true && lib != null) {
      try {
        await lib.refresh(silent: true);
      } catch (_) {}
    }
    if (mounted) unawaited(_refreshHistoryQuietly());
  }

  void _applyResultBanner(Map<String, dynamic> r, Map<String, dynamic>? fresh) {
    if (fresh != null) {
      _cfg = {...fresh, ...r};
    } else if (_cfg != null) {
      _cfg = {..._cfg!, ...r};
    } else {
      _cfg = {...r};
    }
    if (r['history'] is List) {
      _history = _parseHistory(r['history']);
    }

    if (r['ok'] == true) {
      final uploaded = r['uploaded'] == true;
      final delta = _deltaSummary(r);
      final hasUpdates = uploaded || delta.isNotEmpty;
      _bannerOk = true;
      _bannerUpdated = hasUpdates;
      final pl = _num(r, 'playlists');
      final lk = _num(r, 'liked');
      if (hasUpdates) {
        _bannerTitle = '同步完成，已更新';
        _bannerBody = delta.isNotEmpty
            ? '$delta · 共 $pl 个歌单、$lk 首喜欢'
            : ((r['message'] as String?)?.isNotEmpty == true
                ? r['message'] as String
                : '云端与本地的歌单、喜欢已同步一致');
      } else {
        _bannerTitle = '已是最新，无需上传';
        _bannerBody = pl > 0 || lk > 0
            ? '当前 $pl 个歌单、$lk 首喜欢已与云端一致'
            : '本地与云端已经一致';
      }
    } else {
      final advice = explainSyncError(r['error'] ?? r['message'] ?? '同步失败');
      _bannerOk = false;
      _bannerUpdated = false;
      _bannerTitle = advice.title;
      _bannerBody = '${advice.reason}\n建议：${advice.suggestion}';
    }
  }

  void _onCoordinator() {
    if (!mounted) return;
    final coord = CloudSyncCoordinator.instance;
    final versionChanged = coord.resultVersion != _seenCoordVersion;
    final runningChanged = _externalRunning != coord.autoRunning;
    if (!versionChanged && !runningChanged) return;
    _externalRunning = coord.autoRunning;
    final r = versionChanged && !_busy ? coord.lastResult : null;
    if (versionChanged) _seenCoordVersion = coord.resultVersion;
    if (r != null) {
      _skipNextPollBanner = true;
      setState(() => _applyResultBanner(r, null));
      if (r['ok'] == true) {
        final lib = _libraryOrNull();
        if (lib != null) unawaited(lib.refresh(silent: true));
      }
      unawaited(_refreshHistoryQuietly());
    } else {
      setState(() {});
    }
    _syncSpin();
  }

  Future<void> _pollStatus() async {
    if (!mounted || _busy || _statusPolling) return;
    _statusPolling = true;
    try {
      final engine = context.read<EngineClient>();
      final st = await engine.syncStatus().timeout(const Duration(seconds: 2));
      if (!mounted) return;
      final running = st['running'] == true || st['syncing'] == true;
      final stage = (st['stage'] ?? '').toString();
      final seq = (st['doneSeq'] as num?)?.toInt();
      var completed = false;
      Map<String, dynamic>? completedResult;
      if (seq != null) {
        if (_seenDoneSeq < 0) {
          _seenDoneSeq = seq;
        } else if (seq != _seenDoneSeq) {
          _seenDoneSeq = seq;
          if (_skipNextPollBanner) {
            _skipNextPollBanner = false;
          } else if (!_externalRunning) {
            completed = true;
            if (st['lastResult'] is Map) {
              completedResult = (st['lastResult'] as Map)
                  .map((k, v) => MapEntry(k.toString(), v));
            }
          }
        }
      }
      setState(() {
        _pollRunning = running;
        if (running && stage.isNotEmpty) _stage = stage;
        if (st['history'] is List && !_busy) {
          _history = _parseHistory(st['history']);
        }
        if (completed) {
          _applyResultBanner(completedResult ?? <String, dynamic>{'ok': true}, null);
        }
      });
      if (completed) {
        if (completedResult != null && completedResult['ok'] == true) {
          final lib = _libraryOrNull();
          if (lib != null) unawaited(lib.refresh(silent: true));
        }
        unawaited(_refreshHistoryQuietly());
      }
      _syncSpin();
    } catch (_) {
    } finally {
      _statusPolling = false;
    }
  }

  Future<void> _confirmLogout() async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出云同步？', style: TextStyle(fontSize: 16)),
        content: const Text(
          '将清除本机保存的账户和密码；本机歌单与已同步到云端的文件都不会被删除。',
          style: TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('detail_sync_logout_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await context.read<EngineClient>().logoutSync();
      if (!mounted) return;
      if (r['ok'] == true) {
        setState(() {
          _cfg = r;
          _history = const [];
          _bannerOk = null;
            });
        _toast('已退出云同步');
      } else {
        _toast((r['error'] as String?) ?? '退出登录失败');
      }
    } catch (_) {
      if (mounted) _toast('退出登录失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fmtClock(int ms, {bool withSeconds = true}) {
    if (ms <= 0) return '尚未同步';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    if (now.difference(dt).inSeconds.abs() <= 8) return '刚刚';
    return withSeconds
        ? '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}'
        : '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget body;
    if (_cfg == null && !_loadFailed) {
      body = const Center(
        child: Padding(
          padding: EdgeInsets.all(48),
          child: CircularProgressIndicator(),
        ),
      );
    } else if (_loadFailed) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('暂时无法读取同步状态'),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    } else {
      body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              _statusCard(scheme),
              const SizedBox(height: 12),
              if (!_loggedIn)
                _loginPromptCard(scheme)
              else ...[
                _statsRow(scheme),
                const SizedBox(height: 12),
                _syncActionCard(scheme),
                const SizedBox(height: 12),
                _historyCard(scheme),
                const SizedBox(height: 16),
                _dangerZone(scheme),
              ],
            ],
          ),
        ),
      );
    }

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text('云同步', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (_loggedIn)
            IconButton(
              tooltip: '编辑账户与同步目录',
              onPressed: _busy ? null : _openEdit,
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }

  Widget _card(ColorScheme scheme, {required Widget child}) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.42),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.onSurface.withValues(alpha: 0.07)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _statusCard(ColorScheme scheme) {
    final lastError = (_cfg?['lastError'] ?? '').toString();
    final url = (_cfg?['url'] ?? '').toString();
    final folder = (_cfg?['folder'] ?? 'MusicFlow').toString();
    final running = _runningNow;

    Color tint;
    IconData icon;
    String statusText;
    if (!_loggedIn) {
      tint = scheme.onSurface.withValues(alpha: 0.55);
      icon = Icons.cloud_outlined;
      statusText = '云同步未登录';
    } else if (running) {
      tint = scheme.primary;
      icon = Icons.cloud_sync_rounded;
      statusText = '正在同步…';
    } else if (lastError.isNotEmpty) {
      tint = const Color(0xFFE5484D);
      icon = Icons.cloud_off_rounded;
      statusText = '上次同步未成功';
    } else {
      tint = scheme.primary;
      icon = Icons.cloud_done_rounded;
      statusText = '云同步已连接';
    }

    return _card(
      scheme,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: running
                      ? RotationTransition(
                          turns: _spinCtrl,
                          child: Icon(icon, color: tint, size: 30),
                        )
                      : Icon(icon, color: tint, size: 30),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(statusText,
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: running || lastError.isNotEmpty
                                ? tint
                                : scheme.onSurface,
                          )),
                      const SizedBox(height: 4),
                      Text(
                        _loggedIn
                            ? '账号：${(_cfg?['username'] ?? '').toString()}'
                            : '登录后同步歌单与喜欢，不含音乐文件',
                        style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurface.withValues(alpha: 0.65)),
                      ),
                    ],
                  ),
                ),
                if (_loggedIn)
                  IconButton(
                    tooltip: '编辑账户与同步目录',
                    onPressed: _busy ? null : _openEdit,
                    icon: const Icon(Icons.edit_outlined, size: 20),
                  ),
              ],
            ),
            if (_loggedIn) ...[
              const SizedBox(height: 14),
              Divider(
                  height: 1, color: scheme.onSurface.withValues(alpha: 0.08)),
              const SizedBox(height: 10),
              InkWell(
                onTap: _busy ? null : _openEdit,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(Icons.dns_outlined,
                          size: 17,
                          color: scheme.onSurface.withValues(alpha: 0.55)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '服务器：${url.isEmpty ? '默认同步服务' : url}   ·   目录：$folder',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color:
                                scheme.onSurface.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                      Text('编辑',
                          style: TextStyle(
                              fontSize: 12, color: scheme.primary)),
                    ],
                  ),
                ),
              ),
              if (lastError.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    explainSyncError(lastError).reason,
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFFE5484D), height: 1.4),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _loginPromptCard(ColorScheme scheme) {
    return _card(
      scheme,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('登录你的同步账户后，歌单与喜欢会在多台设备间保持一致。',
                style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: scheme.onSurface.withValues(alpha: 0.68))),
            const SizedBox(height: 16),
            SizedBox(
              height: 46,
              child: FilledButton.icon(
                onPressed: _openLogin,
                icon: const Icon(Icons.login_rounded, size: 19),
                label: const Text('登录云同步', style: TextStyle(fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsRow(ColorScheme scheme) {
    final lib = _libraryOrNull();
    final plCount = lib?.playlists.length ??
        (_cfg?['playlists'] as num?)?.toInt() ??
        0;
    final lkCount =
        lib?.liked.length ?? (_cfg?['liked'] as num?)?.toInt() ?? 0;
    final lastAt = (_cfg?['lastSyncAt'] as num?)?.toInt() ?? 0;

    Widget cell(String label, String value, IconData icon) {
      return Expanded(
        child: Column(
          children: [
            Icon(icon, size: 18, color: scheme.primary),
            const SizedBox(height: 6),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 3),
            Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.58))),
          ],
        ),
      );
    }

    return _card(
      scheme,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 10),
        child: Row(
          children: [
            cell('歌单数', '$plCount 个', Icons.queue_music_rounded),
            cell('喜欢数', '$lkCount 首', Icons.favorite_rounded),
            cell('最近同步', _fmtClock(lastAt), Icons.schedule_rounded),
          ],
        ),
      ),
    );
  }

  Widget _syncActionCard(ColorScheme scheme) {
    return _card(
      scheme,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(_runningNow ? Icons.autorenew_rounded : Icons.info_outline_rounded,
                    size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _runningNow
                        ? (_stage.isNotEmpty ? _stage : '正在同步…')
                        : '自动同步会在打开应用、退出及每 3 分钟自动执行',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          _runningNow ? FontWeight.w600 : FontWeight.w400,
                      color: _runningNow
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.62),
                    ),
                  ),
                ),
              ],
            ),
            if (_bannerOk != null) ...[
              const SizedBox(height: 14),
              _resultBanner(scheme),
            ],
            const Divider(height: 28),
            SwitchListTile(
              key: const Key('detail_auto_sync_switch'),
              contentPadding: EdgeInsets.zero,
              value: _cfg?['autoSync'] != false,
              onChanged: _busy ? null : _toggleAutoSync,
              title: const Text('自动同步',
                  style: TextStyle(
                      fontSize: 14.5, fontWeight: FontWeight.w600)),
              subtitle: const Text('打开、退出与每 3 分钟自动同步',
                  style: TextStyle(fontSize: 12)),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('detail_edit_button'),
                onPressed: _busy ? null : _openEdit,
                icon: const Icon(Icons.manage_accounts_outlined, size: 18),
                label: const Text('编辑账户与同步目录',
                    style: TextStyle(fontSize: 13)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultBanner(ColorScheme scheme) {
    final ok = _bannerOk == true;
    final Color bg;
    final Color fg;
    final IconData icon;
    if (!ok) {
      bg = const Color(0xFFE5484D).withValues(alpha: 0.11);
      fg = const Color(0xFFC43238);
      icon = Icons.error_outline_rounded;
    } else if (_bannerUpdated) {
      bg = const Color(0xFF22C55E).withValues(alpha: 0.13);
      fg = const Color(0xFF15803D);
      icon = Icons.check_circle_rounded;
    } else {
      bg = const Color(0xFF64748B).withValues(alpha: 0.13);
      fg = const Color(0xFF475569);
      icon = Icons.cloud_done_outlined;
    }
    final isLight = Theme.of(context).brightness == Brightness.light;
    final textColor = isLight
        ? fg
        : (ok
            ? (_bannerUpdated
                ? const Color(0xFF86EFAC)
                : const Color(0xFFCBD5E1))
            : const Color(0xFFFCA5A5));

    return Container(
      key: const Key('sync_result_banner'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: textColor.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 19, color: textColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_bannerTitle,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: textColor)),
              ),
              if (!ok)
                TextButton(
                  key: const Key('detail_sync_retry_button'),
                  onPressed: _busy ? null : _runSync,
                  style: TextButton.styleFrom(
                    foregroundColor: textColor,
                    minimumSize: const Size(64, 32),
                  ),
                  child: const Text('重试'),
                ),
            ],
          ),
          if (_bannerBody.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_bannerBody,
                style: TextStyle(
                    fontSize: 12.5, height: 1.5, color: textColor)),
          ],
        ],
      ),
    );
  }

  Widget _historyCard(ColorScheme scheme) {
    final items = _history.take(10).toList();
    return _card(
      scheme,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('同步记录',
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                const Spacer(),
                Text('最近 ${items.length} 次',
                    style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: 0.5))),
              ],
            ),
            const SizedBox(height: 10),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('暂无同步记录，自动同步完成后将在这里展示结果',
                    style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurface.withValues(alpha: 0.5))),
              )
            else
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(
                      height: 1,
                      color: scheme.onSurface.withValues(alpha: 0.06)),
                _historyRow(scheme, items[i]),
              ],
          ],
        ),
      ),
    );
  }

  Widget _historyRow(ColorScheme scheme, Map<String, dynamic> e) {
    final ok = e['ok'] == true;
    final at = (e['at'] as num?)?.toInt() ?? 0;
    final dur = (e['durationMs'] as num?)?.toInt() ?? 0;
    final msg = ok
        ? ((e['message'] ?? '').toString().isEmpty
            ? '同步完成'
            : (e['message'] as String).toString())
        : explainSyncError(e['error'] ?? e['message']).reason;
    final delta = _deltaSummary(e);
    final durText = dur >= 1000 ? '${(dur / 1000).toStringAsFixed(1)}s' : '${dur}ms';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 18,
            color: ok ? const Color(0xFF22C55E) : const Color(0xFFE5484D),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  msg,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 3),
                Text(
                  [
                    if (delta.isNotEmpty) delta,
                    if (at > 0) _fullTime(at),
                    if (dur > 0) '耗时 $durText',
                  ].join(' · '),
                  style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurface.withValues(alpha: 0.52)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _fullTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  Widget _dangerZone(ColorScheme scheme) {
    const danger = Color(0xFFE5484D);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: danger.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: danger.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('危险操作',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: danger)),
          const SizedBox(height: 6),
          Text('退出登录只清除本机保存的云同步凭据，不会删除本地或云端歌单。',
              style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withValues(alpha: 0.62))),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 42,
            child: OutlinedButton.icon(
              key: const Key('detail_logout_button'),
              onPressed: _busy ? null : _confirmLogout,
              style: OutlinedButton.styleFrom(
                foregroundColor: danger,
                side: BorderSide(color: danger.withValues(alpha: 0.45)),
              ),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('退出登录'),
            ),
          ),
        ],
      ),
    );
  }
}
